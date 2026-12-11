#if DEBUG
import Foundation
import ScenicCore

/// The README's screenshots, set up by the app itself so they can be retaken the same way
/// every time (`tools/screenshots/take.sh`). Debug builds in UI-test mode only: launched
/// with `-ScenicUITest -ScenicUITestPhotos <the CC0 samples> -ScenicScene <scene>`, the app
/// imports the samples into its own throwaway library, arranges it, opens the scene, and
/// logs "screenshot scene ready" for the script to capture.
enum ScreenshotScene: String {
    /// The library: the samples' album, with culling's marks, one photo selected.
    case library
    /// Develop (Mac) or the editor (iPhone) on the harbour photo, Saturation nudged and
    /// active.
    case develop
    /// Develop with the command palette open on "sat" (Mac).
    case palette
    /// Culling, three decisions in.
    case culling

    static var current: ScreenshotScene? {
        LocalData.argument("-ScenicScene").flatMap(ScreenshotScene.init(rawValue:))
    }

    /// The album's order, by sample file name, so the grid reads well.
    static let albumOrder = [
        "Canon EOS R100", "Canon EOS R10", "Sony ILCE-1M2", "Sony DSC-RX100M7A", "Sony ILCE-6400A",
        "Panasonic DC-G100D", "Sony ZV-E10M2", "Nikon D5300", "Sony ZV-1M2", "Canon EOS M200",
        "Fujifilm X-E5", "OM System OM-5 Mark II", "Fujifilm X-T30 III", "Nikon D2X", "Panasonic DC-FZ83",
    ]
    /// The photo Develop shows.
    static let developed = "Canon EOS M200"
    static let saturation = "colorbalancergb.saturation"

    /// The arranged library, once it is (for views that open after the scene starts).
    @MainActor static var prepared: ScreenshotLibrary?
}

/// What a scene needs from the library once it's arranged.
struct ScreenshotLibrary {
    let albumID: String
    /// The album's photos, in order.
    let photoIDs: [String]
    /// The photo Develop shows.
    let developed: String
    /// The culling session over the album, three decisions in.
    let cull: CullModel
}

extension Library {
    /// Waits for the samples to be imported with their proxies, then arranges the library
    /// as the screenshots show it: an album of every sample, culled three photos in (four
    /// stars, kept, rejected), and the harbour photo's saturation at +20 %. Nil if the
    /// samples didn't arrive in time.
    @MainActor
    func prepareScreenshotLibrary() async -> ScreenshotLibrary? {
        let expected = LocalData.uiTestPhotos.filter { PhotoInfo.isRaw(filename: $0.lastPathComponent) }.count
        for _ in 0..<600 {
            if photos.count >= expected, importsPending == 0, photos.allSatisfy({ proxies.has($0.id) }) { break }
            try? await Task.sleep(for: .milliseconds(500))
        }
        func id(_ stem: String) -> String? {
            photos.first { ($0.info.filename as NSString).deletingPathExtension == stem }?.id
        }
        let ordered = ScreenshotScene.albumOrder.compactMap(id)
        guard ordered.count == ScreenshotScene.albumOrder.count, let developed = id(ScreenshotScene.developed),
              let albumID = createAlbum("Sample Raws") else {
            Log.library.error("screenshot scene: samples missing (\(self.photos.count) of \(expected))")
            return nil
        }
        addToAlbum(ordered, albumID)
        if let saturation = EditControls.control(ScreenshotScene.saturation) {
            var history = edit(for: developed)
            saturation.set(0.2, in: &history)
            save(history, for: developed)
        }
        let cull = CullModel(session: CullSession(store: store, photoIDs: ordered))
        cull.decide(.rate(4))
        cull.decide(.keep)
        cull.decide(.reject)
        refresh()
        let shot = ScreenshotLibrary(albumID: albumID, photoIDs: ordered, developed: developed, cull: cull)
        ScreenshotScene.prepared = shot
        return shot
    }

    /// Tells the script the scene is on screen, after giving thumbnails and the preview
    /// time to render.
    @MainActor
    func screenshotSceneReady(_ scene: ScreenshotScene) async {
        try? await Task.sleep(for: .seconds(6))
        Log.library.notice("screenshot scene ready: \(scene.rawValue, privacy: .public)")
    }
}
#endif
