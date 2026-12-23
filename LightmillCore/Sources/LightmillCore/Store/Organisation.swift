import Foundation

/// A shoot: the photos from one import. Shoots replace folders as the thing that syncs
/// (a folder only describes one copy of a photo on one device). Every photo is in one.
public struct Shoot: Equatable, Sendable, Identifiable {
    public var id: String
    public var name: String
    /// Where the photos came from on the importing device (a folder path), for information.
    public var source: String?
    public var createdTime: Date
    public var photoCount: Int
    public var firstCapture: Date?
    public var lastCapture: Date?
}

extension LightmillStore {
    // MARK: Shoots

    /// Folder names that say nothing about the shoot: camera card folders like
    /// "100FUJI" or "DCIM", and generic places.
    static func isGenericFolderName(_ name: String) -> Bool {
        let generic: Set<String> = ["dcim", "camera", "pictures", "photos", "images", "downloads", "desktop", "import",
                                    "imports", "untitled folder", "new folder", "documents", "raw", "raws", "jpg", "jpeg",
                                    "originals", "tmp", "temp", "inbox"]
        if generic.contains(name.lowercased()) { return true }
        // Camera folders: three digits, then a few letters ("100CANON", "101MSDCF", "100_FUJI",
        // "100APPLE"). Some cameras use fewer than DCF's five.
        return (6...8).contains(name.count) && name.prefix(3).allSatisfy(\.isNumber)
            && name.dropFirst(3).allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" }
    }

    /// The default name for a new shoot: the source folder's name if it's meaningful,
    /// otherwise the capture date ("22 Nov 2026", or a range), as the camera's clock had it
    /// (`captureCalendar`), whatever this device's time zone.
    public static func defaultShootName(sourceFolder: String?, captureDates: [Date],
                                        calendar: Calendar = LightmillStore.captureCalendar) -> String {
        if let folder = sourceFolder.map({ ($0 as NSString).lastPathComponent }), !folder.isEmpty, !isGenericFolderName(folder) {
            return folder
        }
        let dates = captureDates.sorted()
        guard let first = dates.first, let last = dates.last else { return "Import" }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_GB")
        f.calendar = calendar
        f.timeZone = calendar.timeZone
        f.dateFormat = "d MMM yyyy"
        if calendar.isDate(first, inSameDayAs: last) { return f.string(from: first) }
        let a = calendar.dateComponents([.year, .month], from: first), b = calendar.dateComponents([.year, .month], from: last)
        let day = DateFormatter()
        day.locale = f.locale; day.calendar = calendar; day.timeZone = calendar.timeZone
        if a == b { day.dateFormat = "d"; return "\(day.string(from: first))–\(f.string(from: last))" }
        if a.year == b.year { day.dateFormat = "d MMM"; return "\(day.string(from: first)) – \(f.string(from: last))" }
        return "\(f.string(from: first)) – \(f.string(from: last))"
    }

    @discardableResult
    public func createShoot(_ name: String, source: String? = nil, id: String = UUID().uuidString.lowercased()) throws -> String {
        try write("shoots", key: ["id": .text(id)], values: [
            "name": .text(Self.cleanedName(name)), "source": source.map(SyncValue.text) ?? .null,
            "created_time": .double(currentDate.timeIntervalSince1970),
        ])
        return id
    }

    public func setShoot(_ shootID: String, for photoIDs: [String]) throws {
        try undoable(localized("Move to Shoot", comment: "An undo step")) {
            for p in photoIDs { try setField(p, "shoot", .text(shootID)) }
        }
    }

    public func renameShoot(_ id: String, to name: String) throws {
        guard let row = try live("shoots", where: "id = ?", [.text(id)]).first else { throw StoreError.notFound(localized("shoot")) }
        let clean = Self.cleanedName(name)
        guard !clean.isEmpty else { throw StoreError.wrongKind(localized("a shoot needs a name")) }
        try undoable(localized("Rename Shoot", comment: "An undo step")) {
            try write("shoots", key: ["id": .text(id)], values: [
                "name": .text(clean), "source": SyncValue(row["source"]), "created_time": SyncValue(row["created_time"]),
            ])
        }
    }

    /// Moves every photo of one shoot into another and deletes the first.
    public func mergeShoot(_ id: String, into target: String) throws {
        guard id != target, let row = try live("shoots", where: "id = ?", [.text(id)]).first else { return }
        try undoable(localized("Merge Shoots", comment: "An undo step")) {
            let photos = try live("photo_fields", where: "field = 'shoot' AND value = ?", [.text(id)]).compactMap { $0["photo_id"]?.string }
            for p in photos { try setField(p, "shoot", .text(target)) }
            try write("shoots", key: ["id": .text(id)], values: [
                "name": SyncValue(row["name"]), "source": SyncValue(row["source"]), "created_time": SyncValue(row["created_time"]),
            ], deleted: true)
        }
    }

    /// The photos of a shoot that aren't in the Trash, for moving a whole shoot there.
    public func shootPhotos(_ id: String) throws -> [String] {
        try db.query("""
            SELECT p.id AS id FROM photo_fields f JOIN photos p ON p.id = f.photo_id AND p.deleted = 0
            WHERE f.field = 'shoot' AND f.deleted = 0 AND f.value = ? AND NOT EXISTS (SELECT 1 FROM photo_fields t
                WHERE t.photo_id = p.id AND t.field = 'removed_time' AND t.deleted = 0 AND t.value IS NOT NULL)
            ORDER BY p.id
            """, [.text(id)]).compactMap { $0["id"]?.string }
    }

    /// Shoots with their photo counts and capture range (photos in the trash don't count),
    /// newest first.
    public func shoots() throws -> [Shoot] {
        var stats: [String: (n: Int, first: Double?, last: Double?)] = [:]
        for r in try db.query("""
            SELECT f.value AS shoot, COUNT(*) AS n, MIN(p.capture_time) AS first, MAX(p.capture_time) AS last
            FROM photo_fields f JOIN photos p ON p.id = f.photo_id AND p.deleted = 0
            WHERE f.field = 'shoot' AND f.deleted = 0 AND NOT EXISTS (SELECT 1 FROM photo_fields t
                WHERE t.photo_id = p.id AND t.field = 'removed_time' AND t.deleted = 0 AND t.value IS NOT NULL)
            GROUP BY f.value
            """) {
            if let s = r["shoot"]?.string { stats[s] = (Int(r["n"]?.int ?? 0), r["first"]?.double, r["last"]?.double) }
        }
        return try live("shoots", where: "1", []).map { r in
            let id = r["id"]?.string ?? ""
            let s = stats[id]
            return Shoot(id: id, name: r["name"]?.string ?? "", source: r["source"]?.string,
                         createdTime: Date(timeIntervalSince1970: r["created_time"]?.double ?? 0), photoCount: s?.n ?? 0,
                         firstCapture: s?.first.map(Date.init(timeIntervalSince1970:)),
                         lastCapture: s?.last.map(Date.init(timeIntervalSince1970:)))
        }.sorted { ($0.lastCapture ?? $0.createdTime, $0.id) > ($1.lastCapture ?? $1.createdTime, $1.id) }
    }

    /// Finishes an import: puts the photos in a new shoot (named from the source folder
    /// or the capture dates), stacks RAW+JPEG pairs and gives them the import template's
    /// metadata (`ImportTemplate`). Returns the shoot's id.
    @discardableResult
    public func finishImport(_ photoIDs: [String], sourceFolder: String?,
                             calendar: Calendar = LightmillStore.captureCalendar) throws -> String? {
        let infos = try photoIDs.compactMap { try photo($0) }
        guard !infos.isEmpty else { return nil }
        return try withoutUndo {
            let name = Self.defaultShootName(sourceFolder: sourceFolder, captureDates: infos.compactMap(\.captureTime), calendar: calendar)
            let shoot = try createShoot(name, source: sourceFolder)
            for p in infos { try setField(p.id, "shoot", .text(shoot)) }
            for pair in StackDetector.rawJpegPairs(infos) where try pair.allSatisfy({ try stackID(of: $0) == nil }) {
                try stack(pair, cover: pair[0])
            }
            try applyImportTemplate(try importTemplate(), to: infos.map(\.id))
            return shoot
        }
    }

    // MARK: Stacks

    public func stackID(of photoID: String) throws -> String? {
        try field(photoID, "stack")?.string
    }

    /// Stacks photos behind a cover (the first photo if none is given). Photos already in
    /// stacks join the first of those stacks. Returns the stack's id.
    @discardableResult
    public func stack(_ photoIDs: [String], cover: String? = nil) throws -> String {
        guard photoIDs.count > 1 else { throw StoreError.wrongKind(localized("a stack needs at least two photos")) }
        return try undoable(localized("Stack", comment: "An undo step")) {
            let existing = try photoIDs.compactMap { try stackID(of: $0) }
            let id = existing.first ?? UUID().uuidString.lowercased()
            var members = Set(photoIDs)
            for other in Set(existing) { members.formUnion(try stackMembers(other)) }
            for p in members { try setField(p, "stack", .text(id)) }
            for other in Set(existing) where other != id {
                try write("stacks", key: ["id": .text(other)], values: ["cover_photo_id": .null], deleted: true)
            }
            let coverID = try cover ?? stackCover(id) ?? photoIDs[0]
            try write("stacks", key: ["id": .text(id)], values: ["cover_photo_id": .text(coverID)])
            return id
        }
    }

    public func unstack(_ stackID: String) throws {
        try undoable(localized("Unstack", comment: "An undo step")) {
            for p in try stackMembers(stackID) { try setField(p, "stack", .null) }
            try write("stacks", key: ["id": .text(stackID)], values: ["cover_photo_id": .null], deleted: true)
        }
    }

    /// Takes photos out of their stacks. A stack left with one photo is dissolved.
    public func removeFromStack(_ photoIDs: [String]) throws {
        try undoable(localized("Remove from Stack", comment: "An undo step")) {
            var touched: Set<String> = []
            for p in photoIDs {
                guard let s = try stackID(of: p) else { continue }
                touched.insert(s)
                try setField(p, "stack", .null)
            }
            for s in touched {
                let left = try stackMembers(s)
                if left.count < 2 {
                    try unstack(s)
                } else if let cover = try stackCover(s), !left.contains(cover) {
                    try write("stacks", key: ["id": .text(s)], values: ["cover_photo_id": .text(left[0])])
                }
            }
        }
    }

    public func setStackCover(_ photoID: String) throws {
        guard let s = try stackID(of: photoID) else { throw StoreError.notFound(localized("stack")) }
        try undoable(localized("Set Cover", comment: "An undo step")) {
            try write("stacks", key: ["id": .text(s)], values: ["cover_photo_id": .text(photoID)])
        }
    }

    /// The stack's photos (live, not in the trash), in capture order.
    public func stackMembers(_ stackID: String) throws -> [String] {
        try photos(matching: PhotoQuery(all: [.stack(stackID)])).map(\.id)
    }

    /// The stack's cover: the chosen photo, or its first photo if that's gone.
    public func stackCover(_ stackID: String) throws -> String? {
        let chosen = try live("stacks", where: "id = ?", [.text(stackID)]).first?["cover_photo_id"]?.string
        let members = try stackMembers(stackID)
        if let chosen, members.contains(chosen) { return chosen }
        return members.first
    }

    // MARK: Trash

    /// Moves photos to the trash. They leave every view and album until restored, and are
    /// removed for good by `emptyTrash` after 30 days. The files are never touched.
    public func trash(_ photoIDs: [String]) throws {
        let now = currentDate.timeIntervalSince1970
        try undoable(localized("Move to Trash", comment: "An undo step")) {
            for p in photoIDs { try setField(p, "removed_time", .double(now)) }
        }
    }

    public func restore(_ photoIDs: [String]) throws {
        try undoable(localized("Put Back", comment: "An undo step")) {
            for p in photoIDs { try setField(p, "removed_time", .null) }
        }
    }

    /// What importing this photo again means.
    public enum ImportStatus: Equatable, Sendable {
        /// Not in the library: it's added.
        case new
        /// In the trash: importing it again says it's wanted, so it's put back.
        case inTrash
        /// Already in the library, with its edit and marks, which importing keeps.
        case inLibrary
    }

    public func importStatus(_ photoID: String) throws -> ImportStatus {
        guard try photo(photoID) != nil else { return .new }
        switch try field(photoID, "removed_time") {
        case nil, .null?: return .inLibrary
        default: return .inTrash
        }
    }

    public func trashedPhotos() throws -> [PhotoSummary] {
        try photos(matching: PhotoQuery(all: [.trashed(true)]))
    }

    public static let trashRetention: TimeInterval = 30 * 86_400

    /// Removes photos that have been in the trash longer than `olderThan`. Returns their
    /// ids (the app deletes their local caches). Not undoable.
    @discardableResult
    public func emptyTrash(olderThan age: TimeInterval = trashRetention) throws -> [String] {
        let ids = try expiredTrash(olderThan: age)
        try db.transaction { for id in ids { try removePhoto(id) } }
        return ids
    }

    /// The photos `emptyTrash(olderThan:)` would remove, while their records (and where
    /// their originals are) still exist.
    public func expiredTrash(olderThan age: TimeInterval = trashRetention) throws -> [String] {
        let cutoff = currentDate.timeIntervalSince1970 - age
        return try live("photo_fields", where: "field = 'removed_time' AND value IS NOT NULL AND value <= ?", [.double(cutoff)])
            .compactMap { $0["photo_id"]?.string }
    }

    // MARK: Marks, for several photos at once (undoable)

    public func setRating(_ stars: Int, for photoIDs: [String]) throws {
        try undoable(stars == 0 ? "Clear Rating" : "Rate") { for p in photoIDs { try setRating(stars, for: p) } }
    }

    public func setRejected(_ rejected: Bool, for photoIDs: [String]) throws {
        try undoable(rejected ? "Reject" : "Unreject") { for p in photoIDs { try setRejected(rejected, for: p) } }
    }

    /// Keeps one photo, with a star if it has none, and rejects the others it was compared with.
    public func keep(_ photoID: String, rejecting others: [String]) throws {
        try undoable(localized("Keep Only This", comment: "An undo step")) {
            try setRating(max(try summary(photoID)?.rating ?? 0, 1), for: photoID)
            try setRejected(false, for: photoID)
            try setRejected(true, for: others)
        }
    }

    /// Adds or removes one colour label, leaving the photos' other labels alone.
    public func setColorLabel(_ label: Int, _ on: Bool, for photoIDs: [String]) throws {
        try undoable(localized("Label", comment: "An undo step")) {
            for p in photoIDs {
                var labels = try summary(p)?.colorLabels ?? []
                if on { labels.insert(label) } else { labels.remove(label) }
                try setColorLabels(labels, for: p)
            }
        }
    }

    // MARK: Settings that sync

    public func setting(_ key: String) throws -> String? {
        try live("settings", where: "key = ?", [.text(key)]).first?["value"]?.string
    }

    public func setSetting(_ key: String, _ value: String?) throws {
        try write("settings", key: ["key": .text(key)], values: ["value": value.map(SyncValue.text) ?? .null], deleted: value == nil)
    }

    /// The user's names for the colour labels (0 red, 1 yellow, 2 green, 3 blue, 4 purple).
    public func colorLabelNames() throws -> [Int: String] {
        var out: [Int: String] = [:]
        for i in 0..<5 { if let n = try setting("label_name.\(i)"), !n.isEmpty { out[i] = n } }
        return out
    }

    public func setColorLabelName(_ label: Int, _ name: String?) throws {
        let clean = name.map(Self.cleanedName)
        try undoable(localized("Rename Label", comment: "An undo step")) { try setSetting("label_name.\(label)", clean?.isEmpty == true ? nil : clean) }
    }
}

/// Finds photos that belong together.
public enum StackDetector {
    static let rendered: Set<String> = ["jpg", "jpeg", "heic", "heif", "hif", "png", "tif", "tiff", "avif", "jxl", "webp"]

    /// RAW+JPEG (or HEIF) pairs from one camera: the same file name apart from the
    /// extension, taken within two seconds of each other (or both without a time). The
    /// raw comes first, to be the cover.
    public static func rawJpegPairs(_ photos: [PhotoInfo]) -> [[String]] {
        var groups: [String: [PhotoInfo]] = [:]
        for p in photos where p.key.version == 0 {
            groups[(p.filename as NSString).deletingPathExtension.lowercased(), default: []].append(p)
        }
        var out: [[String]] = []
        for (_, group) in groups.sorted(by: { $0.key < $1.key }) where group.count > 1 {
            let ext = { (p: PhotoInfo) in (p.filename as NSString).pathExtension.lowercased() }
            let raws = group.filter { !rendered.contains(ext($0)) }
            let others = group.filter { rendered.contains(ext($0)) }
            guard let raw = raws.first, raws.count == 1, !others.isEmpty else { continue }
            let together = others.filter { o in
                switch (raw.captureTime, o.captureTime) {
                case let (a?, b?): return abs(a.timeIntervalSince(b)) <= 2
                case (nil, nil): return true
                default: return false
                }
            }
            if !together.isEmpty { out.append([raw.id] + together.map(\.id)) }
        }
        return out
    }
}
