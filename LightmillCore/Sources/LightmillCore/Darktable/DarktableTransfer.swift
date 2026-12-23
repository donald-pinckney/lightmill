import Foundation

/// One-time transfers between darktable and Lightmill (no live sync between the two).
public enum DarktableTransfer {
    public struct ImportResult: Equatable, Sendable {
        public var added: [String] = []
        /// Already in Lightmill; left alone so Lightmill edits aren't overwritten.
        public var alreadyPresent: [String] = []
        /// In the darktable library, but the raw file couldn't be found.
        public var missing: [LibraryImage] = []
        /// The Lightmill photo each imported (or already present) library image became.
        public var photoIDs: [Int64: String] = [:]
    }

    /// Imports a darktable library: photos, edits, ratings, rejects and colour labels; each
    /// film roll becomes a shoot, darktable's groups become stacks, its tags (from the
    /// library and the sidecars) become keywords (darktable's own `darktable|…` tags are
    /// skipped), and its title, description, creator, publisher, rights, notes, version
    /// name and location become metadata. The import isn't part of the undo history.
    ///
    /// - Parameters:
    ///   - locate: finds the raw file for a library image on this device (darktable's
    ///     paths come from the computer it ran on), or nil if it isn't here.
    ///   - locator: turns a file URL into this device's locator for it (a security-scoped
    ///     bookmark on Apple platforms, the path elsewhere).
    public static func importLibrary(_ library: DarktableLibrary, into store: LightmillStore,
                                     locate: (LibraryImage) -> URL?,
                                     locator: (URL) throws -> Data = { Data($0.path.utf8) }) throws -> ImportResult {
        var result = ImportResult()
        var shoots: [Int64: String] = [:]
        var groups: [Int64: [(imageID: Int64, photoID: String)]] = [:]
        let libraryTags = try library.tags(), metadata = try library.metadata(), locations = try library.locations()
        try store.withoutUndo {
            for image in try library.images() {
                // A file that can't be found or read is reported, not fatal to the import.
                guard let url = locate(image), let key = try? PhotoKey.forFile(at: url, version: Int(image.version)) else {
                    result.missing.append(image)
                    continue
                }
                let info = PhotoInfo(key: key, filename: image.filename, captureTime: image.dateTaken, maker: image.maker,
                                     model: image.model, lens: image.lens, width: image.width, height: image.height,
                                     exposureBias: image.exposureBias, orientation: image.orientation)
                result.photoIDs[image.id] = info.id
                if try store.photo(info.id) != nil {
                    result.alreadyPresent.append(info.id)
                    continue
                }
                try store.addPhoto(info)
                try store.save(EditDocument(darktable: try library.history(imageID: image.id), isRaw: info.isRaw), for: info.id)
                if image.rating > 0 { try store.setRating(image.rating, for: info.id) }
                if image.rejected { try store.setRejected(true, for: info.id) }
                if !image.colorLabels.isEmpty { try store.setColorLabels(image.colorLabels, for: info.id) }
                // Tags from the library, and any the sidecar has that it doesn't (a sidecar
                // edited elsewhere); darktable's own "darktable|…" tags are its bookkeeping.
                var tags = libraryTags[image.id] ?? []
                let sidecarURL = url.deletingLastPathComponent().appendingPathComponent(sidecarName(for: url, version: Int(image.version)))
                if let data = try? Data(contentsOf: sidecarURL), let sidecar = try? XMPSidecar(data: data) {
                    tags += sidecar.tags.filter { !tags.contains($0) }
                }
                for tag in tags where !tag.hasPrefix("darktable|") {
                    let path = LightmillStore.keywordPath(fromDarktableTag: tag)
                    if !path.isEmpty { try store.addKeyword(path: path, to: [info.id]) }
                }
                for (key, value) in metadata[image.id] ?? [:] { try store.setMetadata(key, value, for: info.id) }
                if let place = locations[image.id] {
                    try store.setMetadata("location", Self.location(place.latitude, place.longitude, place.altitude), for: info.id)
                }
                try store.addOriginal(.device(id: store.deviceID, locator: try locator(url)), for: info.id)
                if shoots[image.filmRollID] == nil {
                    let name = LightmillStore.defaultShootName(sourceFolder: image.folder, captureDates: image.dateTaken.map { [$0] } ?? [])
                    shoots[image.filmRollID] = try store.createShoot(name, source: image.folder)
                }
                try store.setShoot(shoots[image.filmRollID]!, for: [info.id])
                groups[image.groupID, default: []].append((image.id, info.id))
                result.added.append(info.id)
            }
            for (leader, members) in groups.sorted(by: { $0.key < $1.key }) where members.count > 1 {
                let cover = members.first { $0.imageID == leader }?.photoID ?? members[0].photoID
                try store.stack(members.map(\.photoID), cover: cover)
            }
        }
        return result
    }

    /// Where a photo was taken, as stored in its "location" metadata: "latitude,longitude"
    /// or "latitude,longitude,altitude" (degrees, metres), until Lightmill has a map.
    public static func location(_ latitude: Double, _ longitude: Double, _ altitude: Double?) -> String {
        var s = String(format: "%.7f,%.7f", latitude, longitude)
        if let altitude { s += String(format: ",%.1f", altitude) }
        return s
    }

    /// darktable's sidecar name for a raw: "DSCF0001.RAF.xmp", or "DSCF0001_01.RAF.xmp"
    /// for duplicate 1.
    public static func sidecarName(for raw: URL, version: Int) -> String {
        guard version > 0 else { return raw.lastPathComponent + ".xmp" }
        return String(format: "%@_%02d.%@.xmp", raw.deletingPathExtension().lastPathComponent, version, raw.pathExtension)
    }

    /// A darktable sidecar for a Lightmill photo: its edit, rating, labels and tags. Pass the
    /// existing sidecar's contents to keep everything else in it. darktable reads it when
    /// the folder is imported (or with "load sidecar file"). With it, notes about what of the
    /// edit it doesn't have, or not exactly.
    public static func sidecar(for photoID: String, in store: LightmillStore, existing: Data? = nil) throws -> (data: Data, notes: [RenderNote]) {
        var sidecar = (existing.flatMap { try? XMPSidecar(data: $0) }) ?? XMPSidecar()
        // Versions the latest darktable release reads (see DarktableRelease).
        let (history, notes) = try store.graph(for: photoID).forDarktable()
        sidecar.setHistory(history.forDarktableRelease())
        let summary = try store.summary(photoID)
        sidecar.setRating(summary?.rating ?? 0, rejected: summary?.rejected ?? false)
        sidecar.setColorLabels(summary?.colorLabels ?? [])
        sidecar.setTags(try store.keywordPaths(for: photoID).map { $0.joined(separator: "|") })
        return (sidecar.data(), notes)
    }
}
