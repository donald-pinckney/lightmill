import Foundation

/// A lens profile resolved for one photo (its focal length, aperture and focus distance,
/// and the camera's crop factor), ready to correct pixels.
///
/// Conventions, measured against darktable 5.6 running lensfun (dot grids and flat
/// fields), with lensfun's documented models:
/// - Coordinates are centred on the image (pixel centres at whole numbers).
/// - Distortion and TCA radii are 1 at half the image diagonal divided by √(1 + A²), A the
///   calibration's aspect ratio (half the shorter side when the aspects match); vignetting's
///   at half the diagonal. Both scale by the camera's crop factor over the calibration's.
/// - Correcting maps each output pixel to where it is in the photo: `r_d = r_u · f(r_u)`
///   (lensfun's models run from undistorted to distorted), then red and blue scale by their
///   TCA factors; vignetting divides by `1 + k₁r² + k₂r⁴ + k₃r⁶` at that place, in linear
///   light.
/// - Between calibrated focal lengths, distortion and TCA coefficients follow a Hermite
///   spline in 1/focal (darktable's own interpolation isn't published; this one is within
///   a pixel of it on the user's zoom); vignetting interpolates in 1/distance, then in
///   stops of aperture, then in 1/focal. Outside the calibrated range, the nearest is used.
public struct LensCorrection: Sendable, Hashable {
    /// `r_d / r_u` as a polynomial in r_u (coefficients of r⁰…r⁴), or nil for none.
    public var distortion: [Double]?
    /// Red's and blue's radius scale `v + c·r + b·r²`, or nil.
    public var tca: (red: [Double], blue: [Double])?
    public var vignetting: [Double]?
    public var calibrationCrop: Double
    public var cameraCrop: Double
    public var aspectRatio: Double
    public var centerX: Double, centerY: Double

    public static func == (a: LensCorrection, b: LensCorrection) -> Bool {
        a.distortion == b.distortion && a.tca?.red == b.tca?.red && a.tca?.blue == b.tca?.blue
            && a.vignetting == b.vignetting && a.calibrationCrop == b.calibrationCrop && a.cameraCrop == b.cameraCrop
            && a.aspectRatio == b.aspectRatio && a.centerX == b.centerX && a.centerY == b.centerY
    }

    public func hash(into h: inout Hasher) {
        h.combine(distortion); h.combine(tca?.red); h.combine(tca?.blue); h.combine(vignetting)
        h.combine(calibrationCrop); h.combine(cameraCrop); h.combine(aspectRatio); h.combine(centerX); h.combine(centerY)
    }

    public init(distortion: [Double]? = nil, tca: (red: [Double], blue: [Double])? = nil, vignetting: [Double]? = nil,
                calibrationCrop: Double = 1, cameraCrop: Double = 1, aspectRatio: Double = 1.5,
                centerX: Double = 0, centerY: Double = 0) {
        self.distortion = distortion; self.tca = tca; self.vignetting = vignetting
        self.calibrationCrop = calibrationCrop; self.cameraCrop = cameraCrop; self.aspectRatio = aspectRatio
        self.centerX = centerX; self.centerY = centerY
    }

    /// The profile at these settings; corrections the profile has no data for are nil.
    public init(profile p: LensProfile, cameraCrop: Double, focal: Double, aperture: Double, distance: Double) {
        self.init(calibrationCrop: p.cropFactor, cameraCrop: cameraCrop, aspectRatio: p.aspectRatio,
                  centerX: p.centerX, centerY: p.centerY)
        let f = focal > 0 ? focal : (p.distortion.first?.focal ?? p.vignetting.first?.focal ?? 1)
        if !p.distortion.isEmpty {
            distortion = Self.spline(p.distortion.map { ($0.focal, $0.factor) }, at: f)
        }
        if !p.tca.isEmpty {
            tca = (Self.spline(p.tca.map { ($0.focal, $0.red) }, at: f), Self.spline(p.tca.map { ($0.focal, $0.blue) }, at: f))
        }
        if !p.vignetting.isEmpty {
            vignetting = Self.vignetting(p.vignetting, focal: f, aperture: aperture > 0 ? aperture : 8,
                                         distance: distance > 0 ? distance : 1000)
        }
    }

    /// With `tca` replaced by plain red and blue scales (darktable's TCA override).
    public func overridingTCA(red: Double, blue: Double) -> LensCorrection {
        var c = self; c.tca = ([red, 0, 0], [blue, 0, 0]); return c
    }

    // MARK: Interpolation

    /// Hermite spline through (focal, coefficients) in 1/focal, tangents from neighbours.
    static func spline(_ points: [(Double, [Double])], at focal: Double) -> [Double] {
        // Ascending in 1/focal, duplicates merged.
        var pts: [(x: Double, y: [Double])] = []
        for (f, y) in points.sorted(by: { $0.0 > $1.0 }) where f > 0 {
            if let last = pts.last, abs(last.x - 1 / f) < 1e-12 { continue }
            pts.append((1 / f, y))
        }
        guard let first = pts.first else { return points.first?.1 ?? [] }
        if pts.count == 1 { return first.y }
        let x = 1 / max(focal, 1e-6)
        if x <= first.x { return first.y }
        if x >= pts[pts.count - 1].x { return pts[pts.count - 1].y }
        let i = (0..<(pts.count - 1)).first { x <= pts[$0 + 1].x }!
        let x0 = pts[i].x, x1 = pts[i + 1].x, h = x1 - x0, t = (x - x0) / h
        func slope(_ k: Int) -> [Double] {
            let a = max(k - 1, 0), b = min(k + 1, pts.count - 1)
            return zip(pts[b].y, pts[a].y).map { ($0 - $1) / (pts[b].x - pts[a].x) }
        }
        let m0 = slope(i), m1 = slope(i + 1)
        let t2: Double = t * t, t3: Double = t2 * t
        let h00: Double = 2 * t3 - 3 * t2 + 1
        let h10: Double = t3 - 2 * t2 + t
        let h01: Double = 3 * t2 - 2 * t3
        let h11: Double = t3 - t2
        let y0 = pts[i].y, y1 = pts[i + 1].y
        var out = [Double](repeating: 0, count: y0.count)
        for j in out.indices {
            let a: Double = h00 * y0[j] + h01 * y1[j]
            let b: Double = h10 * h * m0[j] + h11 * h * m1[j]
            out[j] = a + b
        }
        return out
    }

    /// Linear interpolation of coefficient vectors between the two values of `key`
    /// around `target` (clamped at the ends), with `transform` making the axis linear.
    static func bracket<T>(_ items: [T], key: (T) -> Double, target: Double, transform: (Double) -> Double,
                           value: ([T]) -> [Double]) -> [Double] {
        let keys = Array(Set(items.map(key))).sorted { transform($0) < transform($1) }
        guard let lo = keys.first else { return [] }
        let x = transform(target)
        func at(_ k: Double) -> [Double] { value(items.filter { key($0) == k }) }
        if keys.count == 1 || x <= transform(lo) { return at(lo) }
        if x >= transform(keys[keys.count - 1]) { return at(keys[keys.count - 1]) }
        let i = (0..<(keys.count - 1)).first { x <= transform(keys[$0 + 1]) }!
        let a = transform(keys[i]), b = transform(keys[i + 1]), t = (x - a) / (b - a)
        return zip(at(keys[i]), at(keys[i + 1])).map { $0 + t * ($1 - $0) }
    }

    static func vignetting(_ v: [LensProfile.Vignetting], focal: Double, aperture: Double, distance: Double) -> [Double] {
        bracket(v, key: \.focal, target: focal, transform: { 1 / $0 }) { atFocal in
            bracket(atFocal, key: \.aperture, target: aperture, transform: { log2(max($0, 0.1)) }) { atAperture in
                bracket(atAperture, key: \.distance, target: distance, transform: { 1 / max($0, 0.01) }) { $0[0].k }
            }
        }
    }

    // MARK: Pixels

    /// Where the photo's centre and the models' unit radii are for an image this size, and
    /// the models' coefficients as plain values (reading them from arrays counts references,
    /// which every core would do to the same ones for every pixel).
    public struct Frame: Sendable {
        var distortion: (Double, Double, Double, Double, Double)?
        var red, blue: SIMD3<Double>?
        var vignetting: SIMD3<Double>?
        public var cx, cy: Double
        /// Radius 1 for distortion and TCA, and for vignetting, in pixels.
        public var distortionUnit, vignettingUnit: Double
        /// Output zoom (darktable's "scale"): >1 fills the frame where correcting pulls the
        /// edges in.
        public var scale: Double
    }

    public func frame(width w: Int, height h: Int, scale: Double = 1) -> Frame {
        let halfDiagonal = hypot(Double(w - 1), Double(h - 1)) / 2
        let crops = cameraCrop / max(calibrationCrop, 1e-6)
        let shortHalf = Double(min(w, h)) / 2
        return Frame(distortion: distortion.map { ($0[0], $0[1], $0[2], $0[3], $0[4]) },
                     red: tca.map { SIMD3($0.red[0], $0.red[1], $0.red[2]) }, blue: tca.map { SIMD3($0.blue[0], $0.blue[1], $0.blue[2]) },
                     vignetting: vignetting.map { SIMD3($0[0], $0[1], $0[2]) },
                     cx: Double(w - 1) / 2 + centerX * shortHalf, cy: Double(h - 1) / 2 + centerY * shortHalf,
                     distortionUnit: halfDiagonal / hypot(aspectRatio, 1) * crops,
                     vignettingUnit: halfDiagonal * crops, scale: scale > 0 ? scale : 1)
    }

    /// The least zoom at which the corrected photo fills a `w`×`h` frame: every point of
    /// the frame's outer edge, in every channel, then comes from inside the photo, so no
    /// empty corners or edges show (what darktable's lens module and lensfun call auto
    /// scale). 1 when correcting only pushes the edges out, as in darktable: never less.
    ///
    /// The frame's edge is half a pixel outside its outermost pixels' centres, so a zoom
    /// worked out at one size also fills the photo's previews and its full size.
    /// (darktable 5.6 zooms 0.2% more than needed; measured.)
    public func autoScale(width w: Int, height h: Int, distortion d: Bool = true, tca t: Bool = true) -> Double {
        let left = -0.5, right = Double(w) - 0.5, bottom = Double(h) - 0.5
        // Rounding, not a visible gap: a point that maps to itself is on the edge.
        let slack = 1e-9 * Double(max(w, h))
        func inside(_ p: (x: Double, y: Double)) -> Bool {
            p.x >= left - slack && p.x <= right + slack && p.y >= left - slack && p.y <= bottom + slack
        }
        func fits(_ p: (x: Double, y: Double), scale: Double) -> Bool {
            let s = sample(x: p.x, y: p.y, frame: frame(width: w, height: h, scale: scale), distortion: d, tca: t, vignetting: false)
            return inside(s.red) && inside(s.green) && inside(s.blue)
        }
        let n = 256
        var edge: [(x: Double, y: Double)] = []
        for i in 0...n {
            let u = Double(i) / Double(n), x = left + u * Double(w), y = left + u * Double(h)
            edge += [(x, left), (x, bottom), (left, y), (right, y)]
        }
        var need = 1.0
        for p in edge where !fits(p, scale: need) {
            // Zooming in brings every point towards the centre, so bisect.
            var lo = need, hi = need * 2
            while !fits(p, scale: hi) && hi < 16 { lo = hi; hi *= 2 }
            for _ in 0..<40 {
                let mid = (lo + hi) / 2
                if fits(p, scale: mid) { hi = mid } else { lo = mid }
            }
            need = hi
        }
        return need
    }

    /// An output pixel's sample: where red, green and blue come from in the photo, and the
    /// brightness gain undoing vignetting there.
    public func sample(x: Double, y: Double, frame f: Frame, distortion useDistortion: Bool = true,
                       tca useTCA: Bool = true, vignetting useVignetting: Bool = true) -> WarpSample {
        var dx = (x - f.cx) / f.scale, dy = (y - f.cy) / f.scale
        if useDistortion, let d = f.distortion {
            let r = (dx * dx + dy * dy).squareRoot() / f.distortionUnit
            let k = d.0 + r * (d.1 + r * (d.2 + r * (d.3 + r * d.4)))
            dx *= k; dy *= k
        }
        let green = (x: f.cx + dx, y: f.cy + dy)
        var red = green, blue = green
        if useTCA, let red3 = f.red, let blue3 = f.blue {
            let r = (dx * dx + dy * dy).squareRoot() / f.distortionUnit
            let kr = red3[0] + r * (red3[1] + r * red3[2]), kb = blue3[0] + r * (blue3[1] + r * blue3[2])
            red = (f.cx + dx * kr, f.cy + dy * kr)
            blue = (f.cx + dx * kb, f.cy + dy * kb)
        }
        var gain: Float = 1
        if useVignetting, let k = f.vignetting {
            let r2 = (dx * dx + dy * dy) / (f.vignettingUnit * f.vignettingUnit)
            let falloff = 1 + r2 * (k[0] + r2 * (k[1] + r2 * k[2]))
            gain = Float(1 / max(falloff, 0.05))
        }
        return WarpSample(red: red, green: green, blue: blue, gain: gain)
    }
}

/// Where one output pixel's channels come from, and a brightness gain.
public struct WarpSample: Sendable {
    public var red, green, blue: (x: Double, y: Double)
    public var gain: Float

    public init(red: (x: Double, y: Double), green: (x: Double, y: Double), blue: (x: Double, y: Double), gain: Float = 1) {
        self.red = red; self.green = green; self.blue = blue; self.gain = gain
    }

    /// All channels from one place.
    public init(_ p: (x: Double, y: Double)) { red = p; green = p; blue = p; gain = 1 }
}
