import Foundation

/// A local Laplacian filter (Paris, Hasinoff & Kautz 2011), computed the fast way (Aubry,
/// Paris, Hasinoff, Kautz & Durand 2014), on one channel. It changes how large differences in
/// brightness are, at every scale, without halos around strong edges.
///
/// 1. For each of a row of reference values, the tool remaps the whole picture: what it should
///    look like around a pixel of that value.
/// 2. Each output pyramid coefficient comes from the Laplacian pyramid of the remapping whose
///    reference is closest to the input's local value there (interpolated between the two
///    nearest).
/// 3. The coarsest level is the average of wide areas of a picture the tool chooses.
///
/// The pyramid's coarsest level is a fixed fraction of the photo's long edge, so a proxy and
/// the full photo get the same look (the full photo just has finer levels too).
package struct LocalLaplacian: Sendable {
    /// The reference values, evenly spaced. Values outside them take the nearest.
    package let first, last: Float
    package let count: Int
    /// The coarsest pyramid level's pixel spacing, as a fraction of the long edge: areas
    /// further apart than this are only as different as their averages are.
    package let coarsest: Float
    package var perUnit: Float { Float(count - 1) / (last - first) }

    package init(from first: Float, to last: Float, count: Int, coarsest: Float) {
        (self.first, self.last, self.count, self.coarsest) = (first, last, count, coarsest)
    }

    package func reference(_ i: Int) -> Float { first + Float(i) / perUnit }

    /// Pyramid levels for a buffer whose whole photo has long edge `longEdge` pixels.
    package func levels(longEdge: Float) -> Int {
        max(2, Int((log2f(max(longEdge, 2) * coarsest)).rounded(.up)) + 1)
    }

    /// The coarsest level's pixel spacing: a piece of a photo has the whole photo's pyramid if
    /// it starts at a multiple of this.
    func spacing(longEdge: Float) -> Int { 1 << (levels(longEdge: longEdge) - 1) }

    /// How far it looks. Each level doubles the spacing; the 5-tap filters reach two samples
    /// per level.
    func reach(longEdge: Float) -> Int { 4 * spacing(longEdge: longEdge) }

    /// - Parameters:
    ///   - averages: the picture whose averages are the coarsest level. The input itself if nil.
    ///   - coarse: what the coarsest levels have to do with a small copy of the photo.
    ///   - remap: the input remapped around a reference value.
    /// - Returns: the result, and what the filter did if `coarse` asks for it.
    func apply(to input: [Float], width: Int, height: Int, levels: Int, averages: [Float]? = nil, coarse: CoarseLevels? = nil,
               remap: (_ reference: Float) -> [Float]) -> (output: [Float], change: Plane?) {
        var levels = levels
        if case .take(_, _, let level) = coarse { levels = level + 1 }
        func gaussian(_ data: [Float]) -> [Plane] { Pyramid.gaussian(Plane(width: width, height: height, data: data), levels: levels) }
        let guide = gaussian(input), first = first, last = last, perUnit = perUnit
        var output = guide.map { Plane(width: $0.width, height: $0.height, data: [Float](repeating: 0, count: $0.data.count)) }
        for s in 0..<count {
            let laplacian = Pyramid.laplacian(gaussian(remap(reference(s))))
            for l in 0..<(levels - 1) {
                let guide = guide[l].data
                let coefficients = laplacian[l].data
                output[l].data.withUnsafeMutableBufferPointer { out in
                    Parallel.forChunks(count: out.count) { range in
                        for i in range {
                            // Weight of this reference: linear interpolation between two.
                            let t = (min(max(guide[i], first), last) - first) * perUnit
                            let w = max(0, 1 - abs(t - Float(s)))
                            if w > 0 { out[i] += w * coefficients[i] }
                        }
                    }
                }
            }
        }
        var change: Plane?
        if case .take(let whole, let place, _) = coarse {
            output[levels - 1] = guide[levels - 1]
            output[levels - 1].add(whole, at: place)
        } else {
            output[levels - 1] = (averages.map(gaussian) ?? guide)[levels - 1]
        }
        if case .tell(let level) = coarse {
            var after = Pyramid.collapse(Array(output[level...]))
            output[level...] = [after]
            for i in after.data.indices { after.data[i] -= guide[level].data[i] }
            change = after
        }
        return (Pyramid.collapse(output).data, change)
    }
}

extension [Float] {
    /// Each value changed, on every core.
    func mappedInParallel(_ change: (Float) -> Float) -> [Float] {
        var out = self
        out.withUnsafeMutableBufferPointer { buf in
            Parallel.forChunks(count: buf.count) { range in
                for i in range { buf[i] = change(buf[i]) }
            }
        }
        return out
    }
}

/// A single-channel image.
struct Plane {
    var width: Int
    var height: Int
    var data: [Float]

    @inline(__always) func at(_ x: Int, _ y: Int) -> Float {
        data[min(max(y, 0), height - 1) * width + min(max(x, 0), width - 1)]
    }

    /// Adds what `other` has at each sample's place in it, with Catmull–Rom interpolation.
    mutating func add(_ other: Plane, at place: SmallCopy.Place) {
        for y in 0..<height {
            let v = Float(y) * place.stepY + place.firstY, y0 = Int(v.rounded(.down)), wy = ImageBuffer.cubicWeights(Double(v) - Double(y0))
            for x in 0..<width {
                let u = Float(x) * place.stepX + place.firstX, x0 = Int(u.rounded(.down)), wx = ImageBuffer.cubicWeights(Double(u) - Double(x0))
                func row(_ y: Int) -> Double {
                    Double(other.at(x0 - 1, y)) * wx.0 + Double(other.at(x0, y)) * wx.1 + Double(other.at(x0 + 1, y)) * wx.2 + Double(other.at(x0 + 2, y)) * wx.3
                }
                data[y * width + x] += Float(row(y0 - 1) * wy.0 + row(y0) * wy.1 + row(y0 + 1) * wy.2 + row(y0 + 2) * wy.3)
            }
        }
    }
}

/// Gaussian and Laplacian pyramids with the 5-tap binomial filter (1 4 6 4 1)/16.
enum Pyramid {
    static let taps: [Float] = [1, 4, 6, 4, 1].map { $0 / 16 }

    /// Blurs then halves (rounding up).
    static func down(_ p: Plane) -> Plane {
        let w = (p.width + 1) / 2, h = (p.height + 1) / 2
        // Horizontal blur at the kept columns, then vertical at the kept rows.
        var tmp = [Float](repeating: 0, count: w * p.height)
        tmp.withUnsafeMutableBufferPointer { out in
            Parallel.forChunks(count: p.height, minChunk: 16) { rows in
                for y in rows {
                    for x in 0..<w {
                        var v: Float = 0
                        for t in -2...2 { v += taps[t + 2] * p.at(2 * x + t, y) }
                        out[y * w + x] = v
                    }
                }
            }
        }
        let mid = Plane(width: w, height: p.height, data: tmp)
        var out = [Float](repeating: 0, count: w * h)
        out.withUnsafeMutableBufferPointer { o in
            Parallel.forChunks(count: h, minChunk: 16) { rows in
                for y in rows {
                    for x in 0..<w {
                        var v: Float = 0
                        for t in -2...2 { v += taps[t + 2] * mid.at(x, 2 * y + t) }
                        o[y * w + x] = v
                    }
                }
            }
        }
        return Plane(width: w, height: h, data: out)
    }

    /// Doubles to `width`×`height`: each output pixel interpolates the coarse samples
    /// with the same filter (the standard expand, weights renormalised by parity).
    static func up(_ p: Plane, width: Int, height: Int) -> Plane {
        var tmp = [Float](repeating: 0, count: width * p.height)
        tmp.withUnsafeMutableBufferPointer { out in
            Parallel.forChunks(count: p.height, minChunk: 16) { rows in
                for y in rows {
                    for x in 0..<width {
                        // Coarse samples at fine positions 2j: taps where x - 2j is in -2…2.
                        var v: Float = 0
                        var j = (x - 2 + 1) >> 1
                        while 2 * j <= x + 2 {
                            if 2 * j >= x - 2 { v += 2 * taps[2 * j - x + 2] * p.at(j, y) }
                            j += 1
                        }
                        out[y * width + x] = v
                    }
                }
            }
        }
        let mid = Plane(width: width, height: p.height, data: tmp)
        var out = [Float](repeating: 0, count: width * height)
        out.withUnsafeMutableBufferPointer { o in
            Parallel.forChunks(count: height, minChunk: 16) { rows in
                for y in rows {
                    for x in 0..<width {
                        var v: Float = 0
                        var j = (y - 2 + 1) >> 1
                        while 2 * j <= y + 2 {
                            if 2 * j >= y - 2 { v += 2 * taps[2 * j - y + 2] * mid.at(x, j) }
                            j += 1
                        }
                        o[y * width + x] = v
                    }
                }
            }
        }
        return Plane(width: width, height: height, data: out)
    }

    static func gaussian(_ base: Plane, levels: Int) -> [Plane] {
        var out = [base]
        while out.count < levels { out.append(down(out[out.count - 1])) }
        return out
    }

    /// Laplacian levels (each Gaussian level minus the next one expanded), plus the
    /// coarsest Gaussian level as the residual.
    static func laplacian(_ g: [Plane]) -> [Plane] {
        var out: [Plane] = []
        for l in 0..<(g.count - 1) {
            let expanded = up(g[l + 1], width: g[l].width, height: g[l].height)
            var d = g[l]
            for i in d.data.indices { d.data[i] -= expanded.data[i] }
            out.append(d)
        }
        out.append(g[g.count - 1])
        return out
    }

    static func collapse(_ l: [Plane]) -> Plane {
        var image = l[l.count - 1]
        for level in stride(from: l.count - 2, through: 0, by: -1) {
            var expanded = up(image, width: l[level].width, height: l[level].height)
            for i in expanded.data.indices { expanded.data[i] += l[level].data[i] }
            image = expanded
        }
        return image
    }
}
