//
//  ComicLayoutView.swift
//  DrawThingsStudio
//
//  Story Studio "Comic" mode: page thumbnails | page editor (WYSIWYG canvas) | inspector
//  (template, panel crop, balloon, tray, auto-layout, export).
//

import SwiftUI
import SwiftData

struct ComicLayoutView: View {
    @ObservedObject var vm: ComicLayoutViewModel
    @State private var scope: ExportScope = .chapter
    @State private var exportError: String?
    /// Export waiting for confirmation because some panels would export as blank placeholders.
    @State private var pendingExport: (format: ExportFormat, scope: ExportScope, count: Int)?
    /// True while panel images are loaded and checked before an export (runs off the main thread).
    @State private var isPreparingExport = false
    /// The running export check; cancelled when the view goes away so no save panel appears later.
    @State private var exportCheckTask: Task<Void, Never>?

    var body: some View {
        HSplitView {
            ComicPagesColumn(vm: vm)
                .frame(minWidth: 140, idealWidth: 170, maxWidth: 230)

            Group {
                if let page = vm.selectedPage, page.chapter != nil {
                    ComicPageEditorView(vm: vm, page: page)
                } else {
                    emptyEditor
                }
            }
            .frame(minWidth: 360, maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.neuBackground)

            inspectorColumn
                .frame(minWidth: 250, idealWidth: 290, maxWidth: 360)
        }
        .onDisappear {
            exportCheckTask?.cancel()
            exportCheckTask = nil
            isPreparingExport = false
        }
        .focusedSceneObject(vm)
        .onChange(of: vm.exportRequest) { _, format in
            // Comic → Export PDF/CBZ (⌘E / ⇧⌘E), with the scope chosen in the inspector.
            guard let format else { return }
            vm.exportRequest = nil
            guard !vm.isExporting, !isPreparingExport, vm.canExport(scope: scope) else { return }
            runExport(format)
        }
        .alert("Export failed", isPresented: Binding(
            get: { exportError != nil },
            set: { if !$0 { exportError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(exportError ?? "")
        }
        .alert("Some panels have no image", isPresented: Binding(
            get: { pendingExport != nil },
            set: { if !$0 { pendingExport = nil } }
        )) {
            Button("Export Anyway") {
                if let pending = pendingExport { performExport(pending.format, scope: pending.scope) }
                pendingExport = nil
            }
            .accessibilityIdentifier("comic.exportAnyway")
            Button("Cancel", role: .cancel) {
                pendingExport = nil
                vm.releaseExportImages()
            }
        } message: {
            let n = pendingExport?.count ?? 0
            Text("\(n) panel\(n == 1 ? "" : "s") will export as blank placeholders.")
        }
    }

    private var emptyEditor: some View {
        VStack(spacing: 12) {
            Image(systemName: "rectangle.3.group")
                .font(.system(size: 40))
                .foregroundColor(.neuTextSecondary)
            if vm.chapter == nil {
                Text("Select a chapter to lay out its pages")
                    .foregroundColor(.neuTextSecondary)
            } else {
                Text("No page selected")
                    .foregroundColor(.neuTextSecondary)
                Text("Approve panels in Scenes mode, then run Auto-layout.")
                    .font(.caption)
                    .foregroundColor(.neuTextSecondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Inspector

    private var inspectorColumn: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                pageSection
                if let placement = vm.selectedPlacement {
                    Divider()
                    ComicPanelInspector(vm: vm, placement: placement)
                }
                if let balloon = vm.selectedBalloon {
                    Divider()
                    ComicBalloonInspector(vm: vm, balloon: balloon)
                }
                Divider()
                ComicSceneTray(vm: vm)
                Divider()
                exportSection
            }
            .padding(14)
        }
        .neuBackground()
    }

    private var pageSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            NeuSectionHeader("Page", icon: "doc.richtext")

            Picker("Template", selection: Binding(
                get: { vm.selectedPage?.templateId ?? ComicLayoutViewModel.defaultTemplateId },
                set: { id in if let page = vm.selectedPage { vm.setTemplate(id, for: page) } }
            )) {
                ForEach(ComicTemplates.all) { t in
                    Text(t.name).tag(t.id)
                }
            }
            .pickerStyle(.menu)
            .disabled(vm.selectedPage == nil)
            .accessibilityIdentifier("comic.templatePicker")

            HStack(spacing: 8) {
                Button {
                    vm.autoLayoutChapter()
                } label: {
                    Label("Auto-layout chapter", systemImage: "rectangle.3.group")
                }
                .buttonStyle(NeumorphicButtonStyle(isProminent: true))
                .disabled(vm.chapter == nil)
                .help(Shortcut.autoLayout.tooltip("Create pages for approved panels that are not placed yet"))
                .accessibilityIdentifier("comic.autoLayout")

                Button {
                    if let page = vm.selectedPage { vm.relayoutPage(page) }
                } label: {
                    Image(systemName: "text.bubble")
                }
                .buttonStyle(NeumorphicIconButtonStyle())
                .disabled(vm.selectedPage == nil)
                .help("Re-layout this page's balloons (edited balloons are kept)")
                .accessibilityLabel("Re-layout balloons")
                .accessibilityIdentifier("comic.relayoutPage")
            }
        }
    }

    private var exportSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            NeuSectionHeader("Export", icon: "square.and.arrow.up")

            Picker("Scope", selection: $scope) {
                Text("Chapter").tag(ExportScope.chapter)
                Text("Project").tag(ExportScope.project)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .accessibilityIdentifier("comic.exportScope")

            HStack(spacing: 8) {
                Button {
                    runExport(.pdf)
                } label: {
                    Label("Export PDF", systemImage: "doc.richtext")
                }
                .buttonStyle(NeumorphicButtonStyle())
                .disabled(vm.isExporting || isPreparingExport || !vm.canExport(scope: scope))
                .help(Shortcut.exportPDF.tooltip("Export as PDF"))
                .accessibilityIdentifier("comic.exportPDF")

                Button {
                    runExport(.cbz)
                } label: {
                    Label("Export CBZ", systemImage: "books.vertical")
                }
                .buttonStyle(NeumorphicButtonStyle())
                .disabled(vm.isExporting || isPreparingExport || !vm.canExport(scope: scope))
                .help(Shortcut.exportCBZ.tooltip("Export as CBZ comic archive"))
                .accessibilityIdentifier("comic.exportCBZ")
            }

            if vm.isExporting || isPreparingExport {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(vm.isExporting ? "Rendering pages…" : "Checking panels…")
                        .font(.caption)
                        .foregroundColor(.neuTextSecondary)
                }
            }
        }
    }

    /// Asks for confirmation first when panels in the scope would export as "Missing image" placeholders.
    /// The check loads panel images off the main thread; the export then reuses them.
    private func runExport(_ format: ExportFormat) {
        guard !isPreparingExport else { return }
        isPreparingExport = true
        let scope = scope
        exportCheckTask = Task {
            let count = await vm.placeholderPanelCount(scope: scope)
            isPreparingExport = false
            exportCheckTask = nil
            guard !Task.isCancelled else { return }
            if count > 0 {
                pendingExport = (format, scope, count)
            } else {
                performExport(format, scope: scope)
            }
        }
    }

    private func performExport(_ format: ExportFormat, scope: ExportScope) {
        Task {
            do {
                try await vm.export(format: format, scope: scope)
            } catch {
                exportError = error.localizedDescription
            }
        }
    }
}

// MARK: - Pages column

struct ComicPagesColumn: View {
    @ObservedObject var vm: ComicLayoutViewModel
    /// The page list has keyboard focus (↑/↓ move between pages).
    @FocusState private var listFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                NeuSectionHeader("Pages", icon: "doc.on.doc")
                Spacer()
                Button { vm.addPage() } label: { Image(systemName: "plus") }
                    .buttonStyle(NeumorphicIconButtonStyle())
                    .disabled(vm.chapter == nil)
                    .help("Add empty page")
                    .accessibilityLabel("Add empty page")
                    .accessibilityIdentifier("comic.addPage")
            }
            .padding(10)

            Divider()

            ScrollView {
                LazyVStack(spacing: 12) {
                    let pages = vm.chapter?.sortedPages ?? []
                    ForEach(Array(pages.enumerated()), id: \.element.id) { index, page in
                        thumbnail(page, index: index, count: pages.count)
                    }
                }
                .padding(10)
            }
            .focusable()
            .focused($listFocused)
            .onKeyPress(keys: [.upArrow, .downArrow]) { press in
                guard press.modifiers.held.isEmpty else { return .ignored }
                vm.selectAdjacentPage(by: press.key == .upArrow ? -1 : 1)
                return .handled
            }

            if let page = vm.selectedPage {
                Divider()
                HStack(spacing: 6) {
                    Button { vm.movePage(page, by: -1) } label: { Image(systemName: "arrow.up") }
                        .help("Move page earlier")
                        .accessibilityLabel("Move page earlier")
                    Button { vm.movePage(page, by: 1) } label: { Image(systemName: "arrow.down") }
                        .help("Move page later")
                        .accessibilityLabel("Move page later")
                    Spacer()
                    Button { vm.deletePage(page) } label: { Image(systemName: "trash") }
                        .help("Delete page (its panels return to the tray)")
                        .accessibilityLabel("Delete page")
                        .accessibilityIdentifier("comic.deletePage")
                }
                .buttonStyle(NeumorphicIconButtonStyle())
                .padding(8)
            }
        }
        .neuBackground()
    }

    private func thumbnail(_ page: ComicPage, index: Int, count: Int) -> some View {
        let selected = vm.selectedPage?.id == page.id
        let size = vm.pageSize(for: page)
        let width: CGFloat = 110
        let scale = width / max(size.width, 1)
        return VStack(spacing: 4) {
            Group {
                // Cached per page; re-rendered after edits go quiet, not on every body pass.
                if let image = vm.thumbnail(for: page, width: width) {
                    Image(decorative: image, scale: 2)
                        .resizable()
                        .interpolation(.medium)
                } else {
                    Rectangle().fill(Color.white)
                }
            }
            .frame(width: width, height: size.height * scale)
            .overlay(Rectangle().stroke(selected ? Color.neuAccent : Color.black.opacity(0.2),
                                        lineWidth: selected ? 3 : 1))
            Text("Page \(index + 1)")
                .font(.caption2)
                .foregroundColor(selected ? .neuAccent : .neuTextSecondary)
        }
        .contentShape(Rectangle())
        .onTapGesture { vm.selectedPage = page; vm.selectPlacement(nil); listFocused = true }
        .contextMenu {
            Button("Move Earlier") { vm.movePage(page, by: -1) }.disabled(index == 0)
            Button("Move Later") { vm.movePage(page, by: 1) }.disabled(index == count - 1)
            Button("Re-layout Balloons") { vm.relayoutPage(page) }
            Divider()
            Button("Delete Page", role: .destructive) { vm.deletePage(page) }
        }
        .accessibilityIdentifier("comic.page_\(index + 1)")
    }
}
