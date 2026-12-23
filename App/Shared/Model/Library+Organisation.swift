import Foundation
import LightmillCore
import SwiftUI

/// A short message after an organising action, offering Undo.
struct Toast: Identifiable, Equatable {
    let id = UUID()
    var message: String
    var undoable = true
    /// Something didn't go as asked (an import left raws out, or found known problems):
    /// it stays longer, with a button to close it sooner.
    var warning = false

    init(message: LocalizedStringResource, undoable: Bool = true, warning: Bool = false) {
        self.message = String(localized: message)
        self.undoable = undoable
        self.warning = warning
    }

    /// Seconds on screen.
    var duration: Double { warning ? 12 : 4 }
}

/// Organising actions. Each is one undo step in the store (so it can be undone on this
/// device, and the undo syncs like any change), and most say what they did in a toast.
extension Library {
    /// Runs an organising action, then shows `message` with Undo.
    func organise(_ failure: LocalizedStringResource, _ message: LocalizedStringResource?, _ body: () throws -> Void) {
        if attempt(failure, body), let message { toast = Toast(message: message) }
    }

    // MARK: Import template

    /// The metadata new photos get at import (synced).
    var importTemplate: ImportTemplate { (try? store.importTemplate()) ?? ImportTemplate() }

    func setImportTemplate(_ template: ImportTemplate) {
        attempt("Couldn't save the template") { try store.setImportTemplate(template) }
    }

    /// Sets free-text metadata ("title", "description", "creator", "rights"): only the
    /// fields that changed, as one undo step. Empty clears.
    func setMetadata(_ fields: [String: String], for photoID: String) {
        attempt("Couldn't save the details") {
            let changed = try fields.filter { key, value in
                (try store.metadata(key, for: photoID) ?? "") != value.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            guard !changed.isEmpty else { return }
            try store.undoable(String(localized: "Edit Details", comment: "An undo step")) {
                for (key, value) in changed {
                    let v = value.trimmingCharacters(in: .whitespacesAndNewlines)
                    try store.setMetadata(key, v.isEmpty ? nil : v, for: photoID)
                }
            }
        }
    }

    // MARK: Undo

    func undo() {
        attempt("Couldn't undo") {
            if let name = try store.undo() { toast = Toast(message: "Undid \(name)", undoable: false) }
        }
    }

    func redo() {
        attempt("Couldn't redo") {
            if let name = try store.redo() { toast = Toast(message: "Redid \(name)", undoable: false) }
        }
    }

    // MARK: Queries

    func photos(matching query: PhotoQuery, collapseStacks: Bool = false) -> [PhotoSummary] {
        do { return try store.photos(matching: query, collapseStacks: collapseStacks) } catch {
            lastError = "\(error)"
            return []
        }
    }

    func count(_ query: PhotoQuery) -> Int { (try? store.count(matching: query)) ?? 0 }

    func describe(_ filter: PhotoFilter) -> FilterDescription { store.describe(filter) }

    func suggestions(for text: String) -> [PhotoFilter] { (try? store.filterSuggestions(for: text)) ?? [] }

    // MARK: Trash

    func trash(_ ids: [String]) {
        organise("Couldn't move to the Trash", "Moved \(ids.count) photos to the Trash") { try store.trash(ids) }
    }

    func restore(_ ids: [String]) {
        organise("Couldn't put back", "Put back \(ids.count) photos") { try store.restore(ids) }
    }

    /// Removes photos from Lightmill now, on every device. Not undoable; files aren't touched.
    func deleteNow(_ ids: [String]) {
        attempt("Couldn't delete") {
            deleteOwnedOriginals(ids)   // while the store still knows where they are
            try store.withoutUndo { for id in ids { try store.removePhoto(id) } }
            for id in ids { try? FileManager.default.removeItem(at: proxies.url(id)) }
        }
    }

    func emptyTrash() {
        attempt("Couldn't empty the Trash") {
            deleteOwnedOriginals(try store.expiredTrash(olderThan: 0))
            for id in try store.emptyTrash(olderThan: 0) { try? FileManager.default.removeItem(at: proxies.url(id)) }
        }
    }

    // MARK: Albums

    func album(_ id: String?) -> Album? { id.flatMap { id in albums.first { $0.id == id } } }

    /// "Trips › Iceland", for pickers.
    func albumPath(_ id: String) -> String {
        var names: [String] = []
        var next: String? = id
        var seen: Set<String> = []
        while let current = next, seen.insert(current).inserted, let a = album(current) {
            names.insert(a.name, at: 0)
            next = a.parentID
        }
        return names.joined(separator: " › ")
    }

    @discardableResult
    func createAlbum(_ name: String, kind: Album.Kind = .album, in parent: String? = nil, query: PhotoQuery? = nil,
                     with photoIDs: [String] = []) -> String? {
        var id: String?
        organise("Couldn't create it", photoIDs.isEmpty ? nil : "Added \(photoIDs.count) photos to “\(name)”") {
            id = try store.createAlbum(name, kind: kind, in: parent, query: query, with: photoIDs)
        }
        if !photoIDs.isEmpty, let id { targetAlbumID = id }
        return id
    }

    func renameAlbum(_ id: String, to name: String) {
        organise("Couldn't rename", nil) { try store.renameAlbum(id, to: name) }
    }

    func moveAlbum(_ id: String, into parent: String?) {
        organise("Couldn't move", nil) { try store.moveAlbum(id, into: parent) }
    }

    func deleteAlbum(_ id: String) {
        let name = album(id)?.name ?? "album"
        organise("Couldn't delete", "Deleted “\(name)”") { try store.deleteAlbum(id) }
        if targetAlbumID == id { targetAlbumID = nil }
    }

    func setQuery(_ query: PhotoQuery, named name: String, forSmartAlbum id: String) {
        organise("Couldn't save the smart album", nil) { try store.setQuery(query, named: name, forSmartAlbum: id) }
    }

    /// Adds photos to an album, which becomes the target album for "Add to …".
    func addToAlbum(_ ids: [String], _ albumID: String) {
        let name = album(albumID)?.name ?? "album"
        organise("Couldn't add to the album", "Added \(ids.count) photos to “\(name)”") {
            try store.addPhotos(ids, toAlbum: albumID)
        }
        targetAlbumID = albumID
    }

    func addToTargetAlbum(_ ids: [String]) {
        guard let target = targetAlbumID, album(target)?.kind == .album else { return }
        addToAlbum(ids, target)
    }

    func removeFromAlbum(_ ids: [String], _ albumID: String) {
        organise("Couldn't remove from the album", "Removed \(ids.count) photos from “\(album(albumID)?.name ?? "album")”") {
            try store.removePhotos(ids, fromAlbum: albumID)
        }
    }

    func movePhotos(_ ids: [String], inAlbum albumID: String, before: String?) {
        organise("Couldn't reorder", nil) { try store.movePhotos(ids, inAlbum: albumID, before: before) }
    }

    func setCover(_ photoID: String, forAlbum albumID: String) {
        organise("Couldn't set the cover", nil) { try store.setCover(photoID, forAlbum: albumID) }
    }

    // MARK: Keywords

    func keyword(_ id: String) -> Keyword? { keywords.first { $0.id == id } }

    /// "Places › Iceland".
    func keywordTitle(_ id: String) -> String {
        ((try? store.keywordPath(id)) ?? []).map(\.name).joined(separator: " › ")
    }

    func noteKeywordUsed(_ id: String) {
        recentKeywordIDs = Array(([id] + recentKeywordIDs.filter { $0 != id }).prefix(12))
    }

    func addKeyword(_ id: String, to ids: [String]) {
        organise("Couldn't add the keyword", "Added “\(keyword(id)?.name ?? "keyword")” to \(ids.count) photos") {
            try store.addKeyword(id, to: ids)
        }
        noteKeywordUsed(id)
    }

    /// Adds a keyword typed as a path ("Places > Iceland" or "Places|Iceland"), creating it.
    func addKeyword(typed text: String, to ids: [String]) {
        let path = Self.keywordPath(typed: text)
        guard !path.isEmpty else { return }
        var id: String?
        organise("Couldn't add the keyword", "Added “\(path.last!)” to \(ids.count) photos") {
            id = try store.addKeyword(path: path, to: ids)
        }
        if let id { noteKeywordUsed(id) }
    }

    static func keywordPath(typed text: String) -> [String] {
        text.split(whereSeparator: { $0 == ">" || $0 == "|" || $0 == "›" })
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    func removeKeyword(_ id: String, from ids: [String]) {
        organise("Couldn't remove the keyword", "Removed “\(keyword(id)?.name ?? "keyword")” from \(ids.count) photos") {
            try store.removeKeyword(id, from: ids)
        }
    }

    func renameKeyword(_ id: String, to name: String) {
        organise("Couldn't rename the keyword", nil) { try store.renameKeyword(id, to: name) }
    }

    func moveKeyword(_ id: String, under parent: String?) {
        organise("Couldn't move the keyword", nil) { try store.moveKeyword(id, under: parent) }
    }

    func deleteKeyword(_ id: String) {
        organise("Couldn't delete the keyword", "Deleted “\(keyword(id)?.name ?? "keyword")”") { try store.deleteKeyword(id) }
        recentKeywordIDs.removeAll { $0 == id }
    }

    func mergeKeyword(_ id: String, into target: String) {
        organise("Couldn't merge", "Merged “\(keyword(id)?.name ?? "keyword")” into “\(keyword(target)?.name ?? "keyword")”") {
            try store.mergeKeyword(id, into: target)
        }
    }

    /// The keywords on any of these photos, with how many of them have each.
    func keywordUsage(on ids: [String]) -> [(keyword: Keyword, count: Int)] {
        var counts: [String: Int] = [:]
        var byID: [String: Keyword] = [:]
        for id in ids {
            for k in (try? store.keywords(for: id)) ?? [] { counts[k.id, default: 0] += 1; byID[k.id] = k }
        }
        return counts.compactMap { id, n in byID[id].map { ($0, n) } }
            .sorted { keywordTitle($0.keyword.id).localizedStandardCompare(keywordTitle($1.keyword.id)) == .orderedAscending }
    }

    func suggestKeywords(_ text: String) -> [[Keyword]] { (try? store.suggestKeywords(text)) ?? [] }

    // MARK: Stacks, shoots, labels

    func stack(_ ids: [String]) {
        organise("Couldn't stack", "Stacked \(ids.count) photos") { try store.stack(ids) }
    }

    func unstack(_ stackID: String) {
        organise("Couldn't unstack", "Unstacked") { try store.unstack(stackID) }
    }

    func removeFromStack(_ ids: [String]) {
        organise("Couldn't remove from the stack", nil) { try store.removeFromStack(ids) }
    }

    func setStackCover(_ id: String) {
        organise("Couldn't set the cover", nil) { try store.setStackCover(id) }
    }

    func stackMembers(_ stackID: String) -> [PhotoSummary] {
        photos(matching: PhotoQuery(all: [.stack(stackID)]))
    }

    /// Deletes a shoot: its photos move to the Trash (undoable), and the shoot is no longer
    /// listed until one is put back.
    func trashShoot(_ id: String) {
        guard let ids = try? store.shootPhotos(id), !ids.isEmpty else { return }
        trash(ids)
    }

    func renameShoot(_ id: String, to name: String) {
        organise("Couldn't rename the shoot", nil) { try store.renameShoot(id, to: name) }
    }

    func setLabelName(_ label: Int, _ name: String?) {
        organise("Couldn't rename the label", nil) { try store.setColorLabelName(label, name) }
    }

    // MARK: Apply mode

    func title(of tool: ApplyTool) -> String {
        switch tool {
        case .keyword(let id): return keywordTitle(id)
        case .colorLabel(let n): return labelTitle(n)
        case .rating(let n): return String(repeating: "★", count: n)
        case .album(let id): return album(id)?.name ?? String(localized: "Album")
        case .reject: return String(localized: "Reject")
        }
    }

    func symbol(of tool: ApplyTool) -> String {
        switch tool {
        case .keyword: "tag"
        case .colorLabel: "circle.fill"
        case .rating: "star.fill"
        case .album: "rectangle.stack"
        case .reject: "xmark.circle"
        }
    }

    /// The tool's colour: the label's own, red for reject, the accent otherwise.
    func tint(of tool: ApplyTool) -> Color {
        switch tool {
        case .colorLabel(let n): Thumbnail.labelColors[min(n, 4)]
        case .reject: Theme.reject
        case .rating: .yellow
        default: Theme.accent
        }
    }

    /// How apply mode marks the photos that have the tool.
    func mark(of tool: ApplyTool) -> ApplyMark {
        switch tool {
        case .rating(let n): ApplyMark(badge: .stars, title: String(repeating: "★", count: n), tint: tint(of: tool))
        case .reject: ApplyMark(badge: .reject, title: String(localized: "Rejected"), tint: tint(of: tool))
        case .colorLabel(let n): ApplyMark(badge: .label(n), title: title(of: tool), tint: tint(of: tool))
        case .keyword: ApplyMark(symbol: "tag.fill", title: title(of: tool), tint: tint(of: tool))
        case .album: ApplyMark(symbol: "rectangle.stack.fill", title: title(of: tool), tint: tint(of: tool))
        }
    }

    /// Gives photos the tool or takes it off, as one step to undo (apply mode's drag).
    func apply(_ tool: ApplyTool, to ids: [String], add: Bool) {
        attempt("Couldn't apply \(title(of: tool))") { try store.set(tool, add, on: ids) }
        if add, case .keyword(let id) = tool { noteKeywordUsed(id) }
        if case .album(let id) = tool { targetAlbumID = id }
    }

    /// Toggles a tool on photos (see `LightmillStore.toggle`). No toast: the photos show it.
    func apply(_ tool: ApplyTool, to ids: [String]) {
        attempt("Couldn't apply \(title(of: tool))") { try store.toggle(tool, on: ids) }
        if case .keyword(let id) = tool { noteKeywordUsed(id) }
        if case .album(let id) = tool { targetAlbumID = id }
    }

    /// The photos that already have what the tool applies, to mark them in apply mode.
    func photosHaving(_ tool: ApplyTool) -> Set<String> {
        switch tool {
        case .keyword(let id): return (try? store.photoIDs(withKeyword: id)) ?? []
        case .colorLabel(let n): return Set(photos(matching: PhotoQuery(all: [.colorLabel(n)])).map(\.id))
        case .rating(let n): return Set(photos(matching: PhotoQuery(all: [.rating(min: n, max: n)])).map(\.id))
        case .album(let id): return Set((try? store.photoIDs(inAlbum: id)) ?? [])
        case .reject: return Set(photos(matching: PhotoQuery(all: [.rejected(true)])).map(\.id))
        }
    }

    // MARK: Drops

    /// Whether photos can be dropped on this sidebar item.
    func acceptsDrop(on scope: LibraryScope) -> Bool {
        if isReadOnly { return false }
        return switch scope {
        case .album(let id): album(id)?.kind == .album
        case .keyword, .label, .trash, .rejected: true
        default: false
        }
    }

    /// Photos dropped on a sidebar item: added to an album or keyword, labelled, or
    /// moved to the trash. Returns whether the item accepts drops.
    @discardableResult
    func drop(_ ids: [String], on scope: LibraryScope) -> Bool {
        guard !ids.isEmpty else { return false }
        switch scope {
        case .album(let id) where album(id)?.kind == .album: addToAlbum(ids, id)
        case .keyword(let id): addKeyword(id, to: ids)
        case .label(let n): attempt("Couldn't label") { try store.setColorLabel(n, true, for: ids) }
        case .trash: trash(ids)
        case .rejected: setRejected(true, for: ids)
        default: return false
        }
        return true
    }
}

/// Photos dragged inside Lightmill: a list of ids in a plain string, so no custom type has
/// to be declared.
enum PhotoDrag {
    static let prefix = "lightmill-photos:"

    static func payload(_ ids: [String]) -> String { prefix + ids.joined(separator: ",") }

    static func ids(_ items: [String]) -> [String] {
        items.flatMap { item -> [String] in
            guard item.hasPrefix(prefix) else { return [] }
            return item.dropFirst(prefix.count).split(separator: ",").map(String.init)
        }
    }
}
