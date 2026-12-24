import Foundation
#if DEBUG
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
#endif

/// Where the app keeps things on this device.
///
/// UI tests launch the app with `-LightmillUITest` (debug builds only). They get their own
/// library, proxies, copied originals and settings, emptied at every launch, and sync
/// doesn't start, so tests never touch real photos, settings or the live service.
/// `-LightmillUITestPhotos <folder>` (or one photo) then imports that folder's photos, as the
/// app's own copies, so tests have something to work with without the system pickers.
enum LocalData {
    /// Decided once, on first use, which is before any folder or setting is touched; a UI
    /// test run's data is emptied at that moment.
    static let uiTesting: Bool = {
        #if DEBUG
        guard ProcessInfo.processInfo.arguments.contains("-LightmillUITest") else { return false }
        let fm = FileManager.default
        for base in [FileManager.SearchPathDirectory.applicationSupportDirectory, .cachesDirectory, .documentDirectory] {
            try? fm.removeItem(at: fm.urls(for: base, in: .userDomainMask)[0].appendingPathComponent("LightmillUITest"))
        }
        UserDefaults(suiteName: "app.lightmill.uitest")?.removePersistentDomain(forName: "app.lightmill.uitest")
        return true
        #else
        return false
        #endif
    }()

    /// The folder name under Application Support, Caches and Documents.
    static var folderName: String { uiTesting ? "LightmillUITest" : "Lightmill" }

    /// Settings: the user's, or a separate suite for UI tests.
    static let defaults: UserDefaults = uiTesting ? (UserDefaults(suiteName: "app.lightmill.uitest") ?? .standard) : .standard

    static func folder(_ base: FileManager.SearchPathDirectory, _ path: String) -> URL {
        let url = FileManager.default.urls(for: base, in: .userDomainMask)[0].appendingPathComponent(path, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static var place: LibraryPlace {
        let caches = folder(.cachesDirectory, folderName)
        return LibraryPlace(support: folder(.applicationSupportDirectory, folderName), proxies: folder(.cachesDirectory, folderName + "/Proxies"),
                            lensProfiles: caches.appendingPathComponent("LensProfiles", isDirectory: true),
                            ownedOriginals: folder(.documentDirectory, uiTesting ? "LightmillUITest/Originals" : "Originals"),
                            downloadedOriginals: caches.appendingPathComponent("Originals", isDirectory: true), defaults: defaults)
    }

    /// The app's library, with a UI test's photos in it. Throws if it can't be opened or upgraded.
    @MainActor static func openLibrary() throws -> Library {
        let library = try Library(in: place), photos = uiTestPhotos
        library.importsPending += photos.count
        for url in photos { library.importOwnedCopy(url); library.importsPending -= 1 }
        return library
    }

    /// The photos a UI test asked to start with: a folder, one photo, or "generate" for a
    /// few the app makes itself (a sandboxed Mac build can't read a folder it wasn't given,
    /// except in Pictures).
    static var uiTestPhotos: [URL] {
        let args = ProcessInfo.processInfo.arguments
        guard uiTesting, let i = args.firstIndex(of: "-LightmillUITestPhotos"), i + 1 < args.count else { return [] }
        #if DEBUG
        if args[i + 1] == "generate" { return generatedTestPhotos() }
        #endif
        var isFolder: ObjCBool = false
        if FileManager.default.fileExists(atPath: args[i + 1], isDirectory: &isFolder), !isFolder.boolValue {
            return [URL(fileURLWithPath: args[i + 1])]
        }
        let folder = URL(fileURLWithPath: args[i + 1], isDirectory: true)
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files.filter { !$0.lastPathComponent.hasPrefix(".") }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    #if DEBUG
    /// For looking at the editor in a simulator, where it can't be tapped: open the first
    /// photo's editor at launch at this tab ("-LightmillOpenEditor Crop"), optionally with a
    /// slider brought forward ("-LightmillFocus Exposure").
    static var debugEditorTab: String? { argument("-LightmillOpenEditor") }
    static var debugFocus: String? { argument("-LightmillFocus") }

    static func argument(_ name: String) -> String? {
        let args = ProcessInfo.processInfo.arguments
        guard uiTesting, let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
        return args[i + 1]
    }

    /// Six JPEGs: colour fields with a white square, a day apart, so the grid has sections.
    static func generatedTestPhotos() -> [URL] {
        let folder = folder(.cachesDirectory, "LightmillUITest/Generated")
        let colours: [(CGFloat, CGFloat, CGFloat)] = [(0.8, 0.3, 0.2), (0.2, 0.6, 0.3), (0.2, 0.3, 0.8),
                                                       (0.7, 0.7, 0.65), (0.9, 0.8, 0.2), (0.4, 0.2, 0.5)]
        var urls: [URL] = []
        for (i, c) in colours.enumerated() {
            let w = 600, h = 400
            guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { continue }
            ctx.setFillColor(red: c.0, green: c.1, blue: c.2, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
            ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
            ctx.fill(CGRect(x: 40 + i * 60, y: 150, width: 100, height: 100))
            guard let image = ctx.makeImage() else { continue }
            let url = folder.appendingPathComponent(String(format: "TEST_%02d.jpg", i))
            guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else { continue }
            let date = String(format: "2026:03:%02d 12:00:00", i + 1)
            let props: [CFString: Any] = [kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: date]]
            CGImageDestinationAddImage(dest, image, props as CFDictionary)
            if CGImageDestinationFinalize(dest) { urls.append(url) }
        }
        return urls
    }
    #endif
}
