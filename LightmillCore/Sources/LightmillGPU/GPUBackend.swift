import Foundation

/// A block of GPU memory the host can also read and write.
public protocol GPUBuffer: AnyObject {
    var byteCount: Int { get }
}

/// The kernels in Shaders/Kernels.slang, with the number of buffers each binds
/// (including the trailing parameter array).
public enum GPUKernel: String, CaseIterable, Sendable {
    case copy4, mix4, exposure, matrix3, sigmoid
    case teqMask = "teq_mask", boxH = "box_h", boxV = "box_v"
    case teqAB = "teq_ab", teqRefine = "teq_refine", teqApply = "teq_apply"
    case colorbalance
    case encode8
    case pyrDown = "pyr_down", pyrUp = "pyr_up", lapDetails = "lap_details", lapChange = "lap_change", lapCoarsest = "lap_coarsest"
    case lcLightness = "lc_lightness", lcRemapDown = "lc_remap_down", lcDetails = "lc_details", lcApply = "lc_apply"
    case hsBrightness = "hs_brightness", hsRemapDown = "hs_remap_down", hsDetails = "hs_details", hsApply = "hs_apply"
    case gaussH = "gauss_h", gaussV = "gauss_v", sharpenApply = "sharpen_apply"
    case dnForward = "dn_forward", dnAtrousH = "dn_atrous_h", dnAtrousV = "dn_atrous_v"
    case dnRelative = "dn_relative", dnShrink = "dn_shrink", dnFinish = "dn_finish"
    case ceqApply = "ceq_apply"
    case move4, warp, warpMask = "warp_mask", gradient, maskOverlay = "mask_overlay"

    public var bufferCount: Int {
        switch self {
        case .exposure, .matrix3, .sigmoid, .teqAB, .colorbalance: return 2
        case .copy4, .move4, .boxH, .boxV, .teqRefine, .teqApply, .encode8, .gradient, .maskOverlay: return 3
        case .lcLightness, .hsBrightness, .pyrDown, .lcRemapDown, .gaussH, .gaussV, .dnAtrousH, .dnAtrousV, .ceqApply: return 3
        case .mix4, .warp, .lapChange, .lapCoarsest, .warpMask, .teqMask, .pyrUp, .lcDetails, .lcApply, .hsRemapDown, .hsApply, .sharpenApply, .dnForward, .dnRelative, .dnShrink, .dnFinish: return 4
        case .lapDetails, .hsDetails: return 5
        }
    }

    /// Threadgroup size every kernel is compiled with.
    public static let groupSize = 16
}

/// The thin layer between Lightmill's renderer and a GPU API. Work is queued with `encode`
/// and runs, in order, when `flush` is called.
///
/// Implementations: `MetalBackend` (iOS, macOS) and `VulkanBackend` (Linux).
public protocol GPUBackend: AnyObject {
    var deviceName: String { get }

    func makeBuffer(byteCount: Int) throws -> GPUBuffer
    /// Copies floats into a buffer. Only call when no queued work uses the buffer.
    func write(_ values: [Float], to buffer: GPUBuffer)
    /// Copies floats out of a buffer. Only call after `flush`.
    func read(_ buffer: GPUBuffer, count: Int) -> [Float]
    /// Copies bytes out of a buffer. Only call after `flush`.
    func readBytes(_ buffer: GPUBuffer, count: Int) -> [UInt8]

    /// Queues a kernel over a width × height grid. `buffers` excludes the parameter array,
    /// which the backend binds last from `params`.
    func encode(_ kernel: GPUKernel, buffers: [GPUBuffer], params: [Float], width: Int, height: Int) throws
    /// Runs everything queued and waits for it to finish.
    func flush() throws
}

public struct GPUError: Error, CustomStringConvertible {
    public let description: String
    public init(_ description: String) { self.description = description }
}

/// Compiled kernels shipped with the package.
enum KernelResources {
    static func url(_ kernel: GPUKernel, extension ext: String) throws -> URL {
        guard let url = Bundle.module.url(forResource: kernel.rawValue, withExtension: ext, subdirectory: "Kernels") else {
            throw GPUError("kernel \(kernel.rawValue).\(ext) is missing from the bundle; run Shaders/build.sh")
        }
        return url
    }
}

public enum GPUBackends {
    /// The platform's GPU backend, or nil if there is no usable GPU.
    public static func makeDefault() -> GPUBackend? {
        #if canImport(Metal)
        return try? MetalBackend()
        #elseif canImport(CVulkan)
        return try? VulkanBackend()
        #else
        return nil
        #endif
    }
}
