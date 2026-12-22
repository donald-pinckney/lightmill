#if canImport(CoreImage)
import CoreImage
import Foundation
import LightmillCore
import LightmillRaw

/// Whether Lightmill can develop a raw, asked at import for every raw (fast: nothing is
/// decoded). LibRaw identifies the file from its headers and the camera table
/// (`CameraSupport`, from the camera survey) says whether that camera and mode works.
/// When LibRaw can't open the file, or the table says LibRaw gets the camera wrong and
/// Apple's decoder develops it, Apple's decoder is the fallback, as when developing
/// (`PhotoDecoding`): it can develop the raw if Core Image makes an image of it with pixels.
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
        check(url, identity: identity, table: CameraSupport.table)
    }

    public static func check(_ url: URL, identity: PhotoIdentity?, table: [CameraSupport.Entry]) -> Check {
        check(url, raw: identity?.raw ?? (try? LibRawDecoder.identify(file: url)), table: table)
    }

    static func check(_ url: URL, raw id: RawIdentity?, table: [CameraSupport.Entry] = CameraSupport.table) -> Check {
        guard let id else { return Check(verdict: appleDecoderDevelops(url) ? .works : .cantDevelop, camera: nil) }
        switch CameraSupport.verdict(for: id, in: table) {
        case .worksWithFallback:
            return Check(verdict: appleDecoderDevelops(url) ? .works : .cantDevelop, camera: id.camera)
        case let verdict:
            return Check(verdict: verdict, camera: id.camera)
        }
    }

    static func appleDecoderDevelops(_ url: URL) -> Bool {
        CIRAWFilter(imageURL: url)?.outputImage.map(hasPixels) == true
    }

    /// Develop's note on a raw already in the library: the camera table's known problem,
    /// or that Apple's decoder develops it (LibRaw can't open it, or gets the camera
    /// wrong), since Apple's decoder may develop it a little differently elsewhere.
    public static func knownProblem(_ url: URL, table: [CameraSupport.Entry] = CameraSupport.table) -> (note: String, issue: Int?)? {
        guard let id = try? LibRawDecoder.identify(file: url) else {
            return appleDecoderDevelops(url) ? (appleDecoderNote, nil) : nil
        }
        switch CameraSupport.verdict(for: id, in: table) {
        case .knownProblem(let note, let issue): return (note, issue)
        case .worksWithFallback: return (appleDecoderNote, nil)
        case .works, .cantDevelop: return nil
        }
    }

    static var appleDecoderNote: String {
        String(localized: "Developed by Apple's raw decoder: Lightmill's can't develop this camera's raws yet. It may look slightly different on other devices and system versions.",
               bundle: .module)
    }

    static func hasPixels(_ image: CIImage) -> Bool {
        let e = image.extent
        return !e.isInfinite && !e.isNull && e.width >= 1 && e.height >= 1
    }
}
#endif
