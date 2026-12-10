//
//  ComicLayoutViewModel.swift
//  DrawThingsStudio
//
//  State and editing operations for the Story Studio "Comic" mode: auto-layout of approved scenes
//  onto page templates, balloon planning/editing, the unplaced tray, and PDF/CBZ export.
//

import AppKit
import Combine
import CoreGraphics
import Foundation
import ImageIO
import OSLog
import SwiftData
import UniformTypeIdentifiers

nonisolated enum ExportFormat: String, CaseIterable, Sendable {
    case pdf, cbz

    var fileExtension: String { rawValue }
}

nonisolated enum ExportScope: String, CaseIterable, Sendable {
    case chapter, project
}

enum ComicLayoutError: LocalizedError, Equatable {
    case noProject
    case nothingToExport

    var errorDescription: String? {
        switch self {
        case .noProject: return "No comic project is selected."
        case .nothingToExport: return "There are no comic pages to export. Run Auto-layout first."
        }
    }
}

@MainActor
final class ComicLayoutViewModel: ObservableObject {

    static let exportFolderBookmarkKey = "dts.comicExportFolderBookmark"
    nonisolated static let defaultTemplateId = "grid2x2"

    private let logger = Logger(subsystem: "com.drawthingsstudio", category: "comic-layout")
    private let context: ModelContext

    @Published var chapter: StoryChapter? {
        didSet {
            guard oldValue?.id != chapter?.id else { return }
            clearCaches()
            selectedPage = chapter?.sortedPages.first
            selectedPlacement = nil
            selectedBalloon = nil
        }
    }
    /// The open project; used when no chapter is selected (project-scope export).
    @Published var selectedProject: StoryProject? {
        didSet { if oldValue?.id != selectedProject?.id { clearCaches() } }
    }
    @Published var selectedPage: ComicPage?
    @Published var selectedPlacement: ComicPanelPlacement?
    @Published var selectedBalloon: ComicBalloon?
    @Published var isExporting = false
    /// Set by Comic → Export (⌘E / ⇧⌘E); the layout view runs the export and clears it.
    @Published var exportRequest: ExportFormat?

    /// Decoded panel images keyed by variant id (keeps the Canvas preview fast).
    private var imageCache: [UUID: CGImage] = [:]
    /// Variant ids whose image could not be loaded (avoids re-reading the disk every frame).
    private var missingImages: Set<UUID> = []
    /// Bumped when the whole image cache is cleared; background decodes started before are dropped.
    private var imageCacheEpoch = 0
    /// Per-variant retry counter, bumped when a variant's failed load is reset; a failure from a
    /// background decode started before the reset is dropped so it can't undo the retry.
    private var imageRetryCounts: [UUID: Int] = [:]
    /// Decodes a variant image from its file path or stored data. Replaceable for tests.
    var imageDecoder: @Sendable (_ path: String?, _ data: Data?) -> CGImage? = { path, data in
        ComicLayoutViewModel.decodeImage(path: path, data: data)
    }

    /// Page-list thumbnails, keyed by page id and valid for one `thumbnailRevision` of the page.
    private struct Thumbnail { let revision: Int; let width: CGFloat; let image: CGImage }
    private var thumbnails: [UUID: Thumbnail] = [:]
    /// Per-page change counter, bumped by every edit that changes what the page looks like.
    private var pageChangeCounts: [UUID: Int] = [:]
    private var thumbnailRefreshTask: Task<Void, Never>?
    /// Quiet period after the last edit before stale thumbnails are re-rendered.
    var thumbnailDebounceNanoseconds: UInt64 = 250_000_000

    /// Number of decoded panel images held (for tests).
    var cachedImageCount: Int { imageCache.count }

    /// Change counter of the page's thumbnail; advances whenever the page is marked stale (for tests).
    func thumbnailChangeCount(for page: ComicPage) -> Int { pageChangeCounts[page.id, default: 0] }

    init(context: ModelContext) {
        self.context = context
    }

    // MARK: - Derived state

    var project: StoryProject? { chapter?.project ?? selectedProject }

    /// Approved scenes of the chapter that are not on any page, in story order (the tray).
    var unplacedApprovedScenes: [StoryScene] {
        guard let chapter else { return [] }
        let placed = placedSceneIds(in: chapter)
        return chapter.sortedScenes.filter { $0.isApproved && !placed.contains($0.id) }
    }

    /// Scenes of the chapter that are not approved yet and not on a page (shown greyed out in the
    /// tray). An unapproved scene that is still placed stays on its page as a grey placeholder.
    var unapprovedScenes: [StoryScene] {
        guard let chapter else { return [] }
        let placed = placedSceneIds(in: chapter)
        return chapter.sortedScenes.filter { !$0.isApproved && !placed.contains($0.id) }
    }

    /// A placement of the current chapter that still exists (not deleted), by id.
    func livePlacement(id: UUID) -> ComicPanelPlacement? {
        chapter?.pages.flatMap(\.placements).first { $0.id == id && !$0.isDeleted && $0.modelContext != nil }
    }

    func scene(id: UUID) -> StoryScene? {
        chapter?.scenes.first { $0.id == id }
    }

    private func placedSceneIds(in chapter: StoryChapter) -> Set<UUID> {
        Set(chapter.pages.flatMap(\.placements).map(\.sceneId))
    }

    private func rtl(_ chapter: StoryChapter?) -> Bool {
        chapter?.project?.comicReadingRTL ?? false
    }

    // MARK: - Geometry

    func pageSize(for page: ComicPage) -> CGSize {
        if let project = page.chapter?.project ?? project {
            return ComicPageRenderer.pageSize(for: project)
        }
        return ComicPageRenderer.pageSize(inches: CGSize(width: 6.625, height: 10.25))
    }

    /// Every slot of the page's template in page points (including empty ones), reading order.
    func slotRects(for page: ComicPage) -> [CGRect] {
        ComicTemplates.pageRects(for: ComicTemplates.template(id: page.templateId),
                                 pageSize: pageSize(for: page),
                                 rtl: rtl(page.chapter ?? chapter))
    }

    // MARK: - Pages

    @discardableResult
    func addPage(templateId: String = ComicLayoutViewModel.defaultTemplateId) -> ComicPage? {
        guard let chapter else { return nil }
        let page = ComicPage(sortOrder: (chapter.pages.map(\.sortOrder).max() ?? -1) + 1,
                             templateId: templateId)
        context.insert(page)
        attach(page, to: chapter)
        selectedPage = page
        return page
    }

    /// Deletes the page; its scenes return to the tray.
    func deletePage(_ page: ComicPage) {
        guard let chapter = page.chapter ?? chapter else { return }
        if selectedPage?.id == page.id { selectedPage = nil }
        if let p = selectedPlacement, page.placements.contains(where: { $0.id == p.id }) { clearPlacementSelection() }
        chapter.pages.removeAll { $0.id == page.id }
        thumbnails[page.id] = nil
        pageChangeCounts[page.id] = nil
        context.delete(page)
        renumberPages(chapter)
        if selectedPage == nil { selectedPage = chapter.sortedPages.first }
    }

    /// Moves a page by `offset` positions in reading order.
    func movePage(_ page: ComicPage, by offset: Int) {
        guard let chapter = page.chapter ?? chapter else { return }
        var pages = chapter.sortedPages
        guard let from = pages.firstIndex(where: { $0.id == page.id }) else { return }
        let to = min(max(from + offset, 0), pages.count - 1)
        guard to != from else { return }
        pages.insert(pages.remove(at: from), at: to)
        for (i, p) in pages.enumerated() { p.sortOrder = i }
        objectWillChange.send()
    }

    private func renumberPages(_ chapter: StoryChapter) {
        for (i, p) in chapter.sortedPages.enumerated() { p.sortOrder = i }
    }

    // MARK: - Keyboard

    /// Something the page editor can select with Tab: a panel, or a balloon in it.
    enum EditorElement: Equatable {
        case panel(UUID)
        case balloon(UUID)
    }

    /// The page `offset` steps from the selected one in reading order; nil past either end.
    /// With no page selected, moving forward starts at the first page.
    func adjacentPage(by offset: Int) -> ComicPage? {
        guard let pages = chapter?.sortedPages, !pages.isEmpty else { return nil }
        guard let current = selectedPage, let index = pages.firstIndex(where: { $0.id == current.id }) else {
            return offset > 0 ? pages.first : nil
        }
        let target = index + offset
        return pages.indices.contains(target) ? pages[target] : nil
    }

    /// Selects the page `offset` steps away and clears the panel selection. Returns false
    /// (and changes nothing) past either end.
    @discardableResult
    func selectAdjacentPage(by offset: Int) -> Bool {
        guard let page = adjacentPage(by: offset) else { return false }
        selectedPage = page
        clearPlacementSelection()
        return true
    }

    /// The selected page's panels in slot order, each followed by its balloons in drawing order.
    var editorElements: [EditorElement] {
        guard let page = selectedPage else { return [] }
        let slotCount = slotRects(for: page).count
        return page.placements
            .filter { $0.slotIndex >= 0 && $0.slotIndex < slotCount && scene(id: $0.sceneId) != nil }
            .sorted { $0.slotIndex < $1.slotIndex }
            .flatMap { p in
                [EditorElement.panel(p.id)] + p.balloons.sorted { $0.sortOrder < $1.sortOrder }.map { .balloon($0.id) }
            }
    }

    /// The selected balloon, else the selected panel.
    var selectedElement: EditorElement? {
        if let b = selectedBalloon { return .balloon(b.id) }
        if let p = selectedPlacement { return .panel(p.id) }
        return nil
    }

    /// Selects the next (or previous) panel or balloon on the page (Tab / ⇧Tab). With nothing
    /// selected it starts at the first (or last). Past either end it clears the selection and
    /// returns false, so Tab moves keyboard focus on instead of trapping it in the page.
    @discardableResult
    func selectNextElement(forward: Bool = true) -> Bool {
        let elements = editorElements
        guard !elements.isEmpty else { return false }
        guard let current = selectedElement, let i = elements.firstIndex(of: current) else {
            select(forward ? elements[0] : elements[elements.count - 1])
            return true
        }
        let target = i + (forward ? 1 : -1)
        guard elements.indices.contains(target) else {
            clearPlacementSelection()
            return false
        }
        select(elements[target])
        return true
    }

    private func select(_ element: EditorElement) {
        let placements = selectedPage?.placements ?? []
        switch element {
        case .panel(let id):
            selectPlacement(placements.first { $0.id == id })
            selectedBalloon = nil
        case .balloon(let id):
            guard let p = placements.first(where: { $0.balloons.contains { $0.id == id } }) else { return }
            selectPlacement(p)
            selectedBalloon = p.balloons.first { $0.id == id }
        }
    }

    /// Moves the selected balloon, or pans the selected panel's crop, by `delta` page points
    /// (arrow keys). Goes through `updateBalloon` / `updateCrop` like a drag, so the balloon
    /// becomes `userEdited`. Returns false when nothing is selected.
    @discardableResult
    func nudgeSelection(by delta: CGSize) -> Bool {
        guard let placement = selectedPlacement, let page = placement.page else { return false }
        let slots = slotRects(for: page)
        guard slots.indices.contains(placement.slotIndex) else { return false }
        let slot = slots[placement.slotIndex]
        if let b = selectedBalloon {
            guard slot.width > 0, slot.height > 0 else { return false }
            let start = drawnFrame(for: b) ?? storedFrame(b)
            let token = beginBalloonGesture(b)
            let frame = CGRect(x: min(max(start.minX + delta.width / slot.width, 0), 1 - start.width),
                               y: min(max(start.minY + delta.height / slot.height, 0), 1 - start.height),
                               width: start.width, height: start.height)
            updateBalloon(b, frame: frame, tail: nil, text: nil)
            endBalloonGesture(token)
        } else {
            let start = CGPoint(x: placement.cropOffsetX, y: placement.cropOffsetY)
            updateCrop(placement, offset: pannedOffset(placement, from: start, delta: delta, slot: slot))
        }
        return true
    }

    /// Multiplies the selected panel's crop zoom by `factor` (⌘+ / ⌘−). False without a selected panel.
    @discardableResult
    func zoomSelectedPanel(by factor: Double) -> Bool {
        guard let placement = selectedPlacement else { return false }
        updateCrop(placement, zoom: placement.cropZoom * factor)
        return true
    }

    /// Resets the selected panel's crop to fit, centred (⌘0). False without a selected panel.
    @discardableResult
    func resetSelectedPanelCrop() -> Bool {
        guard let placement = selectedPlacement else { return false }
        updateCrop(placement, zoom: 1, offset: .zero)
        return true
    }

    /// Adds a speech balloon to the selected panel and selects it (B). Nil without a selected panel.
    @discardableResult
    func addBalloonToSelectedPanel() -> ComicBalloon? {
        guard let placement = selectedPlacement else { return nil }
        return addBalloon(to: placement)
    }

    /// Deletes the selected balloon (⌫). False when no balloon is selected.
    @discardableResult
    func deleteSelectedBalloon() -> Bool {
        guard let b = selectedBalloon else { return false }
        deleteBalloon(b)
        return true
    }

    /// Clears the panel and balloon selection (Esc). False when nothing was selected.
    @discardableResult
    func deselectElement() -> Bool {
        guard selectedPlacement != nil || selectedBalloon != nil else { return false }
        clearPlacementSelection()
        return true
    }

    // MARK: - Auto-layout

    /// Creates pages for approved scenes that are not placed yet, appended after existing pages.
    /// Never deletes user pages; removes only placements whose scene was deleted (an unapproved
    /// scene keeps its placement, crop and edited balloons).
    func autoLayoutChapter() {
        guard let chapter else { return }
        for page in chapter.pages { removeStalePlacements(on: page) }

        let scenes = unplacedApprovedScenes
        guard !scenes.isEmpty else { return }
        let pageAspect = project.map { PanelSizing.pageAspect(for: $0) } ?? 6.625 / 10.25
        let inputs = scenes.map { scene in
            LayoutInputPanel(sceneId: scene.id, hint: scene.panelSizeHint,
                             imageAspect: imageAspect(for: scene, pageAspect: pageAspect))
        }
        let plan = ComicAutoLayout.planPages(inputs, pageAspect: pageAspect)
        var nextOrder = (chapter.pages.map(\.sortOrder).max() ?? -1) + 1
        var firstNew: ComicPage?
        for planned in plan {
            let page = ComicPage(sortOrder: nextOrder, templateId: planned.templateId)
            nextOrder += 1
            context.insert(page)
            attach(page, to: chapter)
            for (slot, sceneId) in planned.sceneIds.enumerated() {
                guard let scene = scene(id: sceneId) else { continue }
                createPlacement(for: scene, on: page, slot: slot)
            }
            firstNew = firstNew ?? page
        }
        if selectedPage == nil { selectedPage = firstNew }
        logger.info("Auto-layout created \(plan.count) page(s)")
    }

    /// Re-plans the page's balloons (user-edited balloons are kept) and drops stale placements.
    func relayoutPage(_ page: ComicPage) {
        removeStalePlacements(on: page)
        for placement in page.placements {
            guard let scene = scene(id: placement.sceneId, page: page) else { continue }
            rebuildBalloons(placement, scene: scene)
        }
        objectWillChange.send()
    }

    // MARK: - Templates & placement

    /// Placements beyond the new template's slot count return to the tray; empty slots stay empty.
    func setTemplate(_ templateId: String, for page: ComicPage) {
        page.templateId = templateId
        noteChanged(page)
        let count = ComicTemplates.template(id: templateId).slots.count
        for p in page.placements where p.slotIndex >= count || p.slotIndex < 0 {
            deletePlacement(p)
        }
        objectWillChange.send()
    }

    /// Puts the scene into `slot` of `page`. If the slot is occupied, the occupant swaps into the
    /// scene's previous slot, or returns to the tray when the scene came from the tray.
    func place(sceneId: UUID, on page: ComicPage, slot: Int) {
        guard slot >= 0, slot < ComicTemplates.template(id: page.templateId).slots.count,
              let scene = scene(id: sceneId, page: page) else { return }
        let existing = placement(forScene: sceneId, chapter: page.chapter ?? chapter)
        let occupant = page.placements.first { $0.slotIndex == slot }
        if let existing, let occupant, existing.id == occupant.id { return }

        if let occupant {
            if let existing, let fromPage = existing.page {
                let fromSlot = existing.slotIndex
                move(occupant, to: fromPage, slot: fromSlot)
            } else {
                deletePlacement(occupant)
            }
        }
        if let existing {
            move(existing, to: page, slot: slot)
        } else {
            createPlacement(for: scene, on: page, slot: slot)
        }
        objectWillChange.send()
    }

    /// Removes a placement from its page; the scene returns to the tray.
    func removePlacement(_ placement: ComicPanelPlacement) {
        deletePlacement(placement)
        objectWillChange.send()
    }

    func updateCrop(_ placement: ComicPanelPlacement, zoom: Double? = nil, offset: CGPoint? = nil) {
        if let zoom { placement.cropZoom = min(max(zoom, 1), 4) }
        if let offset {
            placement.cropOffsetX = Double(min(max(offset.x, -1), 1))
            placement.cropOffsetY = Double(min(max(offset.y, -1), 1))
        }
        noteChanged(placement.page)
        objectWillChange.send()
    }

    /// Crop offset after panning by `delta` page points from `start` (normalized), using the
    /// renderer's aspect-fill math. An axis with no overflow cannot pan.
    func pannedOffset(_ placement: ComicPanelPlacement, from start: CGPoint, delta: CGSize, slot: CGRect) -> CGPoint {
        guard let scene = scene(id: placement.sceneId, page: placement.page),
              let image = image(for: scene) else { return start }
        let r = ComicPageRenderer.imageRect(imageSize: CGSize(width: image.width, height: image.height),
                                            slot: slot, zoom: placement.cropZoom, offset: .zero)
        let overflowX = r.width - slot.width, overflowY = r.height - slot.height
        let dx = overflowX > 0.5 ? 2 * delta.width / overflowX : 0
        let dy = overflowY > 0.5 ? 2 * delta.height / overflowY : 0
        return CGPoint(x: min(max(start.x + dx, -1), 1), y: min(max(start.y + dy, -1), 1))
    }

    func selectPlacement(_ placement: ComicPanelPlacement?) {
        selectedPlacement = placement
        if let b = selectedBalloon, b.placement?.id != placement?.id { selectedBalloon = nil }
    }

    private func clearPlacementSelection() {
        selectedPlacement = nil
        selectedBalloon = nil
    }

    // MARK: - Balloons

    /// Applies user edits to a balloon and marks it `userEdited` (never touched automatically again).
    /// `frame`/`tail` are normalized within the panel.
    ///
    /// A new frame first stores the tail where it is drawn, so a tail the renderer moved off a grown
    /// balloon stays visible once the stored frame changes; during an editor drag
    /// (`beginBalloonGesture`) that happens once, at the start, not on every step. A new tail
    /// dragged into the drawn (grown) balloon also stores the drawn frame, so the tail counts as
    /// hidden there; during a drag this is decided against the frame the drag started with, so
    /// passing through the balloon leaves its frame as it was. A tail drawn without room when the
    /// drag started moves along with the balloon, just outside it, when a move gives it room (see
    /// `carryDroppedTail`). Text and kind edits leave the
    /// stored tail alone: the renderer moves it off the balloon as the text grows and back as it
    /// shrinks.
    func updateBalloon(_ b: ComicBalloon, frame: CGRect?, tail: CGPoint?, text: String?) {
        let gesture = balloonGesture?.id == b.id ? balloonGesture : nil
        let gestureFrame = gesture?.frame
        if let tail {
            if frame == nil {
                if let start = gestureFrame { storeFrame(b, start) }
                if let drawn = drawnFrame(for: b), drawn.contains(tail), !storedFrame(b).contains(tail) {
                    setFrame(b, drawn)
                }
            }
            b.tailX = Double(tail.x); b.tailY = Double(tail.y)
        } else if frame != nil, gestureFrame == nil {
            keepDrawnTail(b)
        }
        if let frame {
            setFrame(b, frame)
            if tail == nil, let dropped = gesture?.droppedTail { carryDroppedTail(b, dropped, to: frame) }
        }
        if let text { b.text = text }
        b.userEdited = true
        noteChanged(b.placement?.page)
        objectWillChange.send()
    }

    /// The balloon being dragged in the editor (move, resize or tail), the drag's `token`, and the
    /// balloon's stored frame then. `droppedTail`: when the drag started, the renderer had moved
    /// the tail off the grown balloon and then left it out for lack of room, so the tail can travel
    /// with the balloon. A stored tail outside the drawn balloon left out for lack of room (e.g.
    /// behind a later balloon) is not dropped: it keeps pointing where the user aimed it.
    private struct BalloonGesture {
        let id: UUID
        let token: UUID
        let frame: CGRect
        let droppedTail: DroppedTail?
    }
    /// A tail drawn without room. `tail`: that tail moved just outside `drawnFrame` (the balloon's
    /// drawn frame when the drag started), on the side it was on. `stored`: the stored tail then.
    private struct DroppedTail {
        let tail: CGPoint
        let drawnFrame: CGRect
        let stored: CGPoint
    }
    private var balloonGesture: BalloonGesture?

    /// Starts an editor drag on the balloon: stores its tail where it is drawn, once for the drag.
    /// `token` names the drag; only `endBalloonGesture` with the same token ends it.
    @discardableResult
    func beginBalloonGesture(_ b: ComicBalloon, token: UUID = UUID()) -> UUID {
        keepDrawnTail(b)
        let tail = CGPoint(x: b.tailX, y: b.tailY)
        var dropped: DroppedTail?
        if b.kind != .caption, drawnTail(for: b) == nil, !storedFrame(b).contains(tail),
           let n = drawnFrame(for: b), n.contains(tail) {
            dropped = DroppedTail(tail: CGPoint(x: tail.x, y: tail.y < b.y ? n.minY - 0.03 : n.maxY + 0.03),
                                  drawnFrame: n, stored: tail)
        }
        balloonGesture = BalloonGesture(id: b.id, token: token, frame: storedFrame(b), droppedTail: dropped)
        return token
    }

    /// Ends the editor drag `token` names; does nothing for nil or for another drag's token (an
    /// end that arrives after the next drag has begun).
    func endBalloonGesture(_ token: UUID?) {
        guard let token, balloonGesture?.token == token else { return }
        balloonGesture = nil
    }

    /// Moves a dropped tail along with the balloon's new `frame`, just outside it on its side, kept
    /// inside the panel (`ComicPageRenderer.clampedTip`). The renderer draws it there only with
    /// room (tip inside the panel, the tail clear of the panel edge and of balloons drawn later)
    /// and leaves it out otherwise, so it reappears once there is room. Exception: when it has no
    /// room at the new place (or would land past the panel edge) but the balloon as drawn still
    /// covers the tail stored when the drag started (a resize or a nudge), that stored tail is
    /// kept, so it comes back as before (e.g. as the text shrinks).
    private func carryDroppedTail(_ b: ComicBalloon, _ dropped: DroppedTail, to frame: CGRect) {
        let dx = frame.minX - dropped.drawnFrame.minX, dy = frame.minY - dropped.drawnFrame.minY
        let carried = CGPoint(x: dropped.tail.x + dx, y: dropped.tail.y + dy)
        let tail = clampedTail(b, carried)
        b.tailX = Double(tail.x); b.tailY = Double(tail.y)
        // No room there (past the panel edge, or the renderer leaves it out): keep the stored tail
        // if the balloon covers it, rather than draw a stub on the edge.
        if tail != carried || drawnTail(for: b) == nil, let own = drawnFrame(for: b), own.contains(dropped.stored) {
            b.tailX = Double(dropped.stored.x); b.tailY = Double(dropped.stored.y)
        }
    }

    /// `p` kept inside the balloon's panel the way the renderer keeps a tail tip
    /// (`ComicPageRenderer.clampedTip`), so a tail dragged or carried to the edge stays drawn.
    func clampedTail(_ b: ComicBalloon, _ p: CGPoint) -> CGPoint {
        guard let placement = b.placement, let size = panelSize(for: placement), let n = drawnFrame(for: b) else {
            let m = ComicPageRenderer.tipInset
            return CGPoint(x: min(max(p.x, m), 1 - m), y: min(max(p.y, m), 1 - m))
        }
        return ComicPageRenderer.clampedTip(p, kind: b.kind, frame: n, panelSize: size)
    }

    private func storedFrame(_ b: ComicBalloon) -> CGRect {
        CGRect(x: b.x, y: b.y, width: b.width, height: b.height)
    }

    private func storeFrame(_ b: ComicBalloon, _ frame: CGRect) {
        b.x = Double(frame.minX); b.y = Double(frame.minY)
        b.width = Double(frame.width); b.height = Double(frame.height)
    }

    private func setFrame(_ b: ComicBalloon, _ frame: CGRect) {
        storeFrame(b, CGRect(x: frame.minX, y: frame.minY,
                             width: max(frame.width, 0.05), height: max(frame.height, 0.04)))
    }

    func setBalloonKind(_ b: ComicBalloon, kind: BalloonKind) {
        b.kind = kind
        b.userEdited = true
        noteChanged(b.placement?.page)
        objectWillChange.send()
    }

    /// Adds a user balloon (already `userEdited`) to the placement.
    @discardableResult
    func addBalloon(to placement: ComicPanelPlacement, kind: BalloonKind = .speech) -> ComicBalloon {
        let order = max(1000, (placement.balloons.map(\.sortOrder).max() ?? 0) + 1)
        let b = ComicBalloon(kind: kind, text: kind == .caption ? "Caption" : "…",
                             x: 0.3, y: 0.3, width: 0.4, height: 0.12, tailX: 0.5, tailY: 0.7,
                             userEdited: true, sortOrder: order)
        context.insert(b)
        attach(b, to: placement)
        noteChanged(placement.page)
        selectedBalloon = b
        objectWillChange.send()
        return b
    }

    func deleteBalloon(_ b: ComicBalloon) {
        if selectedBalloon?.id == b.id { selectedBalloon = nil }
        noteChanged(b.placement?.page)
        b.placement?.balloons.removeAll { $0.id == b.id }
        context.delete(b)
        objectWillChange.send()
    }

    /// Called when a scene's dialogue/narration or approval changed. Placed scenes get their
    /// non-user-edited balloons rebuilt. Un-approving (or deleting the approved variant) keeps the
    /// placement, its crop and edited balloons: the panel renders as a grey placeholder until a
    /// variant is approved again. Placements are only removed by the user or when the scene is deleted.
    func sceneDidChange(_ scene: StoryScene) {
        guard let chapter = scene.chapter else { return }
        let placements = chapter.pages.flatMap(\.placements).filter { $0.sceneId == scene.id }
        for p in placements {
            rebuildBalloons(p, scene: scene)
            noteChanged(p.page)
        }
        // Decoded images stay cached (keyed by variant id); only retry variants that failed to load.
        for v in scene.variants {
            missingImages.remove(v.id)
            imageRetryCounts[v.id, default: 0] += 1
        }
        objectWillChange.send()
    }

    /// Called just before a scene is deleted: its placements are removed (the scene leaves the
    /// pages) and those pages' thumbnails are marked stale.
    func sceneWillBeDeleted(_ scene: StoryScene) {
        guard let chapter = scene.chapter ?? chapter else { return }
        for p in chapter.pages.flatMap(\.placements) where p.sceneId == scene.id {
            deletePlacement(p)
        }
        objectWillChange.send()
    }

    /// Called just before a chapter is deleted: if it is the open chapter, it is closed now, so the
    /// editor never shows (or edits) the deleted chapter's pages before the selection catches up.
    func chapterWillBeDeleted(_ deleted: StoryChapter) {
        if chapter?.id == deleted.id { chapter = nil }
    }

    /// Called just before a project is deleted: if it is the open project, it and its chapter are closed.
    func projectWillBeDeleted(_ deleted: StoryProject) {
        guard selectedProject?.id == deleted.id || chapter?.project?.id == deleted.id else { return }
        chapter = nil
        selectedProject = nil
    }

    // MARK: - Rendering

    func renderable(_ page: ComicPage) -> RenderablePage {
        let size = pageSize(for: page)
        let rects = slotRects(for: page)
        let panels: [RenderablePanel] = page.placements
            .sorted { $0.slotIndex < $1.slotIndex }
            .compactMap { p in
                guard p.slotIndex >= 0, p.slotIndex < rects.count,
                      let scene = scene(id: p.sceneId, page: page) else { return nil }
                return RenderablePanel(
                    slot: rects[p.slotIndex],
                    image: image(for: scene),
                    cropZoom: p.cropZoom,
                    cropOffset: CGPoint(x: p.cropOffsetX, y: p.cropOffsetY),
                    balloons: p.balloons.sorted { $0.sortOrder < $1.sortOrder }.map(renderableBalloon))
            }
        return RenderablePage(pageSize: size, panels: panels)
    }

    func renderableBalloon(_ b: ComicBalloon) -> RenderableBalloon {
        RenderableBalloon(kind: b.kind, text: b.text,
                          frame: CGRect(x: b.x, y: b.y, width: b.width, height: b.height),
                          tail: CGPoint(x: b.tailX, y: b.tailY))
    }

    /// Size in points of the slot the placement sits in, or nil if it is not on a valid slot.
    private func panelSize(for placement: ComicPanelPlacement) -> CGSize? {
        guard let page = placement.page else { return nil }
        let rects = slotRects(for: page)
        guard placement.slotIndex >= 0, placement.slotIndex < rects.count else { return nil }
        return rects[placement.slotIndex].size
    }

    /// The placement's balloons' tail tips as the renderer draws them (normalized), keyed by
    /// balloon id; nil for a balloon drawn without a tail. Empty if the placement is not on a slot.
    func drawnTails(for placement: ComicPanelPlacement) -> [UUID: CGPoint?] {
        guard let size = panelSize(for: placement) else { return [:] }
        let balloons = placement.balloons.sorted { $0.sortOrder < $1.sortOrder }
        let tails = ComicPageRenderer.drawnTails(balloons.map(renderableBalloon), panelSize: size)
        return Dictionary(uniqueKeysWithValues: zip(balloons.map(\.id), tails))
    }

    /// Where the editor puts each balloon's tail handle: on the tail as drawn, or at the stored
    /// tail (clamped to the panel) for a balloon drawn without one.
    func tailHandlePositions(for placement: ComicPanelPlacement) -> [UUID: CGPoint] {
        let drawn = drawnTails(for: placement)
        return Dictionary(uniqueKeysWithValues: placement.balloons.map { b in
            (b.id, (drawn[b.id] ?? nil) ?? CGPoint(x: min(max(b.tailX, 0), 1), y: min(max(b.tailY, 0), 1)))
        })
    }

    /// The balloon's tail tip as drawn, or nil if it is drawn without one. The stored tail when the
    /// balloon is not on a laid-out panel.
    func drawnTail(for b: ComicBalloon) -> CGPoint? {
        let stored = CGPoint(x: b.tailX, y: b.tailY)
        guard let placement = b.placement else { return stored }
        switch drawnTails(for: placement)[b.id] {
        case .some(let tail): return tail       // drawn tail, or nil when drawn without one
        case .none: return stored               // not on a laid-out panel
        }
    }

    /// The balloon's frame as drawn (grown for its text), or nil if it is not on a laid-out panel.
    private func drawnFrame(for b: ComicBalloon) -> CGRect? {
        guard let placement = b.placement, let size = panelSize(for: placement) else { return nil }
        return ComicPageRenderer.layoutFrame(renderableBalloon(b), panelSize: size)
    }

    /// Stores the tail where it is drawn (if it is drawn), so a tail the renderer moved off a
    /// grown balloon stays visible when the user's edit changes the stored frame.
    private func keepDrawnTail(_ b: ComicBalloon) {
        guard let drawn = drawnTail(for: b) else { return }
        b.tailX = Double(drawn.x); b.tailY = Double(drawn.y)
    }

    /// Approved variant image (decoded once per variant). nil → renderer draws a placeholder.
    func image(for scene: StoryScene) -> CGImage? {
        guard let variant = scene.approvedVariant else { return nil }
        if let cached = imageCache[variant.id] { return cached }
        if missingImages.contains(variant.id) { return nil }
        guard let image = imageDecoder(variant.imagePath, variant.imageData) else {
            missingImages.insert(variant.id)
            return nil
        }
        imageCache[variant.id] = image
        return image
    }

    /// The one decoding rule for panel images: the file at `path` if given and decodable, else
    /// `data`, so a panel shows the stored copy when the file is missing or unreadable.
    nonisolated static func decodeImage(path: String?, data: Data?) -> CGImage? {
        if let path,
           let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
           let image = CGImageSourceCreateImageAtIndex(source, 0, nil) {
            return image
        }
        guard let data, let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    private func imageAspect(for scene: StoryScene, pageAspect: Double) -> Double {
        if let image = image(for: scene), image.height > 0 {
            return Double(image.width) / Double(image.height)
        }
        return PanelSizing.aspect(forHint: scene.panelSizeHint, pageAspect: pageAspect)
    }

    // MARK: - Export

    /// Export is possible when the scope has at least one page.
    func canExport(scope: ExportScope) -> Bool {
        switch scope {
        case .chapter: return !(chapter?.pages.isEmpty ?? true)
        case .project: return project?.chapters.contains { !$0.pages.isEmpty } ?? false
        }
    }

    /// Panels in the export scope that the renderer will draw as a "Missing image" placeholder:
    /// the same rule as `renderable(_:)` — a placement in a valid slot whose scene exists but has
    /// no loadable approved image (not approved, or the image file/data can't be decoded).
    /// Placements whose scene is gone are skipped by the renderer, so they are not counted.
    /// Images are decoded off the main actor first (see `prefetchImages`), so this doesn't block
    /// the UI, and the export that follows reuses them. The count itself only reads the cache and
    /// never decodes. If the calling task is cancelled, the whole image cache is released (the open
    /// chapter reloads lazily) and the result (0) is meaningless.
    func placeholderPanelCount(scope: ExportScope) async -> Int {
        await prefetchImages(scope: scope)
        if Task.isCancelled {
            clearImageCache()
            return 0
        }
        return exportPlacements(scope: scope).reduce(0) { count, item in
            guard let variant = item.scene.approvedVariant else { return count + 1 }
            return count + (imageCache[variant.id] == nil ? 1 : 0)
        }
    }

    /// Placements the renderer draws for the scope, with their scenes (valid slot, scene exists).
    private func exportPlacements(scope: ExportScope) -> [(page: ComicPage, scene: StoryScene)] {
        let pages: [ComicPage]
        switch scope {
        case .chapter: pages = chapter?.pages ?? []
        case .project: pages = project?.chapters.flatMap(\.pages) ?? []
        }
        return pages.flatMap { page -> [(page: ComicPage, scene: StoryScene)] in
            let slots = slotRects(for: page).count
            return page.placements.compactMap { p in
                guard p.slotIndex >= 0, p.slotIndex < slots,
                      let scene = scene(id: p.sceneId, page: page) else { return nil }
                return (page, scene)
            }
        }
    }

    /// Decodes the scope's not-yet-cached approved images on a background task and stores them in
    /// the image cache (or marks them missing), so rendering the scope afterwards never decodes on
    /// the main actor. State can change while a batch decodes (another variant approved, a chapter
    /// switch, a scene asking to retry a failed image), so it repeats until a pass finds nothing
    /// left to load. A failure that went stale during its decode (a retry was requested meanwhile)
    /// is dropped and loaded again; a successfully decoded image is always kept.
    /// Each pass only loads what is still missing, so it ends as soon as the scope stops changing;
    /// it also stops when the calling task is cancelled.
    func prefetchImages(scope: ExportScope) async {
        while !Task.isCancelled, await prefetchPass(scope: scope) {}
    }

    /// One prefetch pass. Returns false when there was nothing to load.
    private func prefetchPass(scope: ExportScope) async -> Bool {
        var seen = Set<UUID>()
        var jobs: [(id: UUID, retry: Int, path: String?, data: Data?)] = []
        for item in exportPlacements(scope: scope) {
            guard let variant = item.scene.approvedVariant,
                  imageCache[variant.id] == nil, !missingImages.contains(variant.id),
                  seen.insert(variant.id).inserted else { continue }
            jobs.append((variant.id, imageRetryCounts[variant.id, default: 0], variant.imagePath, variant.imageData))
        }
        guard !jobs.isEmpty else { return false }
        let epoch = imageCacheEpoch
        let decode = imageDecoder
        let work = jobs.map { (id: $0.id, path: $0.path, data: $0.data) }
        let images = await Task.detached(priority: .userInitiated) {
            work.map { job in decode(job.path, job.data) }
        }.value
        guard epoch == imageCacheEpoch else { return true }       // cache was cleared meanwhile
        for (job, image) in zip(jobs, images) {
            if let image {
                imageCache[job.id] = image          // a good image is kept even if a retry came in
            } else if imageRetryCounts[job.id, default: 0] == job.retry {
                missingImages.insert(job.id)        // a failure is recorded only if it isn't stale
            }
        }
        return true
    }

    /// Pages for the scope: the current chapter, or every chapter of the project in order.
    func exportPages(scope: ExportScope) -> [RenderablePage] {
        switch scope {
        case .chapter:
            return chapter?.sortedPages.map(renderable) ?? []
        case .project:
            return project?.sortedChapters.flatMap(\.sortedPages).map(renderable) ?? []
        }
    }

    func exportMetadata(scope: ExportScope, pageCount: Int) -> ComicExportMetadata? {
        guard let project else { return nil }
        let isChapter = scope == .chapter && chapter != nil
        return ComicExportMetadata(
            title: isChapter ? (chapter?.title ?? project.name) : project.name,
            series: project.name,
            number: isChapter ? (chapter?.sortOrder).map { $0 + 1 } : nil,
            rtl: project.comicReadingRTL,
            pageCount: pageCount)
    }

    func defaultFileName(format: ExportFormat, scope: ExportScope) -> String {
        let projectName = project?.name ?? "Comic"
        var base = projectName
        if scope == .chapter, let title = chapter?.title { base = "\(projectName) - \(title)" }
        let safe = base.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        return "\(safe).\(format.fileExtension)"
    }

    /// Builds renderable pages here (reads SwiftData) and renders/encodes them off the main actor.
    func makeExportData(format: ExportFormat, scope: ExportScope) async throws -> Data {
        guard let project else { throw ComicLayoutError.noProject }
        await prefetchImages(scope: scope)
        if Task.isCancelled {
            clearImageCache()                       // release the image cache; the open chapter reloads lazily
            throw CancellationError()
        }
        let pages = exportPages(scope: scope)
        // The pages now hold the decoded images they need; drop the cache so a project-wide export
        // does not keep every chapter's images alive (the open chapter reloads lazily).
        clearImageCache()
        guard !pages.isEmpty else { throw ComicLayoutError.nothingToExport }
        guard let metadata = exportMetadata(scope: scope, pageCount: pages.count) else {
            throw ComicLayoutError.noProject
        }
        let dpi = max(72, project.comicDPI)
        let title = project.name
        return try await Task.detached(priority: .userInitiated) {
            switch format {
            case .pdf: return ComicExporter.pdfData(pages: pages, title: title)
            case .cbz: return try ComicExporter.cbzData(pages: pages, metadata: metadata, dpi: dpi)
            }
        }.value
    }

    /// Renders the scope, asks for a destination with NSSavePanel and writes the file.
    /// Cancelling the save panel returns without error.
    func export(format: ExportFormat, scope: ExportScope) async throws {
        guard !isExporting else { return }
        isExporting = true
        defer { isExporting = false }

        let data = try await makeExportData(format: format, scope: scope)

        let panel = NSSavePanel()
        panel.allowedContentTypes = [format == .pdf ? .pdf : (UTType(filenameExtension: "cbz") ?? .zip)]
        panel.nameFieldStringValue = defaultFileName(format: format, scope: scope)
        panel.canCreateDirectories = true
        if let folder = restoreExportFolder() { panel.directoryURL = folder }
        guard panel.runModal() == .OK, let url = panel.url else { return }

        try data.write(to: url, options: .atomic)
        saveExportFolder(url.deletingLastPathComponent())
        logger.info("Exported \(format.rawValue) (\(data.count) bytes)")
    }

    private func saveExportFolder(_ folder: URL) {
        let data = (try? folder.bookmarkData(options: .withSecurityScope,
                                             includingResourceValuesForKeys: nil, relativeTo: nil))
            ?? (try? folder.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil))
        guard let data else { return }
        UserDefaults.standard.set(data, forKey: Self.exportFolderBookmarkKey)
    }

    private func restoreExportFolder() -> URL? {
        guard let data = UserDefaults.standard.data(forKey: Self.exportFolderBookmarkKey) else { return nil }
        var isStale = false
        if let url = try? URL(resolvingBookmarkData: data, options: .withSecurityScope,
                              relativeTo: nil, bookmarkDataIsStale: &isStale) {
            return url
        }
        return try? URL(resolvingBookmarkData: data, options: [], relativeTo: nil, bookmarkDataIsStale: &isStale)
    }

    // MARK: - Internals

    private func scene(id: UUID, page: ComicPage?) -> StoryScene? {
        (page?.chapter ?? chapter)?.scenes.first { $0.id == id }
    }

    private func placement(forScene id: UUID, chapter: StoryChapter?) -> ComicPanelPlacement? {
        chapter?.pages.flatMap(\.placements).first { $0.sceneId == id }
    }

    /// Placements whose scene no longer exists are deleted. Unapproved scenes keep their placement.
    private func removeStalePlacements(on page: ComicPage) {
        for p in page.placements where scene(id: p.sceneId, page: page) == nil {
            deletePlacement(p)
        }
    }

    private func createPlacement(for scene: StoryScene, on page: ComicPage, slot: Int) {
        let placement = ComicPanelPlacement(slotIndex: slot, sceneId: scene.id)
        context.insert(placement)
        attach(placement, to: page)
        rebuildBalloons(placement, scene: scene)
    }

    /// Every placement removal goes through here; the page is captured first so its thumbnail
    /// is invalidated even though the placement is detached and deleted.
    private func deletePlacement(_ p: ComicPanelPlacement) {
        let page = p.page
        if selectedPlacement?.id == p.id { clearPlacementSelection() }
        if let b = selectedBalloon, p.balloons.contains(where: { $0.id == b.id }) { selectedBalloon = nil }
        page?.placements.removeAll { $0.id == p.id }
        context.delete(p)
        noteChanged(page)
    }

    private func move(_ p: ComicPanelPlacement, to page: ComicPage, slot: Int) {
        noteChanged(p.page)
        if let old = p.page, old.id != page.id {
            old.placements.removeAll { $0.id == p.id }
            attach(p, to: page)
        }
        p.slotIndex = slot
        noteChanged(page)
    }

    static let narrationRole = "narration"
    static let dialogueRole = "dialogue"

    /// Replaces non-user-edited balloons with freshly planned ones and matches user-edited balloons
    /// to their source so the source is not planned again.
    ///
    /// Each planned balloon records its source: role ("narration" | "dialogue"), and for dialogue
    /// the line's text, ordinal and the line count. A user-edited balloon claims one planned item:
    /// 1. narration role -> the narration caption, if narration is not blank;
    /// 2. dialogue role -> an unclaimed line with the same text (nearest ordinal wins), so
    ///    inserting/removing lines or adding/clearing narration does not shift the match;
    /// 3. else the line at the same ordinal, only if the line count is unchanged (the scene line's
    ///    text was edited in place);
    /// 4. pre-fix balloons without source info (sortOrder < 1000) -> the flat planned index.
    /// Matched edited balloons take the item's draw order and refresh their source info. Unmatched
    /// ones (source deleted) are kept untouched (user edits are never removed automatically) and
    /// drawn after the planned balloons. User-added balloons (sortOrder >= 1000) never match.
    ///
    /// Ordinals and counts refer to ALL dialogue lines. A blank line (whitespace only) keeps its
    /// slot but gets no new auto balloon. A user-edited balloon whose line is currently blank stays
    /// claimed to that ordinal (count unchanged) and keeps its previous source text, so no duplicate
    /// appears when the user types into the line again.
    private func rebuildBalloons(_ placement: ComicPanelPlacement, scene: StoryScene) {
        noteChanged(placement.page)
        let dialogue = scene.dialogueLines
        let planned = ComicAutoLayout.planBalloonSlots(narration: scene.narratorText, dialogue: dialogue,
                                                       rtl: rtl(placement.page?.chapter ?? chapter))
        // Planned index of dialogue ordinal 0 (same narration rule as planBalloonSlots).
        let offset = ComicAutoLayout.hasNarration(scene.narratorText) ? 1 : 0

        let stale = placement.balloons.filter { !$0.userEdited }
        if let b = selectedBalloon, stale.contains(where: { $0.id == b.id }) { selectedBalloon = nil }
        placement.balloons.removeAll { !$0.userEdited }
        stale.forEach { context.delete($0) }

        let edited = placement.balloons.sorted { $0.sortOrder < $1.sortOrder }
        var claimed: [Int: ComicBalloon] = [:]       // planned index -> edited balloon
        var matched = Set<UUID>()
        func claim(_ index: Int, _ b: ComicBalloon) {
            claimed[index] = b
            matched.insert(b.id)
        }

        for b in edited where b.sourceRole == Self.narrationRole {
            if offset == 1, claimed[0] == nil { claim(0, b) }
        }
        for b in edited where b.sourceRole == Self.dialogueRole {
            guard let source = b.sourceText else { continue }
            let target = b.sourceIndex ?? 0
            let candidate = dialogue.indices
                .filter { dialogue[$0].text == source && claimed[$0 + offset] == nil }
                .min { abs($0 - target) < abs($1 - target) }
            if let k = candidate { claim(k + offset, b) }
        }
        for b in edited where b.sourceRole == Self.dialogueRole && !matched.contains(b.id) {
            guard let k = b.sourceIndex, b.sourceCount == dialogue.count, dialogue.indices.contains(k),
                  claimed[k + offset] == nil else { continue }
            claim(k + offset, b)
        }
        for b in edited where b.sourceRole == nil && b.sortOrder < 1000 && !matched.contains(b.id) {
            if b.sortOrder >= 0, b.sortOrder < planned.count, claimed[b.sortOrder] == nil { claim(b.sortOrder, b) }
        }

        func stampSource(_ b: ComicBalloon, plannedIndex i: Int) {
            if i < offset {
                b.sourceRole = Self.narrationRole
                b.sourceText = nil; b.sourceIndex = nil; b.sourceCount = nil
            } else {
                b.sourceRole = Self.dialogueRole
                let line = dialogue[i - offset]
                // A blank line keeps the balloon's last source text (it is being retyped).
                if !ComicAutoLayout.isBlank(line) || b.sourceText == nil { b.sourceText = line.text }
                b.sourceIndex = i - offset
                b.sourceCount = dialogue.count
            }
        }

        for (i, slot) in planned.enumerated() {
            if let b = claimed[i] {
                b.sortOrder = i
                stampSource(b, plannedIndex: i)
                continue
            }
            guard let pb = slot else { continue }       // blank line: no auto balloon
            let b = ComicBalloon(kind: pb.kind, text: pb.text, speakerName: pb.speakerName,
                                 x: Double(pb.frame.minX), y: Double(pb.frame.minY),
                                 width: Double(pb.frame.width), height: Double(pb.frame.height),
                                 tailX: Double(pb.tail.x), tailY: Double(pb.tail.y),
                                 userEdited: false, sortOrder: i)
            stampSource(b, plannedIndex: i)
            context.insert(b)
            attach(b, to: placement)
        }

        // Orphans: drawn after the planned balloons; ordinal fallback disabled (text match only).
        var next = planned.count
        for b in edited where !matched.contains(b.id) && b.sortOrder < 1000 {
            b.sortOrder = next
            next += 1
            b.sourceIndex = nil
            b.sourceCount = nil
        }
    }

    // MARK: - Caches

    /// Page-list thumbnail for `page` at `width` points (rendered at 2x). Unchanged pages reuse
    /// the cached image; after an edit the stale image is returned until the edits have been quiet
    /// for `thumbnailDebounceNanoseconds`, then stale thumbnails are re-rendered once.
    func thumbnail(for page: ComicPage, width: CGFloat) -> CGImage? {
        let revision = thumbnailRevision(of: page)
        if let t = thumbnails[page.id] {
            if t.width != width { return renderThumbnail(page, width: width, revision: revision) }
            if t.revision == revision { return t.image }
            if thumbnailRefreshTask == nil { scheduleThumbnailRefresh() }
            return t.image
        }
        return renderThumbnail(page, width: width, revision: revision)
    }

    /// Change counter plus the page-level inputs that can change outside this view model.
    private func thumbnailRevision(of page: ComicPage) -> Int {
        var h = Hasher()
        h.combine(pageChangeCounts[page.id, default: 0])
        h.combine(page.templateId)
        let size = pageSize(for: page)
        h.combine(size.width); h.combine(size.height)
        h.combine(rtl(page.chapter ?? chapter))
        return h.finalize()
    }

    private func renderThumbnail(_ page: ComicPage, width: CGFloat, revision: Int) -> CGImage? {
        let size = pageSize(for: page)
        guard let image = ComicPageRenderer.renderImage(renderable(page), scale: width / max(size.width, 1) * 2)
        else { return nil }
        thumbnails[page.id] = Thumbnail(revision: revision, width: width, image: image)
        return image
    }

    /// Marks the page's thumbnail stale and (re)starts the quiet-period timer.
    private func noteChanged(_ page: ComicPage?) {
        guard let page else { return }
        pageChangeCounts[page.id, default: 0] += 1
        scheduleThumbnailRefresh()
    }

    private func scheduleThumbnailRefresh() {
        thumbnailRefreshTask?.cancel()
        let delay = thumbnailDebounceNanoseconds
        thumbnailRefreshTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: delay)
            guard !Task.isCancelled, let self else { return }
            self.thumbnailRefreshTask = nil
            self.refreshStaleThumbnails()
        }
    }

    private func refreshStaleThumbnails() {
        var changed = false
        for page in chapter?.pages ?? [] where !page.isDeleted && page.modelContext != nil {
            guard let t = thumbnails[page.id] else { continue }
            let revision = thumbnailRevision(of: page)
            guard t.revision != revision else { continue }
            if renderThumbnail(page, width: t.width, revision: revision) != nil { changed = true }
        }
        if changed { objectWillChange.send() }
    }

    /// Releases decoded panel images after an export check the user cancelled (a project-wide check
    /// holds every chapter's images; the open chapter reloads lazily).
    func releaseExportImages() {
        clearImageCache()
    }

    private func clearImageCache() {
        imageCache.removeAll()
        missingImages.removeAll()
        imageRetryCounts.removeAll()      // safe: the epoch bump already drops passes in flight
        imageCacheEpoch += 1
    }

    /// Drops decoded images and thumbnails (chapter or project change).
    private func clearCaches() {
        clearImageCache()
        thumbnails.removeAll()
        pageChangeCounts.removeAll()
        thumbnailRefreshTask?.cancel()
        thumbnailRefreshTask = nil
    }

    // Insert-before-relate is done by callers; these keep both sides of the inverse in step.
    private func attach(_ page: ComicPage, to chapter: StoryChapter) {
        page.chapter = chapter
        if !chapter.pages.contains(where: { $0.id == page.id }) { chapter.pages.append(page) }
    }

    private func attach(_ p: ComicPanelPlacement, to page: ComicPage) {
        p.page = page
        if !page.placements.contains(where: { $0.id == p.id }) { page.placements.append(p) }
    }

    private func attach(_ b: ComicBalloon, to placement: ComicPanelPlacement) {
        b.placement = placement
        if !placement.balloons.contains(where: { $0.id == b.id }) { placement.balloons.append(b) }
    }
}
