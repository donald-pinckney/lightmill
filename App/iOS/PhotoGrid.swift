import LightmillCore
import SwiftUI
import UIKit

/// The iPhone and iPad photo grid, on `UICollectionView` so that large libraries scroll
/// smoothly and touch handling is UIKit's own.
///
/// - Grouped by day, month or year (pinch to change, like Photos), or flat in an album's
///   own order. Date headers stay pinned while their photos scroll.
/// - Tap opens a photo; in Select mode it selects, and a sideways drag across photos
///   selects (or deselects) a run of them, scrolling when it nears the top or bottom.
///   Each date heading has Select.
/// - In apply mode, tap toggles the tool and photos that have it wear a chip naming it.
/// - Touch and hold for the context menu, or to drag photos to the sidebar (iPad), to
///   another app, or to a new place in an album.
/// - Pull down to sync.
struct PhotoGrid: UIViewRepresentable {
    @Environment(Library.self) private var library
    let photos: [PhotoSummary]
    /// Group by date (false for albums in their own order).
    let grouped: Bool
    @Binding var selection: Set<String>
    let selecting: Bool
    /// In apply mode: the photos that have the tool.
    let applyHits: Set<String>?
    /// In apply mode: the chip those photos wear.
    var applyMark: ApplyMark? = nil
    /// In apply mode: the tool, to show a drag's change before it's made.
    var applyTool: ApplyTool? = nil
    /// In apply mode: gives photos the tool (true) or takes it off, at the end of a drag.
    var applyMany: ([String], Bool) -> Void = { _, _ in }
    /// A manual album whose order dragging changes.
    let reorderAlbum: String?
    let open: (String) -> Void
    let apply: (String) -> Void
    /// The context menu for a photo, given the photos it applies to (the selection, if
    /// the photo is part of it).
    let menu: (PhotoSummary, [String]) -> UIMenu?
    /// `Library.editsRevision`: when it changes, visible thumbnails are checked against
    /// their photos' edits.
    var editsRevision = 0

    /// Cell size and grouping for each pinch level.
    static let levels: [(size: CGFloat, grouping: DateGranularity)] = [(180, .day), (100, .day), (60, .month), (34, .year)]

    func makeCoordinator() -> PhotoGridCoordinator { PhotoGridCoordinator() }

    func makeUIView(context: Context) -> UICollectionView {
        context.coordinator.makeCollectionView(self, library: library)
    }

    func updateUIView(_ view: UICollectionView, context: Context) {
        context.coordinator.update(self, library: library)
    }
}

/// What the layout needs, in a box the layout's closure can hold without reaching into the
/// coordinator.
final class PhotoGridLayoutState {
    var zoom: Int
    /// The target cell size at this zoom level.
    var cellSize: CGFloat
    var grouped = true
    init(zoom: Int, cellSize: CGFloat) {
        self.zoom = zoom
        self.cellSize = cellSize
    }
}

final class PhotoGridCoordinator: NSObject, UICollectionViewDelegate, UICollectionViewDragDelegate,
                                  UICollectionViewDropDelegate, UIGestureRecognizerDelegate {
    struct Section: Equatable {
        let id: String
        let title: String?
        let ids: [String]
    }

    private var grid: PhotoGrid?
    private var library: Library?
    private weak var collectionView: UICollectionView?
    private var dataSource: UICollectionViewDiffableDataSource<String, String>?
    private var sections: [Section] = []
    private var byID: [String: PhotoSummary] = [:]
    /// Photo ids in grid order, and each one's position in it.
    private var order: [String] = []
    private var position: [String: Int] = [:]
    private let layoutState: PhotoGridLayoutState
    private var selectPan: UIPanGestureRecognizer?

    private var dragAnchor: (index: Int, adding: Bool, base: Set<String>)?
    /// Apply mode's drag: where it started, whether it gives the tool or takes it off (the
    /// opposite of what the first photo had), and the photos it covers so far. They show
    /// the change as the finger crosses them; it's made, as one step, when the drag ends.
    private var applyDrag: (index: Int, adding: Bool, run: Set<String>)?
    private var autoscroll: CADisplayLink?
    private var autoscrollSpeed: CGFloat = 0

    static let zoomKey = "grid.zoom"

    override init() {
        let saved = LocalData.defaults.object(forKey: Self.zoomKey) as? Int ?? 1
        let zoom = min(max(saved, 0), PhotoGrid.levels.count - 1)
        layoutState = PhotoGridLayoutState(zoom: zoom, cellSize: PhotoGrid.levels[zoom].size)
        super.init()
    }

    // MARK: Building

    func makeCollectionView(_ grid: PhotoGrid, library: Library) -> UICollectionView {
        self.grid = grid
        self.library = library
        layoutState.grouped = grid.grouped

        let cv = UICollectionView(frame: .zero, collectionViewLayout: Self.makeLayout(layoutState))
        cv.accessibilityIdentifier = "photoGrid"
        // Clear: the screen's canvas shows through, the same colour behind the navigation
        // bar, so nothing slides over a seam when the content moves.
        cv.backgroundColor = .clear
        cv.alwaysBounceVertical = true
        cv.keyboardDismissMode = .onDrag
        cv.delegate = self
        cv.dragDelegate = self
        cv.dropDelegate = self
        cv.dragInteractionEnabled = true
        collectionView = cv

        let cellRegistration = UICollectionView.CellRegistration<PhotoCell, String> { [weak self] cell, _, id in
            self?.configure(cell, id)
        }
        let dataSource = UICollectionViewDiffableDataSource<String, String>(collectionView: cv) { cv, indexPath, id in
            cv.dequeueConfiguredReusableCell(using: cellRegistration, for: indexPath, item: id)
        }
        let headerRegistration = UICollectionView.SupplementaryRegistration<DateHeader>(
            elementKind: UICollectionView.elementKindSectionHeader) { [weak self] header, _, indexPath in
            self?.configure(header, section: indexPath.section)
        }
        dataSource.supplementaryViewProvider = { cv, _, indexPath in
            cv.dequeueConfiguredReusableSupplementary(using: headerRegistration, for: indexPath)
        }
        self.dataSource = dataSource

        cv.addGestureRecognizer(UIPinchGestureRecognizer(target: self, action: #selector(pinched(_:))))
        let pan = UIPanGestureRecognizer(target: self, action: #selector(dragSelect(_:)))
        pan.delegate = self
        pan.isEnabled = false
        cv.addGestureRecognizer(pan)
        // Scrolling waits to see whether a drag is sideways (selecting) first. Outside
        // Select mode the selection pan is disabled, so it fails at once.
        cv.panGestureRecognizer.require(toFail: pan)
        selectPan = pan

        update(grid, library: library)
        return cv
    }

    static func makeLayout(_ state: PhotoGridLayoutState) -> UICollectionViewLayout {
        UICollectionViewCompositionalLayout { _, environment in
            let size = state.cellSize
            let spacing: CGFloat = 2
            let width = environment.container.effectiveContentSize.width
            let columns = max(1, Int((width + spacing) / (size + spacing)))
            let fraction = 1 / CGFloat(columns)
            let item = NSCollectionLayoutItem(layoutSize: NSCollectionLayoutSize(widthDimension: .fractionalWidth(fraction),
                                                                                 heightDimension: .fractionalHeight(1)))
            item.contentInsets = NSDirectionalEdgeInsets(top: spacing / 2, leading: spacing / 2,
                                                         bottom: spacing / 2, trailing: spacing / 2)
            let group = NSCollectionLayoutGroup.horizontal(
                layoutSize: NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .fractionalWidth(fraction)),
                subitems: [item])
            let section = NSCollectionLayoutSection(group: group)
            if state.grouped {
                let header = NSCollectionLayoutBoundarySupplementaryItem(
                    layoutSize: NSCollectionLayoutSize(widthDimension: .fractionalWidth(1), heightDimension: .estimated(44)),
                    elementKind: UICollectionView.elementKindSectionHeader, alignment: .top)
                header.pinToVisibleBounds = true
                header.zIndex = 2
                section.boundarySupplementaryItems = [header]
            }
            return section
        }
    }

    // MARK: Updating

    func update(_ new: PhotoGrid, library: Library) {
        let old = grid
        grid = new
        self.library = library
        guard let cv = collectionView, let dataSource else { return }

        // Dragging sideways selects in Select mode, and applies the tool in apply mode.
        selectPan?.isEnabled = new.selecting || new.applyHits != nil
        cv.dragInteractionEnabled = new.applyHits == nil

        let groupingChanged = old?.grouped != new.grouped
        layoutState.grouped = new.grouped
        let newSections = makeSections(new)
        let changed = new.photos.filter { p in byID[p.id].map { $0 != p } ?? false }.map(\.id)
        let structureChanged = newSections != sections || dataSource.snapshot().numberOfSections == 0

        byID = Dictionary(new.photos.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        sections = newSections
        order = newSections.flatMap(\.ids)
        position = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })

        if structureChanged {
            var snapshot = NSDiffableDataSourceSnapshot<String, String>()
            for s in newSections {
                snapshot.appendSections([s.id])
                snapshot.appendItems(s.ids, toSection: s.id)
            }
            let kept = changed.filter { position[$0] != nil }
            if !kept.isEmpty { snapshot.reconfigureItems(kept) }
            dataSource.apply(snapshot, animatingDifferences: false)
            // Headers carry the title and the Select button; sections may have moved.
            refreshVisible()
        } else if !changed.isEmpty {
            var snapshot = dataSource.snapshot()
            snapshot.reconfigureItems(changed)
            dataSource.apply(snapshot, animatingDifferences: false)
        }
        if groupingChanged { cv.collectionViewLayout.invalidateLayout() }

        let stateChanged = old == nil || old?.selecting != new.selecting || old?.applyHits != new.applyHits || old?.applyMark != new.applyMark
            || old?.selection != new.selection
        if stateChanged || old?.editsRevision != new.editsRevision { refreshVisible() }
    }

    func makeSections(_ grid: PhotoGrid) -> [Section] {
        // The data source needs each id once.
        var seen = Set<String>()
        let photos = grid.photos.filter { seen.insert($0.id).inserted }
        guard grid.grouped else { return [Section(id: "all", title: nil, ids: photos.map(\.id))] }
        let grouping = PhotoGrid.levels[layoutState.zoom].grouping
        return DateGrouping.group(photos, by: grouping, calendar: LightmillStore.captureCalendar).map { g in
            Section(id: g.start.map { "\(grouping)-\($0.timeIntervalSince1970)" } ?? "undated",
                    title: g.start.map { Self.title($0, grouping) } ?? String(localized: "No date"),
                    ids: g.photoIDs)
        }
    }

    static func title(_ date: Date, _ g: DateGranularity) -> String {
        var style: Date.FormatStyle = switch g {
        case .year: .dateTime.year()
        case .month: .dateTime.year().month(.wide)
        case .day: .dateTime.weekday(.abbreviated).day().month(.abbreviated).year()
        }
        style.timeZone = LightmillStore.captureCalendar.timeZone
        return date.formatted(style)
    }

    /// Re-applies selection, apply-mode chips and header buttons to what's on screen.
    /// Cells scrolled in later are configured fresh.
    func refreshVisible() {
        guard let cv = collectionView, let dataSource else { return }
        for indexPath in cv.indexPathsForVisibleItems {
            if let cell = cv.cellForItem(at: indexPath) as? PhotoCell, let id = dataSource.itemIdentifier(for: indexPath) {
                configure(cell, id)
            }
        }
        for indexPath in cv.indexPathsForVisibleSupplementaryElements(ofKind: UICollectionView.elementKindSectionHeader) {
            if let header = cv.supplementaryView(forElementKind: UICollectionView.elementKindSectionHeader, at: indexPath) as? DateHeader {
                configure(header, section: indexPath.section)
            }
        }
    }

    func configure(_ cell: PhotoCell, _ id: String) {
        guard let grid, let library, var photo = byID[id] else { return }
        var has = grid.applyHits?.contains(id) == true
        if let drag = applyDrag, drag.run.contains(id), let tool = grid.applyTool {
            photo = photo.applying(tool, drag.adding)
            has = drag.adding
        }
        cell.show(photo, library: library, selected: grid.selecting && grid.applyHits == nil && grid.selection.contains(id),
                  applied: has ? grid.applyMark : nil, editsRevision: grid.editsRevision)
    }

    func configure(_ header: DateHeader, section index: Int) {
        guard let grid, sections.indices.contains(index) else { return }
        let section = sections[index]
        header.show(title: section.title ?? "", large: layoutState.zoom >= 2)
        if grid.selecting {
            let ids = Set(section.ids)
            let all = ids.isSubset(of: grid.selection)
            header.showButton(all ? String(localized: "Deselect") : String(localized: "Select")) { [weak self] in
                guard let grid = self?.grid else { return }
                grid.selection = all ? grid.selection.subtracting(ids) : grid.selection.union(ids)
            }
        } else {
            header.showButton(nil, action: nil)
        }
    }

    // MARK: Taps, menus, drag and drop

    func collectionView(_ cv: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        cv.deselectItem(at: indexPath, animated: false)
        guard let grid, let id = dataSource?.itemIdentifier(for: indexPath) else { return }
        if grid.applyHits != nil {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            grid.apply(id)
        } else if grid.selecting {
            grid.selection = grid.selection.symmetricDifference([id])
        } else {
            grid.open(id)
        }
    }

    /// The selection in grid order if `id` is part of it, otherwise just `id`.
    func targets(_ id: String) -> [String] {
        guard let grid, grid.selection.contains(id) else { return [id] }
        return order.filter(grid.selection.contains)
    }

    func collectionView(_ cv: UICollectionView, contextMenuConfigurationForItemsAt indexPaths: [IndexPath],
                        point: CGPoint) -> UIContextMenuConfiguration? {
        guard let grid, grid.applyHits == nil, let indexPath = indexPaths.first,
              let id = dataSource?.itemIdentifier(for: indexPath), let photo = byID[id] else { return nil }
        let ids = grid.selecting ? targets(id) : [id]
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in grid.menu(photo, ids) }
    }

    func collectionView(_ cv: UICollectionView, itemsForBeginning session: UIDragSession,
                        at indexPath: IndexPath) -> [UIDragItem] {
        guard grid?.applyHits == nil, let id = dataSource?.itemIdentifier(for: indexPath) else { return [] }
        let ids = targets(id)
        let item = UIDragItem(itemProvider: NSItemProvider(object: PhotoDrag.payload(ids) as NSString))
        item.localObject = ids
        return [item]
    }

    func collectionView(_ cv: UICollectionView, canHandle session: UIDropSession) -> Bool {
        grid?.reorderAlbum != nil && session.localDragSession != nil
    }

    func collectionView(_ cv: UICollectionView, dropSessionDidUpdate session: UIDropSession,
                        withDestinationIndexPath destinationIndexPath: IndexPath?) -> UICollectionViewDropProposal {
        guard grid?.reorderAlbum != nil, session.localDragSession != nil else {
            return UICollectionViewDropProposal(operation: .forbidden)
        }
        return UICollectionViewDropProposal(operation: .move, intent: .insertAtDestinationIndexPath)
    }

    func collectionView(_ cv: UICollectionView, performDropWith drop: UICollectionViewDropCoordinator) {
        guard let album = grid?.reorderAlbum, let library else { return }
        let ids = drop.items.compactMap { $0.dragItem.localObject as? [String] }.flatMap { $0 }
        guard !ids.isEmpty else { return }
        // Before whichever photo ends up after the dropped ones (nil: at the end).
        var before: String?
        if let destination = drop.destinationIndexPath, let index = flatIndex(destination), index < order.count {
            before = order[index...].first { !ids.contains($0) }
        }
        library.movePhotos(ids, inAlbum: album, before: before)
    }

    func flatIndex(_ indexPath: IndexPath) -> Int? {
        guard sections.indices.contains(indexPath.section) else { return nil }
        return sections[..<indexPath.section].reduce(0) { $0 + $1.ids.count } + indexPath.item
    }

    // MARK: Pinch

    @objc func pinched(_ g: UIPinchGestureRecognizer) {
        guard g.state == .ended, let cv = collectionView, let grid, let library else { return }
        let zoom = layoutState.zoom
        let next = g.scale > 1.25 ? max(0, zoom - 1) : g.scale < 0.8 ? min(PhotoGrid.levels.count - 1, zoom + 1) : zoom
        guard next != zoom else { return }
        // Keep the photo under the fingers in view.
        let anchor = cv.indexPathForItem(at: g.location(in: cv)).flatMap { dataSource?.itemIdentifier(for: $0) }
        layoutState.zoom = next
        layoutState.cellSize = PhotoGrid.levels[next].size
        LocalData.defaults.set(next, forKey: Self.zoomKey)
        sections = []   // grouping may change with the level
        update(grid, library: library)
        UIView.animate(withDuration: 0.25) {
            cv.collectionViewLayout.invalidateLayout()
            cv.layoutIfNeeded()
        }
        if let anchor, let indexPath = dataSource?.indexPath(for: anchor) {
            cv.scrollToItem(at: indexPath, at: .centeredVertically, animated: false)
        }
    }

    // MARK: Drag to select

    func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        guard g === selectPan, let pan = g as? UIPanGestureRecognizer, let cv = collectionView else { return true }
        let v = pan.velocity(in: cv)
        return abs(v.x) > abs(v.y)
    }

    @objc func dragSelect(_ g: UIPanGestureRecognizer) {
        guard let cv = collectionView, let grid else { return }
        let point = g.location(in: cv)
        if let hits = grid.applyHits { return dragApply(g, point: point, hits: hits) }
        switch g.state {
        case .began:
            guard let indexPath = cv.indexPathForItem(at: point), let id = dataSource?.itemIdentifier(for: indexPath),
                  let index = position[id] else { return }
            dragAnchor = (index, !grid.selection.contains(id), grid.selection)
            extendSelection(to: point)
        case .changed:
            extendSelection(to: point)
            updateAutoscroll(point)
        default:
            dragAnchor = nil
            stopAutoscroll()
        }
    }

    // MARK: Drag to apply

    func dragApply(_ g: UIPanGestureRecognizer, point: CGPoint, hits: Set<String>) {
        guard let cv = collectionView, let grid else { return }
        switch g.state {
        case .began:
            guard let indexPath = cv.indexPathForItem(at: point), let id = dataSource?.itemIdentifier(for: indexPath),
                  let index = position[id] else { return }
            applyDrag = (index, !hits.contains(id), [])
            extendApply(to: point)
        case .changed:
            extendApply(to: point)
            updateAutoscroll(point)
        case .ended:
            stopAutoscroll()
            guard let drag = applyDrag else { return }
            // Only the photos that change; the cells keep showing the change until the
            // library reloads with it.
            let ids = order.filter { drag.run.contains($0) && hits.contains($0) != drag.adding }
            applyDrag = nil
            if !ids.isEmpty { grid.applyMany(ids, drag.adding) }
        default:
            stopAutoscroll()
            guard let drag = applyDrag else { return }
            applyDrag = nil
            refreshCells(drag.run)
        }
    }

    func extendApply(to point: CGPoint) {
        guard let drag = applyDrag, let cv = collectionView,
              let indexPath = cv.indexPathForItem(at: point), let id = dataSource?.itemIdentifier(for: indexPath),
              let index = position[id] else { return }
        let run = Set(order[min(drag.index, index)...max(drag.index, index)])
        guard run != drag.run else { return }
        applyDrag?.run = run
        if !run.subtracting(drag.run).isEmpty { UISelectionFeedbackGenerator().selectionChanged() }
        refreshCells(run.symmetricDifference(drag.run))
    }

    /// Shows these photos' cells again, if they're on screen.
    func refreshCells(_ ids: Set<String>) {
        guard let cv = collectionView, let dataSource else { return }
        for id in ids {
            guard let indexPath = dataSource.indexPath(for: id), let cell = cv.cellForItem(at: indexPath) as? PhotoCell else { continue }
            configure(cell, id)
        }
    }

    func extendSelection(to point: CGPoint) {
        guard let anchor = dragAnchor, let grid, let cv = collectionView,
              let indexPath = cv.indexPathForItem(at: point), let id = dataSource?.itemIdentifier(for: indexPath),
              let index = position[id] else { return }
        let run = Set(order[min(anchor.index, index)...max(anchor.index, index)])
        let selection = anchor.adding ? anchor.base.union(run) : anchor.base.subtracting(run)
        if selection != grid.selection { grid.selection = selection }
    }

    /// Near the top or bottom edge, the grid scrolls, faster the closer the finger is.
    func updateAutoscroll(_ point: CGPoint) {
        guard let cv = collectionView else { return }
        let visible = cv.bounds.inset(by: cv.adjustedContentInset)
        let edge: CGFloat = 70
        if point.y < visible.minY + edge {
            autoscrollSpeed = -(visible.minY + edge - point.y) / 4
        } else if point.y > visible.maxY - edge {
            autoscrollSpeed = (point.y - (visible.maxY - edge)) / 4
        } else {
            autoscrollSpeed = 0
        }
        if autoscrollSpeed == 0 {
            stopAutoscroll()
        } else if autoscroll == nil {
            let link = CADisplayLink(target: self, selector: #selector(autoscrollTick))
            link.add(to: .main, forMode: .common)
            autoscroll = link
        }
    }

    @objc func autoscrollTick() {
        guard let cv = collectionView, let pan = selectPan else { return stopAutoscroll() }
        let top = -cv.adjustedContentInset.top
        let bottom = max(top, cv.contentSize.height + cv.adjustedContentInset.bottom - cv.bounds.height)
        var offset = cv.contentOffset
        offset.y = min(max(offset.y + autoscrollSpeed, top), bottom)
        cv.contentOffset = offset
        if applyDrag != nil { extendApply(to: pan.location(in: cv)) } else { extendSelection(to: pan.location(in: cv)) }
    }

    func stopAutoscroll() {
        autoscroll?.invalidate()
        autoscroll = nil
        autoscrollSpeed = 0
    }

}

// MARK: - Cells

/// One photo in the grid: its thumbnail with the current edit, rating or reject mark,
/// colour labels, a stack count, and in apply mode whether it has the tool.
final class PhotoCell: UICollectionViewCell {
    private let imageView = UIImageView()
    private let unavailable = UIImageView(image: UIImage(systemName: "icloud"))
    private let stars = UILabel()
    private let reject = UIImageView()
    private var labelDots: [UIView] = []
    private var dotLabels: [Int] = []
    private let stackBadge = UILabel()
    /// Apply mode's chip naming the tool, on photos that have it.
    private let applyChip = UILabel()
    private var chipMark: ApplyMark?
    private var photoID: String?
    private var loading: Task<Void, Never>?
    private var showsStars = false
    /// The `Library.editsRevision` the thumbnail was loaded at.
    private var loadedRevision: Int?

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.backgroundColor = UIColor(Theme.surface)
        contentView.clipsToBounds = true
        contentView.layer.borderColor = UIColor(Theme.accent).cgColor

        imageView.contentMode = .scaleAspectFill
        imageView.clipsToBounds = true
        unavailable.tintColor = UIColor(Theme.inkTertiary)
        unavailable.isHidden = true

        stars.font = .systemFont(ofSize: 11, weight: .semibold)
        stars.textColor = .white
        stars.layer.shadowColor = UIColor.black.cgColor
        stars.layer.shadowOpacity = 0.6
        stars.layer.shadowRadius = 2
        stars.layer.shadowOffset = .zero

        reject.image = UIImage(systemName: "xmark.circle.fill",
                               withConfiguration: UIImage.SymbolConfiguration(paletteColors: [.white, UIColor(Theme.reject)]))

        stackBadge.font = .systemFont(ofSize: 11, weight: .bold)
        stackBadge.textColor = .white
        stackBadge.textAlignment = .center
        stackBadge.backgroundColor = UIColor.black.withAlphaComponent(0.5)
        stackBadge.layer.cornerRadius = 8
        stackBadge.clipsToBounds = true

        applyChip.backgroundColor = UIColor.black.withAlphaComponent(0.62)
        applyChip.layer.cornerRadius = 9
        applyChip.clipsToBounds = true
        applyChip.isHidden = true

        for view in [imageView, unavailable, stars, reject, stackBadge, applyChip] { contentView.addSubview(view) }
        isAccessibilityElement = true
    }

    required init?(coder: NSCoder) { fatalError("PhotoCell is created in code") }

    override func prepareForReuse() {
        super.prepareForReuse()
        loading?.cancel()
        loading = nil
        loadedRevision = nil
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let b = contentView.bounds
        imageView.frame = b
        unavailable.sizeToFit()
        unavailable.center = CGPoint(x: b.midX, y: b.midY)
        // The smallest cells (year view) show only the photo.
        let tiny = b.width < 50

        stars.isHidden = !showsStars || tiny
        // Bounds and centre rather than frames, so apply mode's pop (a transform) and
        // layout don't fight.
        let starSize = stars.sizeThatFits(CGSize(width: b.width, height: 40))
        stars.bounds.size = starSize
        stars.center = CGPoint(x: 5 + starSize.width / 2, y: b.height - 4 - starSize.height / 2)
        reject.bounds.size = CGSize(width: 16, height: 16)
        reject.center = CGPoint(x: 13, y: b.height - 13)

        // Apply mode's label grows (it's what's being applied); the others stay small.
        var x = b.width - 6
        for (dot, label) in zip(labelDots, dotLabels).reversed() {
            let size: CGFloat = chipMark?.badge == .label(label) ? 14 : 8
            x -= size
            dot.bounds.size = CGSize(width: size, height: size)
            dot.center = CGPoint(x: x + size / 2, y: b.height - 9)
            dot.layer.cornerRadius = size / 2
            dot.layer.borderWidth = size > 8 ? 2 : 0
            dot.isHidden = tiny
            x -= 3
        }

        stackBadge.sizeToFit()
        let badge = CGSize(width: stackBadge.bounds.width + 12, height: 16)
        stackBadge.frame = CGRect(x: b.width - badge.width - 5, y: 5, width: badge.width, height: badge.height)
        let chip = applyChip.intrinsicContentSize
        applyChip.bounds.size = CGSize(width: min(chip.width + 12, b.width - 10), height: 18)
        applyChip.center = CGPoint(x: 5 + applyChip.bounds.width / 2, y: 5 + 9)
        applyChip.alpha = tiny ? 0 : 1
    }

    /// The photo the chip was last shown for, so a chip appearing on the same photo (a
    /// tap in apply mode) pops in, while a reused cell's just shows.
    private var shownPhotoID: String?

    func showChip(_ mark: ApplyMark?, animated: Bool) {
        let appearing = mark != nil && chipMark == nil
        chipMark = mark
        // Stars marked in apply mode take the tool's colour and grow a little.
        let starsMarked = mark?.badge == .stars
        stars.textColor = starsMarked ? UIColor(mark!.tint) : .white
        stars.font = .systemFont(ofSize: starsMarked ? 14 : 11, weight: starsMarked ? .bold : .semibold)
        guard let mark else { applyChip.isHidden = true; return }
        if let badge = mark.badge {
            // The photo's own badge shows it; no chip beside it.
            applyChip.isHidden = true
            setNeedsLayout()
            guard appearing && animated else { return }
            let view: UIView? = switch badge {
            case .label(let n): dotLabels.firstIndex(of: n).map { labelDots[$0] }
            case .stars: stars
            case .reject: reject
            }
            if let view { pop(view) }
            return
        }
        let text = NSMutableAttributedString()
        if let symbol = mark.symbol, let image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 9, weight: .bold)) {
            text.append(NSAttributedString(attachment: NSTextAttachment(image: image.withTintColor(UIColor(mark.tint), renderingMode: .alwaysOriginal))))
            text.append(NSAttributedString(string: " "))
        }
        text.append(NSAttributedString(string: mark.title, attributes: [.foregroundColor: mark.symbol == nil ? UIColor(mark.tint) : UIColor.white]))
        text.addAttribute(.font, value: UIFont.systemFont(ofSize: 11, weight: .semibold), range: NSRange(location: 0, length: text.length))
        applyChip.attributedText = text
        applyChip.textAlignment = .center
        applyChip.lineBreakMode = .byTruncatingTail
        applyChip.isHidden = false
        setNeedsLayout()
        if appearing && animated { pop(applyChip) }
    }

    private func pop(_ view: UIView) {
        view.transform = CGAffineTransform(scaleX: 0.4, y: 0.4)
        UIView.animate(withDuration: 0.35, delay: 0, usingSpringWithDamping: 0.55, initialSpringVelocity: 0) {
            view.transform = .identity
        }
    }

    func show(_ photo: PhotoSummary, library: Library, selected: Bool, applied: ApplyMark?, editsRevision: Int) {
        var needsImage = loadedRevision != editsRevision
        if photoID != photo.id {
            photoID = photo.id
            imageView.image = nil
            unavailable.isHidden = true
            needsImage = true
        }
        imageView.alpha = photo.rejected ? 0.4 : 1
        reject.isHidden = !photo.rejected
        stars.text = String(repeating: "★", count: photo.rating)
        showsStars = !photo.rejected && photo.rating > 0
        stars.isHidden = !showsStars

        labelDots.forEach { $0.removeFromSuperview() }
        dotLabels = photo.colorLabels.sorted()
        labelDots = dotLabels.map { label in
            let dot = UIView()
            dot.backgroundColor = UIColor(Thumbnail.labelColors[min(label, 4)])
            dot.layer.cornerRadius = 4
            dot.layer.borderColor = UIColor.white.cgColor
            contentView.addSubview(dot)
            return dot
        }

        stackBadge.isHidden = photo.stackSize <= 1
        stackBadge.text = "\(photo.stackSize)"

        showChip(applied, animated: photoID == shownPhotoID)
        shownPhotoID = photoID
        contentView.layer.borderWidth = selected ? 3 : 0

        var parts = [photo.info.filename]
        if photo.rejected { parts.append(String(localized: "rejected")) } else if photo.rating > 0 { parts.append(String(localized: "\(photo.rating) stars")) }
        parts += photo.colorLabels.sorted().map { library.labelTitle($0) }
        if photo.stackSize > 1 { parts.append(String(localized: "stack of \(photo.stackSize)")) }
        if let applied { parts.append(String(localized: "has \(applied.title)", comment: "The photo has the apply-mode tool's keyword, label, album…")) }
        accessibilityLabel = parts.formatted(.list(type: .and, width: .narrow))
        accessibilityTraits = selected ? [.button, .selected] : [.button]

        // The thumbnail with the current edit: instant from the cache, rendered otherwise.
        // Only (re)loaded for a new photo or after edits changed, not when the selection
        // does. The old image stays up until the new one is ready, so re-edits don't flash.
        setNeedsLayout()
        guard needsImage else { return }
        loadedRevision = editsRevision
        loading?.cancel()
        let id = photo.id
        loading = Task { [weak self] in
            let image = await library.thumbnail(for: id)
            guard !Task.isCancelled, let self, self.photoID == id else { return }
            self.imageView.image = image.map { UIImage(cgImage: $0) }
            self.unavailable.isHidden = image != nil
        }
    }
}

/// A date heading, pinned while its photos scroll, with Select in Select mode.
final class DateHeader: UICollectionReusableView {
    private let title = UILabel()
    private let button = UIButton(type: .system)
    private var action: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = UIColor(Theme.canvas).withAlphaComponent(0.94)
        title.textColor = UIColor(Theme.ink)
        title.adjustsFontForContentSizeCategory = true
        button.tintColor = UIColor(Theme.accent)
        button.titleLabel?.font = .preferredFont(forTextStyle: .callout)
        button.addAction(UIAction { [weak self] _ in self?.action?() }, for: .touchUpInside)
        for view in [title, button] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            title.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            title.topAnchor.constraint(equalTo: topAnchor, constant: 9),
            title.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -7),
            title.trailingAnchor.constraint(lessThanOrEqualTo: button.leadingAnchor, constant: -8),
            button.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            button.centerYAnchor.constraint(equalTo: title.centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("DateHeader is created in code") }

    func show(title text: String, large: Bool) {
        title.text = text
        // Serif, like Lightmill's other titles; bigger when grouped by month or year.
        let size: CGFloat = large ? 22 : 17
        let base = UIFont.systemFont(ofSize: size, weight: .semibold)
        let font = base.fontDescriptor.withDesign(.serif).map { UIFont(descriptor: $0, size: size) } ?? base
        title.font = UIFontMetrics(forTextStyle: large ? .title3 : .headline).scaledFont(for: font)
        accessibilityTraits = .header
    }

    func showButton(_ label: String?, action: (() -> Void)?) {
        button.isHidden = label == nil
        button.setTitle(label, for: .normal)
        self.action = action
    }
}
