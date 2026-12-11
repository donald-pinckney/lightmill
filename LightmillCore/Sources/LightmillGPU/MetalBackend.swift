#if canImport(Metal)
import Foundation
import Metal

/// Metal implementation of `GPUBackend`, for iOS, iPadOS and macOS.
///
/// Kernels ship as Metal source generated from Kernels.slang, one file per kernel so each
/// one's buffer indices start at 0. They're compiled on first use (a few ms each) and the
/// pipeline states cached. Buffers use shared storage: on Apple silicon the CPU and GPU
/// see the same memory, so uploads and downloads are plain copies.
public final class MetalBackend: GPUBackend {
    final class Buffer: GPUBuffer {
        let buffer: MTLBuffer
        let byteCount: Int
        init(_ buffer: MTLBuffer, byteCount: Int) { self.buffer = buffer; self.byteCount = byteCount }
    }

    public let device: MTLDevice
    let queue: MTLCommandQueue
    private var pipelines: [GPUKernel: MTLComputePipelineState] = [:]
    private var commandBuffer: MTLCommandBuffer?
    public var deviceName: String { device.name }

    public init(device: MTLDevice? = MTLCreateSystemDefaultDevice()) throws {
        guard let device, let queue = device.makeCommandQueue() else { throw GPUError("no Metal device") }
        self.device = device
        self.queue = queue
    }

    public func makeBuffer(byteCount: Int) throws -> GPUBuffer {
        guard let b = device.makeBuffer(length: max(byteCount, 16), options: .storageModeShared) else {
            throw GPUError("could not allocate \(byteCount) bytes")
        }
        return Buffer(b, byteCount: byteCount)
    }

    public func write(_ values: [Float], to buffer: GPUBuffer) {
        let b = buffer as! Buffer
        precondition(values.count * 4 <= b.byteCount, "write larger than buffer")
        values.withUnsafeBytes { b.buffer.contents().copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
    }

    public func read(_ buffer: GPUBuffer, count: Int) -> [Float] {
        let b = buffer as! Buffer
        precondition(count * 4 <= b.byteCount, "read larger than buffer")
        return Array(UnsafeBufferPointer(start: b.buffer.contents().assumingMemoryBound(to: Float.self), count: count))
    }

    public func readBytes(_ buffer: GPUBuffer, count: Int) -> [UInt8] {
        let b = buffer as! Buffer
        precondition(count <= b.byteCount, "read larger than buffer")
        return Array(UnsafeBufferPointer(start: b.buffer.contents().assumingMemoryBound(to: UInt8.self), count: count))
    }

    func pipeline(_ kernel: GPUKernel) throws -> MTLComputePipelineState {
        if let p = pipelines[kernel] { return p }
        let source = try String(contentsOf: KernelResources.url(kernel, extension: "metal"), encoding: .utf8)
        let options = MTLCompileOptions()
        // Precise maths, so results can be compared with the CPU reference. Fast maths can
        // be turned on per kernel later where profiling shows it matters.
        if #available(iOS 18.0, macOS 15.0, *) {
            options.mathMode = .safe
        } else {
            options.fastMathEnabled = false
        }
        let library = try device.makeLibrary(source: source, options: options)
        guard let function = library.makeFunction(name: kernel.rawValue) else {
            throw GPUError("\(kernel.rawValue).metal has no function \(kernel.rawValue)")
        }
        let p = try device.makeComputePipelineState(function: function)
        pipelines[kernel] = p
        return p
    }

    public func encode(_ kernel: GPUKernel, buffers: [GPUBuffer], params: [Float], width: Int, height: Int) throws {
        precondition(buffers.count + 1 == kernel.bufferCount, "\(kernel.rawValue) takes \(kernel.bufferCount - 1) buffers")
        let p = try pipeline(kernel)
        if commandBuffer == nil { commandBuffer = queue.makeCommandBuffer() }
        guard let cb = commandBuffer, let enc = cb.makeComputeCommandEncoder() else { throw GPUError("could not encode") }
        enc.setComputePipelineState(p)
        for (i, b) in buffers.enumerated() { enc.setBuffer((b as! Buffer).buffer, offset: 0, index: i) }
        // Parameters go in a buffer of their own, not `setBytes`. Slang's Metal output
        // declares `p` as `device float*` without `const` (the Slang source says
        // StructuredBuffer, read-only), and Metal's API validation, on by default when
        // running from Xcode, refuses read-only bytes bound to a writable argument. The
        // command buffer keeps the buffer alive until the kernel has run.
        let paramBuffer = params.withUnsafeBytes {
            device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared)
        }
        guard let paramBuffer else { enc.endEncoding(); throw GPUError("could not allocate kernel parameters") }
        enc.setBuffer(paramBuffer, offset: 0, index: buffers.count)
        let g = GPUKernel.groupSize
        enc.dispatchThreadgroups(MTLSize(width: (width + g - 1) / g, height: (height + g - 1) / g, depth: 1),
                                 threadsPerThreadgroup: MTLSize(width: g, height: g, depth: 1))
        enc.endEncoding()
    }

    /// The queue all of Lightmill's GPU work goes through. The editor's preview draws on it
    /// too, so a draw and a later render into the same texture run in the order submitted.
    public var commandQueue: MTLCommandQueue { queue }

    /// Queues a copy of packed pixels (`width` × `height`, `bytesPerPixel` each: 4 for
    /// RGBA8, 8 for half-float RGBA) from `buffer` into `texture`, behind the work already
    /// queued, then fills the texture's mipmaps so a downscaled draw stays smooth.
    public func copy(_ buffer: GPUBuffer, width: Int, height: Int, bytesPerPixel: Int = 4, to texture: MTLTexture) throws {
        if commandBuffer == nil { commandBuffer = queue.makeCommandBuffer() }
        guard let cb = commandBuffer, let blit = cb.makeBlitCommandEncoder() else { throw GPUError("could not encode a copy") }
        blit.copy(from: (buffer as! Buffer).buffer, sourceOffset: 0, sourceBytesPerRow: width * bytesPerPixel,
                  sourceBytesPerImage: width * height * bytesPerPixel, sourceSize: MTLSize(width: width, height: height, depth: 1),
                  to: texture, destinationSlice: 0, destinationLevel: 0, destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0))
        if texture.mipmapLevelCount > 1 { blit.generateMipmaps(for: texture) }
        blit.endEncoding()
    }

    public func flush() throws {
        guard let cb = commandBuffer else { return }
        commandBuffer = nil
        cb.commit()
        cb.waitUntilCompleted()
        if let error = cb.error { throw GPUError("Metal command buffer failed: \(error)") }
    }
}
#endif
