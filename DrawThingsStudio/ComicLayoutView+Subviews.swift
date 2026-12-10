//
//  ComicLayoutView+Subviews.swift
//  DrawThingsStudio
//
//  Comic mode subviews: the WYSIWYG page editor (Canvas drawn by ComicPageRenderer plus hit
//  targets for slots and balloons), the panel/balloon inspectors and the scene tray.
//

import AppKit
import SwiftUI

// MARK: - Canvas drawing

enum ComicCanvasDrawing {
    /// Draws `page` into a SwiftUI Canvas context at `scale` view points per page point, using the
    /// same renderer as export.
    static func draw(_ page: RenderablePage, in context: GraphicsContext, scale: CGFloat) {
        var ctx = context
        ctx.scaleBy(x: scale, y: scale)
        ctx.withCGContext { cg in
            // Canvas CG contexts are y-down; the renderer expects CG's y-up page space and flips itself.
            cg.translateBy(x: 0, y: page.pageSize.height)
            cg.scaleBy(x: 1, y: -1)
            ComicPageRenderer.draw(page, in: cg)
        }
    }
}

private extension CGRect {
    func scaled(_ s: CGFloat) -> CGRect {
        CGRect(x: minX * s, y: minY * s, width: width * s, height: height * s)
    }

    /// `normalized` (0…1 within self) → absolute rect.
    func denormalize(_ n: CGRect) -> CGRect {
        CGRect(x: minX + n.minX * width, y: minY + n.minY * height,
               width: n.width * width, height: n.height * height)
    }
}

/// Scroll-wheel zoom for the hovered panel (an NSEvent monitor, since SwiftUI has no scroll-wheel
/// gesture on macOS 14). Held in @State so it survives view updates.
@MainActor
final class ComicScrollZoomMonitor {
    /// Id (not the model) of the hovered placement, so a deleted placement is never written to;
    /// the handler resolves it to a live placement or declines the event.
    var hoveredId: UUID?
    private var monitor: Any?

    /// `handler` returns true when it consumed the scroll.
    func start(_ handler: @escaping (UUID, CGFloat) -> Bool) {
        stop()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self, let id = self.hoveredId else { return event }
            let dy = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.scrollingDeltaY * 8
            guard dy != 0 else { return event }
            if handler(id, dy) { return nil }
            self.hoveredId = nil
            return event
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        hoveredId = nil
    }
}

// MARK: - Page editor

/// The start state of an editor drag, tied to the drag it came from by its owner (the balloon or
/// placement dragged) and the drag's start location, measured in the page's coordinate space so it
/// stays the same while the dragged balloon or handle moves. SwiftUI doesn't call `onEnded` when a
/// gesture is cancelled (the view is rebuilt, the page changes, the window loses focus); the
/// editor clears starts then through `@GestureState` flags, and a start left over anyway is
/// recognised here and replaced instead of reused.
nonisolated struct ComicDragStart<Value> {
    /// Names this drag (e.g. to the view model's balloon gesture).
    let id = UUID()
    let owner: UUID
    let location: CGPoint
    let value: Value

    /// `current` if it belongs to this drag, else a new start holding `start()` (`isNew` true).
    static func resolve(_ current: ComicDragStart?, owner: UUID, location: CGPoint,
                        start: () -> Value) -> (drag: ComicDragStart, isNew: Bool) {
        if let current, current.owner == owner, current.location == location { return (current, false) }
        return (ComicDragStart(owner: owner, location: location, value: start()), true)
    }
}

struct ComicPageEditorView: View {
    @ObservedObject var vm: ComicLayoutViewModel
    let page: ComicPage

    @State private var editingBalloon: ComicBalloon?
    @State private var editText = ""
    @State private var moveStart: ComicDragStart<CGRect>?
    @State private var resizeStart: ComicDragStart<CGRect>?
    @State private var tailStart: ComicDragStart<CGPoint>?
    @State private var panStart: ComicDragStart<CGPoint>?
    @State private var zoomStart: ComicDragStart<Double>?
    // True while each drag runs; SwiftUI resets them when a drag ends or is cancelled.
    @GestureState private var moveActive = false
    @GestureState private var resizeActive = false
    @GestureState private var tailActive = false
    @GestureState private var panActive = false
    @GestureState private var zoomActive = false

    /// Balloon drags are measured here: the page doesn't move while a balloon or handle does.
    private static let pageSpace = "comicPage"
    @State private var dropTargetSlot: Int?
    @State private var scrollZoom = ComicScrollZoomMonitor()
    /// The page has keyboard focus: Tab cycles panels and balloons, arrows nudge (⇧ for 10 pt),
    /// Return edits a balloon's text, Esc deselects, ⌫ deletes a balloon, B adds one.
    @FocusState private var isFocused: Bool

    var body: some View {
        GeometryReader { geo in
            let pageSize = vm.pageSize(for: page)
            let s = max(0.05, min((geo.size.width - 40) / max(pageSize.width, 1),
                                  (geo.size.height - 40) / max(pageSize.height, 1)))
            let renderable = vm.renderable(page)
            let slots = vm.slotRects(for: page)
            let placements = page.placements
                .filter { $0.slotIndex >= 0 && $0.slotIndex < slots.count && vm.scene(id: $0.sceneId) != nil }
                .sorted { $0.slotIndex < $1.slotIndex }

            ZStack(alignment: .topLeading) {
                Canvas { context, _ in
                    ComicCanvasDrawing.draw(renderable, in: context, scale: s)
                }
                .frame(width: pageSize.width * s, height: pageSize.height * s)

                ForEach(Array(slots.enumerated()), id: \.offset) { index, rect in
                    slotOverlay(index: index, rect: rect, scale: s)
                }
                ForEach(placements) { placement in
                    let slot = slots[placement.slotIndex]
                    // Worked out once per panel: each tail depends on every balloon's text layout.
                    let tails = vm.tailHandlePositions(for: placement)
                    ForEach(placement.balloons.sorted { $0.sortOrder < $1.sortOrder }) { balloon in
                        balloonOverlay(balloon, placement: placement, slot: slot, scale: s,
                                       tail: tails[balloon.id] ?? .zero)
                    }
                    moveGrip(placement, slot: slot, scale: s)
                }
            }
            .frame(width: pageSize.width * s, height: pageSize.height * s)
            .simultaneousGesture(TapGesture().onEnded { isFocused = true })
            .coordinateSpace(.named(Self.pageSpace))
            .clipped()
            .shadow(color: .black.opacity(0.25), radius: 6, y: 2)
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .onAppear {
            scrollZoom.start { [vm] id, dy in
                guard let placement = vm.livePlacement(id: id) else { return false }
                vm.updateCrop(placement, zoom: placement.cropZoom * (1 + Double(dy) * 0.01))
                return true
            }
        }
        .onDisappear { scrollZoom.stop() }
        .onChange(of: moveActive) { _, active in if !active { vm.endBalloonGesture(moveStart?.id); moveStart = nil } }
        .onChange(of: resizeActive) { _, active in if !active { vm.endBalloonGesture(resizeStart?.id); resizeStart = nil } }
        .onChange(of: tailActive) { _, active in if !active { vm.endBalloonGesture(tailStart?.id); tailStart = nil } }
        .onChange(of: panActive) { _, active in if !active { panStart = nil } }
        .onChange(of: zoomActive) { _, active in if !active { zoomStart = nil } }
        .sheet(item: $editingBalloon) { balloon in
            balloonTextSheet(balloon)
        }
        .focusable()
        .focused($isFocused)
        .onKeyPress(phases: [.down, .repeat]) { press in handleKey(press) }
        .accessibilityIdentifier("comic.pageEditor")
    }

    // MARK: Keyboard

    private func handleKey(_ press: KeyPress) -> KeyPress.Result {
        // ⌘ and ⌥ combinations belong to the menus.
        guard press.modifiers.isDisjoint(with: [.command, .option, .control]) else { return .ignored }
        let step: CGFloat = press.modifiers.contains(.shift) ? 10 : 1
        switch press.key {
        case .tab:
            return vm.selectNextElement(forward: !press.modifiers.contains(.shift)) ? .handled : .ignored
        case KeyEquivalent("\u{19}"):  // ⇧Tab arrives as back-tab
            return vm.selectNextElement(forward: false) ? .handled : .ignored
        case .leftArrow: return vm.nudgeSelection(by: CGSize(width: -step, height: 0)) ? .handled : .ignored
        case .rightArrow: return vm.nudgeSelection(by: CGSize(width: step, height: 0)) ? .handled : .ignored
        case .upArrow: return vm.nudgeSelection(by: CGSize(width: 0, height: -step)) ? .handled : .ignored
        case .downArrow: return vm.nudgeSelection(by: CGSize(width: 0, height: step)) ? .handled : .ignored
        case .escape: return vm.deselectElement() ? .handled : .ignored
        case .delete, .deleteForward: return vm.deleteSelectedBalloon() ? .handled : .ignored
        case .return:
            guard let b = vm.selectedBalloon, let placement = b.placement else { return .ignored }
            beginEditing(b, placement: placement)
            return .handled
        default:
            guard press.characters.lowercased() == "b", press.phase == .down else { return .ignored }
            return vm.addBalloonToSelectedPanel() != nil ? .handled : .ignored
        }
    }

    // MARK: Slots

    private func slotOverlay(index: Int, rect: CGRect, scale s: CGFloat) -> some View {
        let placement = page.placements.first { $0.slotIndex == index && vm.scene(id: $0.sceneId) != nil }
        let selected = placement != nil && vm.selectedPlacement?.id == placement?.id
        let r = rect.scaled(s)
        return ZStack {
            Rectangle().fill(Color.white.opacity(0.001))
            if placement == nil {
                Rectangle()
                    .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
                    .foregroundColor(.neuTextSecondary)
                Text("Drop a panel here")
                    .font(.caption2)
                    .foregroundColor(.neuTextSecondary)
            }
            if dropTargetSlot == index {
                Rectangle().fill(Color.neuAccent.opacity(0.2))
            }
            if selected {
                Rectangle().strokeBorder(Color.neuAccent, lineWidth: 2)
            }
        }
        .frame(width: r.width, height: r.height)
        .contentShape(Rectangle())
        .onTapGesture {
            vm.selectPlacement(placement)
            vm.selectedBalloon = nil
        }
        .gesture(
            DragGesture(minimumDistance: 3, coordinateSpace: .named(Self.pageSpace))
                .updating($panActive) { _, active, _ in active = true }
                .onChanged { value in
                    guard let placement else { return }
                    let (pan, isNew) = ComicDragStart.resolve(panStart, owner: placement.id,
                                                              location: value.startLocation) {
                        CGPoint(x: placement.cropOffsetX, y: placement.cropOffsetY)
                    }
                    if isNew { panStart = pan; vm.selectPlacement(placement) }
                    let delta = CGSize(width: value.translation.width / s, height: value.translation.height / s)
                    vm.updateCrop(placement, offset: vm.pannedOffset(placement, from: pan.value,
                                                                     delta: delta, slot: rect))
                }
                .onEnded { _ in panStart = nil }
        )
        .simultaneousGesture(
            MagnifyGesture()
                .updating($zoomActive) { _, active, _ in active = true }
                .onChanged { value in
                    guard let placement else { return }
                    let (zoom, isNew) = ComicDragStart.resolve(zoomStart, owner: placement.id,
                                                               location: value.startLocation) { placement.cropZoom }
                    if isNew { zoomStart = zoom }
                    vm.updateCrop(placement, zoom: zoom.value * value.magnification)
                }
                .onEnded { _ in zoomStart = nil }
        )
        .onContinuousHover { phase in
            switch phase {
            case .active: scrollZoom.hoveredId = placement?.id
            case .ended: if scrollZoom.hoveredId == placement?.id { scrollZoom.hoveredId = nil }
            }
        }
        .dropDestination(for: String.self) { items, _ in
            guard let first = items.first, let id = UUID(uuidString: first) else { return false }
            vm.place(sceneId: id, on: page, slot: index)
            return true
        } isTargeted: { targeted in
            if targeted { dropTargetSlot = index } else if dropTargetSlot == index { dropTargetSlot = nil }
        }
        .offset(x: r.minX, y: r.minY)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(placement.map { AccessibilityText.comicPanelLabel(
            slot: index, title: vm.scene(id: $0.sceneId)?.title ?? "") } ?? "Empty slot \(index + 1)")
        .accessibilityHint(placement == nil ? "Drag a panel from the tray here" : "")
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction {
            vm.selectPlacement(placement)
            vm.selectedBalloon = nil
        }
        .accessibilityAction(named: "Add Balloon") {
            if let placement { vm.addBalloon(to: placement) }
        }
        .accessibilityAction(named: "Zoom In") { if let placement { vm.updateCrop(placement, zoom: placement.cropZoom * 1.1) } }
        .accessibilityAction(named: "Zoom Out") { if let placement { vm.updateCrop(placement, zoom: placement.cropZoom / 1.1) } }
        .accessibilityIdentifier("comic.slot_\(index)")
    }

    /// Drag handle to move a panel to another slot (the slot body itself pans the crop).
    private func moveGrip(_ placement: ComicPanelPlacement, slot: CGRect, scale s: CGFloat) -> some View {
        let r = slot.scaled(s)
        let title = vm.scene(id: placement.sceneId)?.title ?? "Panel"
        return Image(systemName: "arrow.up.and.down.and.arrow.left.and.right")
            .font(.system(size: 10, weight: .semibold))
            .foregroundColor(.white)
            .frame(width: 20, height: 20)
            .background(RoundedRectangle(cornerRadius: 5).fill(Color.black.opacity(0.55)))
            .contentShape(Rectangle())
            .draggable(placement.sceneId.uuidString) {
                Label(title, systemImage: "photo").padding(6)
            }
            .help("Drag onto another slot to move or swap this panel")
            .offset(x: r.maxX - 24, y: r.minY + 4)
            .accessibilityHidden(true)  // dragging only; the panel element itself is labelled
    }

    // MARK: Balloons

    private func balloonOverlay(_ b: ComicBalloon, placement: ComicPanelPlacement,
                                slot: CGRect, scale s: CGFloat, tail: CGPoint) -> some View {
        // Same layout math as the renderer, so hit targets match what is drawn. `tail` is the
        // handle position from tailHandlePositions (the tail as drawn, else the stored tail).
        let n = ComicPageRenderer.layoutFrame(vm.renderableBalloon(b), panelSize: slot.size)
        let f = slot.denormalize(n).scaled(s)
        let selected = vm.selectedBalloon?.id == b.id
        let tailPoint = CGPoint(x: (slot.minX + tail.x * slot.width) * s, y: (slot.minY + tail.y * slot.height) * s)

        return ZStack(alignment: .topLeading) {
            Rectangle()
                .fill(Color.white.opacity(0.001))
                .overlay(
                    Rectangle().strokeBorder(selected ? Color.neuAccent : Color.clear,
                                             style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                )
                .frame(width: f.width, height: f.height)
                .contentShape(Rectangle())
                .onTapGesture(count: 2) { beginEditing(b, placement: placement) }
                .onTapGesture { select(b, placement: placement) }
                .gesture(
                    DragGesture(minimumDistance: 2, coordinateSpace: .named(Self.pageSpace))
                        .updating($moveActive) { _, active, _ in active = true }
                        .onChanged { value in
                            let (drag, isNew) = ComicDragStart.resolve(moveStart, owner: b.id,
                                                                       location: value.startLocation) { n }
                            if isNew { moveStart = drag; select(b, placement: placement); vm.beginBalloonGesture(b, token: drag.id) }
                            let start = drag.value
                            let dx = value.translation.width / (slot.width * s)
                            let dy = value.translation.height / (slot.height * s)
                            let frame = CGRect(x: min(max(start.minX + dx, 0), 1 - start.width),
                                               y: min(max(start.minY + dy, 0), 1 - start.height),
                                               width: start.width, height: start.height)
                            vm.updateBalloon(b, frame: frame, tail: nil, text: nil)
                        }
                        .onEnded { _ in vm.endBalloonGesture(moveStart?.id); moveStart = nil }
                )
                .offset(x: f.minX, y: f.minY)
                .help("Drag to move, double-click to edit text")
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(AccessibilityText.balloonLabel(kind: b.kind, speaker: b.speakerName, text: b.text))
                .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
                .accessibilityAction { select(b, placement: placement) }
                .accessibilityAction(named: "Edit Text") { beginEditing(b, placement: placement) }
                .accessibilityAction(named: "Delete") { vm.deleteBalloon(b) }

            if selected {
                // Resize handle (bottom-right corner).
                handle(square: true)
                    .gesture(
                        DragGesture(minimumDistance: 1, coordinateSpace: .named(Self.pageSpace))
                            .updating($resizeActive) { _, active, _ in active = true }
                            .onChanged { value in
                                let (drag, isNew) = ComicDragStart.resolve(resizeStart, owner: b.id,
                                                                           location: value.startLocation) { n }
                                if isNew { resizeStart = drag; vm.beginBalloonGesture(b, token: drag.id) }
                                let start = drag.value
                                let w = start.width + value.translation.width / (slot.width * s)
                                let h = start.height + value.translation.height / (slot.height * s)
                                let frame = CGRect(x: start.minX, y: start.minY,
                                                   width: min(max(w, 0.08), 1 - start.minX),
                                                   height: min(max(h, 0.05), 1 - start.minY))
                                vm.updateBalloon(b, frame: frame, tail: nil, text: nil)
                            }
                            .onEnded { _ in vm.endBalloonGesture(resizeStart?.id); resizeStart = nil }
                    )
                    .offset(x: f.maxX - 6, y: f.maxY - 6)
                    .help("Drag to resize")
                    .accessibilityHidden(true)

                if b.kind != .caption {
                    handle(square: false)
                        .gesture(
                            DragGesture(minimumDistance: 1, coordinateSpace: .named(Self.pageSpace))
                                .updating($tailActive) { _, active, _ in active = true }
                                .onChanged { value in
                                    let (drag, isNew) = ComicDragStart.resolve(tailStart, owner: b.id,
                                                                               location: value.startLocation) { tail }
                                    if isNew { tailStart = drag; vm.beginBalloonGesture(b, token: drag.id) }
                                    let start = drag.value
                                    // Kept inside the panel as the renderer keeps tips, so the tail stays drawn.
                                    let p = vm.clampedTail(b, CGPoint(
                                        x: start.x + value.translation.width / (slot.width * s),
                                        y: start.y + value.translation.height / (slot.height * s)))
                                    vm.updateBalloon(b, frame: nil, tail: p, text: nil)
                                }
                                .onEnded { _ in vm.endBalloonGesture(tailStart?.id); tailStart = nil }
                        )
                        .offset(x: tailPoint.x - 6, y: tailPoint.y - 6)
                        .help("Drag to move the tail")
                        .accessibilityHidden(true)
                }
            }
        }
    }

    private func handle(square: Bool) -> some View {
        Group {
            if square {
                Rectangle().fill(Color.neuAccent)
            } else {
                Circle().fill(Color.orange)
            }
        }
        .frame(width: 12, height: 12)
        .overlay(Group {
            if square { Rectangle().stroke(Color.white, lineWidth: 1.5) } else { Circle().stroke(Color.white, lineWidth: 1.5) }
        })
        .contentShape(Rectangle())
    }

    private func select(_ b: ComicBalloon, placement: ComicPanelPlacement) {
        vm.selectPlacement(placement)
        vm.selectedBalloon = b
    }

    private func beginEditing(_ b: ComicBalloon, placement: ComicPanelPlacement) {
        select(b, placement: placement)
        editText = b.text
        editingBalloon = b
    }

    private func balloonTextSheet(_ b: ComicBalloon) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Edit Balloon Text")
                .font(.headline)
            TextField("Balloon text", text: $editText, axis: .vertical)
                .lineLimit(3...8)
                .textFieldStyle(.roundedBorder)
                .frame(width: 320)
                .accessibilityIdentifier("comic.balloonTextField")
            Text("Edits this balloon only, not the scene's dialogue.")
                .font(.caption)
                .foregroundColor(.neuTextSecondary)
            HStack {
                Spacer()
                Button("Cancel") { editingBalloon = nil }
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(NeumorphicButtonStyle())
                Button("Done") {
                    vm.updateBalloon(b, frame: nil, tail: nil, text: editText)
                    editingBalloon = nil
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(NeumorphicButtonStyle(isProminent: true))
            }
        }
        .padding(20)
    }
}

// MARK: - Inspectors

struct ComicPanelInspector: View {
    @ObservedObject var vm: ComicLayoutViewModel
    let placement: ComicPanelPlacement

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            NeuSectionHeader("Panel", icon: "photo")
            Text(vm.scene(id: placement.sceneId)?.title ?? "Missing scene")
                .font(.subheadline)
                .lineLimit(1)

            HStack {
                Image(systemName: "minus.magnifyingglass").foregroundColor(.neuTextSecondary)
                Slider(value: Binding(get: { placement.cropZoom },
                                      set: { vm.updateCrop(placement, zoom: $0) }),
                       in: 1...4)
                    .accessibilityIdentifier("comic.cropZoom")
                Image(systemName: "plus.magnifyingglass").foregroundColor(.neuTextSecondary)
            }
            Text("Drag the panel to pan; pinch or scroll to zoom.")
                .font(.caption)
                .foregroundColor(.neuTextSecondary)

            HStack(spacing: 8) {
                Button("Reset Crop") { vm.updateCrop(placement, zoom: 1, offset: .zero) }
                    .buttonStyle(NeumorphicPlainButtonStyle())
                Menu("Add Balloon") {
                    ForEach(BalloonKind.allCases, id: \.self) { kind in
                        Button(kind.displayName) { vm.addBalloon(to: placement, kind: kind) }
                    }
                }
                .fixedSize()
                .accessibilityIdentifier("comic.addBalloon")
            }

            Button(role: .destructive) {
                vm.removePlacement(placement)
            } label: {
                Label("Remove from Page", systemImage: "tray.and.arrow.down")
            }
            .buttonStyle(NeumorphicPlainButtonStyle())
            .help("Return this panel to the tray")
        }
    }
}

struct ComicBalloonInspector: View {
    @ObservedObject var vm: ComicLayoutViewModel
    let balloon: ComicBalloon

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            NeuSectionHeader("Balloon", icon: "bubble.left")

            Picker("Kind", selection: Binding(get: { balloon.kind },
                                              set: { vm.setBalloonKind(balloon, kind: $0) })) {
                ForEach(BalloonKind.allCases, id: \.self) { kind in
                    Text(kind.displayName).tag(kind)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .accessibilityIdentifier("comic.balloonKind")

            TextField("Text", text: Binding(get: { balloon.text },
                                            set: { vm.updateBalloon(balloon, frame: nil, tail: nil, text: $0) }),
                      axis: .vertical)
                .lineLimit(2...6)
                .textFieldStyle(.roundedBorder)
                .accessibilityIdentifier("comic.balloonText")

            if let speaker = balloon.speakerName, !speaker.isEmpty {
                Text("Speaker: \(speaker)")
                    .font(.caption)
                    .foregroundColor(.neuTextSecondary)
            }
            if balloon.userEdited {
                Label("Edited — kept on re-layout", systemImage: "lock")
                    .font(.caption)
                    .foregroundColor(.neuTextSecondary)
            }

            Button(role: .destructive) {
                vm.deleteBalloon(balloon)
            } label: {
                Label("Delete Balloon", systemImage: "trash")
            }
            .buttonStyle(NeumorphicPlainButtonStyle())
        }
    }
}

extension BalloonKind {
    var displayName: String {
        switch self {
        case .speech: return "Speech"
        case .thought: return "Thought"
        case .shout: return "Shout"
        case .caption: return "Caption"
        }
    }
}

// MARK: - Tray

struct ComicSceneTray: View {
    @ObservedObject var vm: ComicLayoutViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            NeuSectionHeader("Unplaced Panels", icon: "tray")

            let unplaced = vm.unplacedApprovedScenes
            if unplaced.isEmpty {
                Text("All approved panels are placed.")
                    .font(.caption)
                    .foregroundColor(.neuTextSecondary)
            }
            ForEach(unplaced) { scene in
                HStack(spacing: 8) {
                    thumbnail(scene)
                    Text(scene.title)
                        .font(.caption)
                        .lineLimit(2)
                    Spacer()
                    Button("Place") { placeInFirstEmptySlot(scene) }
                        .buttonStyle(NeumorphicPlainButtonStyle())
                        .font(.caption)
                        .disabled(firstEmptySlot() == nil)
                        .help("Place into the first empty slot of the selected page")
                }
                .padding(4)
                .contentShape(Rectangle())
                .draggable(scene.id.uuidString) {
                    Label(scene.title, systemImage: "photo").padding(6)
                }
                .accessibilityIdentifier("comic.tray_\(scene.title)")
            }

            let pending = vm.unapprovedScenes
            if !pending.isEmpty {
                Text("Not yet approved")
                    .font(.caption)
                    .fontWeight(.medium)
                    .foregroundColor(.neuTextSecondary)
                    .padding(.top, 4)
                ForEach(pending) { scene in
                    Label(scene.title, systemImage: "circle.dashed")
                        .font(.caption)
                        .foregroundColor(.neuTextSecondary)
                        .lineLimit(1)
                }
            }
        }
    }

    @ViewBuilder
    private func thumbnail(_ scene: StoryScene) -> some View {
        if let image = vm.image(for: scene) {
            Image(decorative: image, scale: 1)
                .resizable()
                .aspectRatio(contentMode: .fill)
                .frame(width: 36, height: 36)
                .clipShape(RoundedRectangle(cornerRadius: 6))
        } else {
            RoundedRectangle(cornerRadius: 6)
                .fill(Color.neuSurface)
                .frame(width: 36, height: 36)
                .overlay(Image(systemName: "photo").font(.caption).foregroundColor(.neuTextSecondary))
        }
    }

    private func firstEmptySlot() -> Int? {
        guard let page = vm.selectedPage else { return nil }
        let count = ComicTemplates.template(id: page.templateId).slots.count
        let used = Set(page.placements.filter { vm.scene(id: $0.sceneId) != nil }.map(\.slotIndex))
        return (0..<count).first { !used.contains($0) }
    }

    private func placeInFirstEmptySlot(_ scene: StoryScene) {
        guard let page = vm.selectedPage, let slot = firstEmptySlot() else { return }
        vm.place(sceneId: scene.id, on: page, slot: slot)
    }
}
