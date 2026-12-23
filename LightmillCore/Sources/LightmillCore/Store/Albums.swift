import Foundation

/// An album, a smart album or a folder.
///
/// - Albums hold photos, in an order the user chooses. A photo can be in many.
/// - Smart albums hold a saved query; each device works out their photos itself.
/// - Folders hold albums, smart albums and folders, never photos.
public struct Album: Equatable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable { case album, smart, folder }
    public var id: String
    public var kind: Kind
    public var name: String
    public var parentID: String?
    public var coverPhotoID: String?
    /// For smart albums. nil if the query was written by a newer version of Lightmill.
    public var query: PhotoQuery?
    /// Order among its siblings (see `FractionalIndex`).
    public var position: String
    public var createdTime: Date
}

extension LightmillStore {
    // MARK: Reading

    func album(from r: [String: SQLiteDatabase.Value]) -> Album {
        let parent = r["parent_id"]?.string
        return Album(id: r["id"]?.string ?? "", kind: Album.Kind(rawValue: r["kind"]?.string ?? "") ?? .album,
                     name: r["name"]?.string ?? "", parentID: parent?.isEmpty == true ? nil : parent,
                     coverPhotoID: r["cover_photo_id"]?.string,
                     query: r["query"]?.string.flatMap { try? decoder.decode(PhotoQuery.self, from: Data($0.utf8)) },
                     position: r["position"]?.string ?? "", createdTime: Date(timeIntervalSince1970: r["created_time"]?.double ?? 0))
    }

    public func album(_ id: String) throws -> Album? {
        try live("albums", where: "id = ?", [.text(id)]).first.map(album(from:))
    }

    /// Every album, smart album and folder, in sidebar order (by parent, then position).
    public func albums() throws -> [Album] {
        try live("albums", where: "1 ORDER BY COALESCE(parent_id, ''), position, id", []).map(album(from:))
    }

    /// The contents of a folder (or the top level), in order. Items whose folder no
    /// longer exists show at the top level.
    public func albums(in parentID: String?) throws -> [Album] {
        let all = try albums()
        let ids = Set(all.map(\.id))
        return all.filter { a in
            let effective = a.parentID.flatMap { ids.contains($0) ? $0 : nil }
            return effective == parentID
        }
    }

    /// The albums (not smart albums) a photo is in.
    public func albums(containing photoID: String) throws -> [Album] {
        try db.query("""
            SELECT a.* FROM album_photos ap JOIN albums a ON a.id = ap.album_id AND a.deleted = 0
            WHERE ap.photo_id = ? AND ap.deleted = 0 ORDER BY a.name
            """, [.text(photoID)]).map(album(from:))
    }

    /// An album's photos in its order (ties, from concurrent adds, by photo id), skipping
    /// photos in the trash.
    public func photoIDs(inAlbum id: String) throws -> [String] {
        try db.query("""
            SELECT ap.photo_id FROM album_photos ap JOIN photos p ON p.id = ap.photo_id AND p.deleted = 0
            WHERE ap.album_id = ? AND ap.deleted = 0 AND NOT EXISTS (SELECT 1 FROM photo_fields f
                WHERE f.photo_id = p.id AND f.field = 'removed_time' AND f.deleted = 0 AND f.value IS NOT NULL)
            ORDER BY ap.position, ap.photo_id
            """, [.text(id)]).compactMap { $0["photo_id"]?.string }
    }

    func albumPositions(_ id: String) throws -> [(photo: String, position: String)] {
        try live("album_photos", where: "album_id = ? ORDER BY position, photo_id", [.text(id)])
            .map { ($0["photo_id"]?.string ?? "", $0["position"]?.string ?? "") }
    }

    func folderDescendants(_ id: String) throws -> Set<String> {
        let all = try albums()
        var children: [String: [String]] = [:]
        for a in all { children[a.parentID ?? "", default: []].append(a.id) }
        var out: Set<String> = []
        var stack = [id]
        while let a = stack.popLast() {
            guard out.insert(a).inserted else { continue }
            stack.append(contentsOf: children[a] ?? [])
        }
        return out
    }

    // MARK: Writing

    func writeAlbum(_ a: Album, deleted: Bool = false) throws {
        try write("albums", key: ["id": .text(a.id)], values: [
            "kind": .text(a.kind.rawValue), "name": .text(a.name), "parent_id": a.parentID.map(SyncValue.text) ?? .null,
            "cover_photo_id": a.coverPhotoID.map(SyncValue.text) ?? .null,
            "query": try a.query.map { .text(String(decoding: try encoder.encode($0), as: UTF8.self)) } ?? .null,
            "position": .text(a.position), "created_time": .double(a.createdTime.timeIntervalSince1970),
        ], deleted: deleted)
    }

    func checkParent(_ parentID: String?) throws {
        guard let parentID else { return }
        guard let parent = try album(parentID) else { throw StoreError.notFound(localized("folder")) }
        guard parent.kind == .folder else { throw StoreError.wrongKind(localized("only folders can hold albums")) }
    }

    /// Creates an album, smart album or folder at the end of `parentID` (a folder, or the
    /// top level), with these photos in it if it's an album. Returns its id.
    @discardableResult
    public func createAlbum(_ name: String, kind: Album.Kind = .album, in parentID: String? = nil,
                            query: PhotoQuery? = nil, with photoIDs: [String] = [], id: String = UUID().uuidString.lowercased()) throws -> String {
        try checkParent(parentID)
        let clean = Self.cleanedName(name)
        guard !clean.isEmpty else { throw StoreError.wrongKind(localized("an album needs a name")) }
        if kind == .smart && query == nil { throw StoreError.wrongKind(localized("a smart album needs a query")) }
        let last = try albums(in: parentID).last?.position
        return try undoable(kind == .folder ? localized("New Folder", comment: "An undo step")
                                : kind == .smart ? localized("New Smart Album", comment: "An undo step") : localized("New Album", comment: "An undo step")) {
            try writeAlbum(Album(id: id, kind: kind, name: clean, parentID: parentID, coverPhotoID: nil,
                                 query: kind == .smart ? query : nil, position: FractionalIndex.after(last), createdTime: currentDate))
            if !photoIDs.isEmpty { try addPhotos(photoIDs, toAlbum: id) }
            return id
        }
    }

    public func renameAlbum(_ id: String, to name: String) throws {
        guard var a = try album(id) else { throw StoreError.notFound(localized("album")) }
        let clean = Self.cleanedName(name)
        guard !clean.isEmpty else { throw StoreError.wrongKind(localized("an album needs a name")) }
        a.name = clean
        try undoable(localized("Rename", comment: "An undo step")) { try writeAlbum(a) }
    }

    /// Changes what a smart album shows, and its name if there's a new one.
    public func setQuery(_ query: PhotoQuery, named name: String? = nil, forSmartAlbum id: String) throws {
        try undoable(localized("Edit Smart Album", comment: "An undo step")) {
            if let name { try renameAlbum(id, to: name) }
            guard var a = try album(id) else { throw StoreError.notFound(localized("album")) }
            guard a.kind == .smart else { throw StoreError.wrongKind(localized("only smart albums have a query")) }
            a.query = query
            try writeAlbum(a)
        }
    }

    public func setCover(_ photoID: String?, forAlbum id: String) throws {
        guard var a = try album(id) else { throw StoreError.notFound(localized("album")) }
        a.coverPhotoID = photoID
        try undoable(localized("Set Cover", comment: "An undo step")) { try writeAlbum(a) }
    }

    /// Moves an album or folder into a folder (or the top level), before `beforeID` (one
    /// of that folder's items) or at the end.
    public func moveAlbum(_ id: String, into parentID: String?, before beforeID: String? = nil) throws {
        guard var a = try album(id) else { throw StoreError.notFound(localized("album")) }
        try checkParent(parentID)
        if let parentID, try folderDescendants(id).contains(parentID) { throw StoreError.wouldCreateCycle }
        let siblings = try albums(in: parentID).filter { $0.id != id }
        if let beforeID, let i = siblings.firstIndex(where: { $0.id == beforeID }) {
            a.position = FractionalIndex.between(i > 0 ? siblings[i - 1].position : nil, siblings[i].position)
        } else {
            a.position = FractionalIndex.after(siblings.last?.position)
        }
        a.parentID = parentID
        try undoable(localized("Move", comment: "An undo step")) { try writeAlbum(a) }
    }

    /// Deletes an album or smart album, or a folder with everything in it. Photos are never
    /// deleted.
    public func deleteAlbum(_ id: String) throws {
        try undoable(localized("Delete", comment: "An undo step")) {
            let all = Dictionary(try albums().map { ($0.id, $0) }, uniquingKeysWith: { $1 })
            for aid in try folderDescendants(id) {
                for (photo, position) in try albumPositions(aid) {
                    try write("album_photos", key: ["album_id": .text(aid), "photo_id": .text(photo)],
                              values: ["position": .text(position)], deleted: true)
                }
                if let a = all[aid] { try writeAlbum(a, deleted: true) }
            }
        }
    }

    /// Adds photos to the end of an album, in the given order. Photos already in it stay
    /// where they are.
    public func addPhotos(_ photoIDs: [String], toAlbum id: String) throws {
        guard let a = try album(id) else { throw StoreError.notFound(localized("album")) }
        guard a.kind == .album else { throw StoreError.wrongKind(localized("photos can only be added to albums")) }
        let existing = try albumPositions(id)
        let present = Set(existing.map(\.photo))
        var seen: Set<String> = []
        let new = photoIDs.filter { !present.contains($0) && seen.insert($0).inserted }
        let keys = FractionalIndex.keys(new.count, between: existing.last?.position, nil)
        try undoable(localized("Add to Album", comment: "An undo step")) {
            for (photo, key) in zip(new, keys) {
                try write("album_photos", key: ["album_id": .text(id), "photo_id": .text(photo)], values: ["position": .text(key)])
            }
        }
    }

    public func removePhotos(_ photoIDs: [String], fromAlbum id: String) throws {
        let positions = Dictionary(try albumPositions(id).map { ($0.photo, $0.position) }, uniquingKeysWith: { $1 })
        try undoable(localized("Remove from Album", comment: "An undo step")) {
            for photo in Set(photoIDs) {
                guard let position = positions[photo] else { continue }
                try write("album_photos", key: ["album_id": .text(id), "photo_id": .text(photo)],
                          values: ["position": .text(position)], deleted: true)
            }
        }
    }

    /// Moves photos (keeping their relative order) to just before `beforeID`, or to the
    /// end. Only the moved photos' rows change.
    public func movePhotos(_ photoIDs: [String], inAlbum id: String, before beforeID: String?) throws {
        let moving = Set(photoIDs)
        let rest = try albumPositions(id).filter { !moving.contains($0.photo) }
        let current = try albumPositions(id).map(\.photo)
        let ordered = current.filter { moving.contains($0) }
        var lower: String?, upper: String?
        if let beforeID, let i = rest.firstIndex(where: { $0.photo == beforeID }) {
            lower = i > 0 ? rest[i - 1].position : nil
            upper = rest[i].position
        } else {
            lower = rest.last?.position
        }
        let keys = upper == nil ? FractionalIndex.keys(ordered.count, between: lower, nil)
                                : FractionalIndex.keys(ordered.count, between: lower, upper)
        try undoable(localized("Reorder", comment: "An undo step")) {
            for (photo, key) in zip(ordered, keys) {
                try write("album_photos", key: ["album_id": .text(id), "photo_id": .text(photo)], values: ["position": .text(key)])
            }
        }
    }
}
