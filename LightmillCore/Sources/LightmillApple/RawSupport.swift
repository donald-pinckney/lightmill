#if canImport(CoreImage)
import CoreImage
import Foundation
import LightmillCore
import LightmillRaw

/// Whether Lightmill can develop a raw, asked at import for every raw (fast: nothing is
/// decoded). LibRaw identifies the file from its headers and the camera table
/// (`CameraSupport`, from the camera survey) says whether that camera and mode works.
/// When LibRaw can't open the file, Apple's decoder is the fallback, as when developing:
/// it can develop the raw if Core Image makes an image of it with pixels.
public enum RawSupport {
    public struct Check: Equatable, Sendable {
        public var verdict: CameraSupport.Verdict
        /// The camera as LibRaw names it, when LibRaw could open the file.
        public var camera: String?
        public init(verdict: CameraSupport.Verdict, camera: String?) { self.verdict = verdict; self.camera = camera }
    }

    public static func check(_ url: URL) -> Check {
        check(url, raw: try? LibRawDecoder.identify(file: url))
    }

    /// The same, from what import already read of the file (`PhotoInfo.read`), so LibRaw
    /// opens it once.
    public static func check(_ url: URL, identity: PhotoIdentity?) -> Check {
        check(url, raw: identity?.raw)
    }

    static func check(_ url: URL, raw id: RawIdentity?) -> Check {
        if let id {
            return Check(verdict: CameraSupport.verdict(for: id), camera: id.camera)
        }
        let image = CIRAWFilter(imageURL: url)?.outputImage
        return Check(verdict: image.map(hasPixels) == true ? .works : .cantDevelop, camera: nil)
    }

    /// The camera table's verdict for a raw LibRaw can open (nil when it can't), for
    /// Develop's note on photos already in the library.
    public static func knownProblem(_ url: URL) -> (note: String, issue: Int?)? {
        guard let id = try? LibRawDecoder.identify(file: url),
              case .knownProblem(let note, let issue) = CameraSupport.verdict(for: id) else { return nil }
        return (note, issue)
    }

    static func hasPixels(_ image: CIImage) -> Bool {
        let e = image.extent
        return !e.isInfinite && !e.isNull && e.width >= 1 && e.height >= 1
    }
}
#endif
