import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @ObservedObject var state: AppState
    @State private var isDropTargeted = false

    private var navigationTitleText: String {
        if state.samples.isEmpty { return "OpenBLT2" }
        return state.viewMode == .grid
            ? L10n.tr("拼图")
            : (state.activeSample?.displayName ?? "OpenBLT2")
    }

    private var navigationSubtitleText: String {
        state.samples.isEmpty
            ? ""
            : L10n.fmt("已选 %lld / %lld", state.selectedSamples.count, state.samples.count)
    }

    var body: some View {
        workspaceContent
            .navigationTitle(navigationTitleText)
            .navigationSubtitle(navigationSubtitleText)
            .toolbar(id: "WorkspaceToolbar") {
                WorkspaceToolbarContent(state: state)
            }
            .disabled(state.isBusy)
            .frame(minWidth: state.minimumWindowWidth, minHeight: 600)
            .background(.background)
            .overlay { dropTargetOverlay }
            .overlay { busyOverlay }
            .dropDestination(for: URL.self) { urls, _ in
                guard state.acceptsFileDrop else { return false }
                let files = urls.filter(\.isFileURL)
                guard !files.isEmpty else { return false }
                state.openURLs(files)
                return true
            } isTargeted: { active in
                isDropTargeted = active && state.acceptsFileDrop
            }
            .modifier(ContentViewObservers(state: state))
    }

    @ViewBuilder
    private var workspaceContent: some View {
        if state.samples.isEmpty {
            EmptyCanvasView(state: state)
        } else {
            HSplitView {
                if state.sidebarVisible {
                    SidebarView(state: state)
                        .frame(minWidth: 224, idealWidth: 240, maxWidth: 320)
                        .disabled(state.isCropping)
                }
                Group {
                    if state.isCropping, let sample = state.activeSample {
                        CropCanvas(state: state, sample: sample)
                    } else {
                        CenterWorkspaceView(state: state)
                    }
                }
                .frame(minWidth: 490, idealWidth: 720)
                .layoutPriority(1)
                if state.inspectorVisible {
                    InspectorView(state: state)
                        .frame(minWidth: 280, idealWidth: 310, maxWidth: 420)
                }
            }
        }
    }

    @ViewBuilder
    private var dropTargetOverlay: some View {
        if isDropTargeted && state.acceptsFileDrop {
            RoundedRectangle(cornerRadius: 12)
                .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 3, dash: [8]))
                .background(Color.accentColor.opacity(0.08))
                .padding(10)
                .allowsHitTesting(false)
        }
    }

    @ViewBuilder
    private var busyOverlay: some View {
        if state.isBusy {
            ZStack {
                Color.black.opacity(0.22)
                HStack(spacing: 12) {
                    if let progress = state.busyProgress {
                        ProgressView(value: progress)
                            .frame(width: 96)
                    } else {
                        ProgressView()
                            .controlSize(.small)
                    }
                    Text(state.busyLabel.isEmpty ? L10n.tr("处理中…") : state.busyLabel)
                        .font(.callout.weight(.medium))
                        .monospacedDigit()
                    if state.canCancelBusy {
                        Button(L10n.tr("取消")) {
                            state.cancelBusyOperation()
                        }
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.capsule)
                        .controlSize(.small)
                    }
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
                .workspaceHUD()
            }
        }
    }
}

private struct WorkspaceToolbarContent: CustomizableToolbarContent {
    @ObservedObject var state: AppState

    var body: some CustomizableToolbarContent {
        viewAndEditItems
        historyAndZoomItems
        exportAndInspectorItems
    }

    @ToolbarContentBuilder
    private var viewAndEditItems: some CustomizableToolbarContent {
        ToolbarItem(id: "viewMode") {
            Picker(L10n.tr("视图"), selection: $state.viewMode) {
                ForEach(WorkspaceViewMode.allCases) { m in Text(m.localizedTitle).tag(m) }
            }
            .pickerStyle(.segmented)
            .disabled(state.samples.isEmpty || state.isCropping)
            .help(L10n.tr("切换单图或拼图视图 (⌘1 / ⌘2)"))
        }
        .defaultCustomization(.hidden)

        ToolbarItem(id: "displayMode") {
            Picker(L10n.tr("显示模式"), selection: $state.displayMode) {
                ForEach(DisplayMode.allCases) { mode in
                    Text(mode.segmentTitle).tag(mode)
                        .disabled(mode.requiresBrightfield && !state.canDisplayBrightfield)
                }
            }
            .pickerStyle(.segmented)
            .disabled(state.samples.isEmpty || state.isCropping)
            .help(L10n.tr("切换显示模式"))
        }
        .defaultCustomization(.hidden)

        ToolbarItem(id: "crop") {
            Button {
                state.beginCrop()
            } label: {
                Label(L10n.tr("调整裁切"), systemImage: "crop")
            }
            .disabled(state.activeSample == nil || state.isCropping)
            .help(L10n.tr("调整裁切 (⇧⌘K)"))
        }
        .defaultCustomization(.hidden)

        ToolbarItem(id: "roi") {
            Button {
                state.openROIMeasurement()
            } label: {
                Label(L10n.tr("ROI 定量"), systemImage: "scope")
            }
            .disabled(state.activeSample == nil || state.isCropping)
            .help(L10n.tr("打开 ROI 定量测量面板 (⇧⌘R)"))
        }
        .defaultCustomization(.hidden)
    }

    @ToolbarContentBuilder
    private var historyAndZoomItems: some CustomizableToolbarContent {
        ToolbarItem(id: "undo") {
            Button {
                state.undo()
            } label: {
                Label(L10n.tr("撤销"), systemImage: "arrow.uturn.backward")
            }
            .disabled(!state.canUndo || state.isCropping)
            .help(L10n.tr("撤销 (⌘Z)"))
        }
        .defaultCustomization(.hidden)

        ToolbarItem(id: "redo") {
            Button {
                state.redo()
            } label: {
                Label(L10n.tr("重做"), systemImage: "arrow.uturn.forward")
            }
            .disabled(!state.canRedo || state.isCropping)
            .help(L10n.tr("重做 (⇧⌘Z)"))
        }
        .defaultCustomization(.hidden)

        ToolbarItem(id: "zoomOut") {
            Button {
                state.zoomOut()
            } label: {
                Label(L10n.tr("缩小"), systemImage: "minus.magnifyingglass")
            }
            .disabled(state.viewMode != .single || state.activeSample == nil || state.isCropping || state.zoomScale <= 0.5)
            .help(L10n.tr("缩小 (⌘-)"))
        }
        .defaultCustomization(.hidden)

        ToolbarItem(id: "zoomReset") {
            Button {
                state.resetZoom()
            } label: {
                Label(L10n.tr("适应窗口"), systemImage: "1.magnifyingglass")
            }
            .disabled(state.viewMode != .single || state.activeSample == nil || state.isCropping)
            .help(L10n.tr("适应窗口 (⌘0)"))
        }
        .defaultCustomization(.hidden)

        ToolbarItem(id: "zoomIn") {
            Button {
                state.zoomIn()
            } label: {
                Label(L10n.tr("放大"), systemImage: "plus.magnifyingglass")
            }
            .disabled(state.viewMode != .single || state.activeSample == nil || state.isCropping || state.zoomScale >= 4)
            .help(L10n.tr("放大 (⌘+)"))
        }
        .defaultCustomization(.hidden)
    }

    @ToolbarContentBuilder
    private var exportAndInspectorItems: some CustomizableToolbarContent {
        ToolbarItem(id: "exportCurrent") {
            let hasBF = state.activeSample?.brightfield != nil
            Button {
                state.exportCompositeWithScale()
            } label: {
                Label(L10n.tr("导出组合图"), systemImage: "photo")
            }
            .disabled(state.activeSample == nil || state.isCropping)
            .help(hasBF ? L10n.tr("导出组合图：明场 + 发光 + 标尺 (⌘E)") : L10n.tr("导出组合图：发光 + 标尺 (⌘E)"))
        }
        .defaultCustomization(.hidden)

        ToolbarItem(id: "exportGrid") {
            Button {
                state.exportFigureGridNow()
            } label: {
                Label(L10n.tr("导出拼图"), systemImage: "square.grid.2x2")
            }
            .disabled(state.selectedSamples.isEmpty || state.isCropping || !state.effectiveUseUnifiedScale ||
                (state.displayMode.requiresBrightfield && !state.selectionHasBrightfield))
            .help(L10n.fmt("导出多样本拼图 (%@)", state.exportImageFormat.rawValue))
        }
        .defaultCustomization(.hidden)

        ToolbarItem(id: "export") {
            Button {
                state.showBatchOptions()
            } label: {
                Label(L10n.tr("批量导出"), systemImage: "square.and.arrow.up")
            }
            .disabled(state.isCropping || state.selectedSamples.isEmpty)
            .help(L10n.tr("批量导出 (⇧⌘E)"))
        }

        ToolbarItem(id: "inspector") {
            Button {
                state.inspectorVisible.toggle()
            } label: {
                Label(L10n.tr("检查器"), systemImage: "sidebar.right")
            }
            .disabled(state.samples.isEmpty || state.isCropping)
            .help(L10n.tr("显示或隐藏检查器 (⌥⌘I)"))
        }
    }
}

private struct ContentViewObservers: ViewModifier {
    @ObservedObject var state: AppState

    func body(content: Content) -> some View {
        content
            // Fine-grained reactive updates: only re-render what actually changed
            .onChange(of: state.previewSettings.pixelKey) { _, _ in
                state.scheduleSingleRender(debounceMs: 12)
            }
            .onChange(of: state.displaySettings.pixelKey) { _, _ in
                state.scheduleGridRender(debounceMs: 45)
            }
            .onChange(of: state.displaySettings.colorbarKey) { _, _ in
                state.scheduleColorbarRender(debounceMs: 12)
            }
            .onChange(of: state.displayMode) { _, _ in state.scheduleColorbarRender(debounceMs: 0) }
            .onChange(of: state.activeSampleID) { _, _ in
                state.scheduleSingleRender(debounceMs: 0)
                state.scheduleColorbarRender(debounceMs: 0)
            }
            .onChange(of: state.viewMode) { _, newMode in
                if newMode == .single {
                    state.scheduleSingleRender(debounceMs: 0)
                }
                state.scheduleColorbarRender(debounceMs: 0)
                state.scheduleGridRender(debounceMs: 0)
            }
            .sheet(isPresented: $state.showBatchExportSheet) {
                BatchExportSheet(state: state)
            }
    }
}

// MARK: - Left Sidebar
struct SidebarView: View {
    @ObservedObject var state: AppState
    @State private var confirmClearAll = false

    private var activeSelection: Binding<UUID?> {
        Binding(
            get: { state.activeSample?.id },
            set: { next in
                // Keep an active sample selected whenever samples exist so render task ID checks stay aligned.
                guard let next else { return }
                state.activeSampleID = next
            }
        )
    }

    var body: some View {
        VStack(spacing: 16) {
            VStack(spacing: 12) {
                HStack {
                    Text(L10n.tr("样本")).font(.headline)
                    Text("\(state.selectedSampleIDs.count)/\(state.samples.count)")
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .accessibilityLabel(L10n.fmt("已选 %lld 个，共 %lld 个", state.selectedSampleIDs.count, state.samples.count))
                    Spacer(minLength: 4)
                    if state.samples.count > 1 {
                        Menu {
                            Button(L10n.tr("按名称排序")) { state.sortSamplesByName() }
                            Button(L10n.tr("按峰值从高到低排序")) { state.sortSamplesByPeak() }
                            Divider()
                            Button(L10n.tr("反转当前顺序")) { state.reverseSamplesOrder() }
                        } label: {
                            Image(systemName: "arrow.up.arrow.down")
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                        .accessibilityLabel(L10n.tr("排序样本"))
                        .help(L10n.tr("排序样本（也可在列表中直接上下拖动调整顺序）"))
                    }
                    Button {
                        state.presentOpenPanel()
                    } label: {
                        Label(L10n.tr("添加样本"), systemImage: "plus")
                            .labelStyle(.iconOnly)
                    }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.circle)
                    .help(L10n.tr("添加 BLT2、16 位原始 TIFF 或实验文件夹 (⌘O)"))
                }
                let selectAllTitle = state.selectedSampleIDs.count == state.samples.count ? L10n.tr("取消全选") : L10n.tr("全选")
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        CapsuleAction(selectAllTitle, preventTruncation: true) {
                            state.toggleSelectAll()
                        }
                        .layoutPriority(1)
                        Button(role: .destructive) {
                            confirmClearAll = true
                        } label: {
                            Text(L10n.tr("清空"))
                                .lineLimit(1)
                                .foregroundStyle((state.isCropping || state.isBusy) ? Color.secondary : Color.red)
                                .padding(.horizontal, 4)
                        }
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.capsule)
                        .fixedSize()
                        .help(L10n.tr("从工作区移除全部样本，保留原文件"))
                    }
                    VStack(spacing: 8) {
                        CapsuleAction(selectAllTitle) {
                            state.toggleSelectAll()
                        }
                        Button(role: .destructive) {
                            confirmClearAll = true
                        } label: {
                            Text(L10n.tr("清空"))
                                .foregroundStyle((state.isCropping || state.isBusy) ? Color.secondary : Color.red)
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.capsule)
                        .help(L10n.tr("从工作区移除全部样本，保留原文件"))
                    }
                }
            }
            .padding(14)
            .workspaceSurface()

            List(selection: activeSelection) {
                ForEach(state.samples) { sample in
                    SampleRow(
                        sample: sample,
                        isActive: state.activeSample?.id == sample.id,
                        isChecked: state.selectedSampleIDs.contains(sample.id),
                        canReorder: state.samples.count > 1,
                        canMoveUp: state.canMoveSample(sample.id, delta: -1),
                        canMoveDown: state.canMoveSample(sample.id, delta: 1),
                        onToggleCheck: {
                            if state.selectedSampleIDs.contains(sample.id) {
                                state.selectedSampleIDs.remove(sample.id)
                            } else {
                                state.selectedSampleIDs.insert(sample.id)
                            }
                            state.scheduleColorbarRender(debounceMs: 0)
                            state.scheduleGridRender(debounceMs: 0)
                        },
                        onMoveUp: { state.moveSample(sample.id, delta: -1) },
                        onMoveDown: { state.moveSample(sample.id, delta: 1) },
                        onMoveTop: { state.moveSampleToEdge(sample.id, top: true) },
                        onMoveBottom: { state.moveSampleToEdge(sample.id, top: false) },
                        onRemove: { state.removeSample(sample.id) }
                    )
                    .tag(sample.id)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 2, leading: 4, bottom: 2, trailing: 4))
                }
                .onMove { indices, newOffset in
                    state.moveSamples(fromOffsets: indices, toOffset: newOffset)
                }
            }
            .listStyle(.inset)
            .scrollContentBackground(.hidden)
            .padding(6)
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .workspaceSurface()
        }
        .padding(12)
        .background(.background)
        .alert(L10n.fmt("从工作区移除全部 %lld 个样本？", state.samples.count), isPresented: $confirmClearAll) {
            Button(L10n.tr("取消"), role: .cancel) {}
            Button(L10n.tr("清空工作区"), role: .destructive) {
                state.clearAllSamples()
            }
        } message: {
            Text(L10n.tr("原文件将保留，当前 ROI 和裁切设置将清除。"))
        }
    }
}

struct SampleRow: View {
    let sample: BLT2Sample
    let isActive: Bool
    let isChecked: Bool
    let canReorder: Bool
    let canMoveUp: Bool
    let canMoveDown: Bool
    let onToggleCheck: () -> Void
    let onMoveUp: () -> Void
    let onMoveDown: () -> Void
    let onMoveTop: () -> Void
    let onMoveBottom: () -> Void
    let onRemove: () -> Void

    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 8) {
            Toggle(L10n.fmt("选择 %@ 用于拼图和导出", sample.displayName), isOn: Binding(
                get: { isChecked },
                set: { if $0 != isChecked { onToggleCheck() } }
            ))
            .toggleStyle(.checkbox)
            .labelsHidden()

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 4) {
                    Text(sample.displayName)
                        .font(.body.weight(isActive ? .semibold : .regular))
                        .foregroundStyle(.primary)
                        .truncationMode(.middle)
                    Spacer(minLength: 0)
                    if canReorder && isHovered {
                        Image(systemName: "line.3.horizontal")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                            .accessibilityHidden(true)
                    }
                    Text(sample.sourceFormat)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        .fixedSize()
                }
                let peak = L10n.fmt("峰值 %@", sample.lumActualMax.formatted())
                let exposure = sample.exposureMs == nil ? "" : " · \(sample.formattedExposure)"
                Text(peak + exposure)
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .help(peak + exposure)
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
            .help(canReorder ? L10n.fmt("%@（可上下拖动调整顺序）", sample.url.lastPathComponent) : sample.url.lastPathComponent)
        }
        .padding(.horizontal, 6)
        .onHover { isHovered = $0 }
        .accessibilityAction(named: L10n.tr("上移一位")) { if canMoveUp { onMoveUp() } }
        .accessibilityAction(named: L10n.tr("下移一位")) { if canMoveDown { onMoveDown() } }
        .contextMenu {
            if canReorder {
                Button(L10n.tr("上移一位"), action: onMoveUp).disabled(!canMoveUp)
                Button(L10n.tr("下移一位"), action: onMoveDown).disabled(!canMoveDown)
                Button(L10n.tr("移到顶部"), action: onMoveTop).disabled(!canMoveUp)
                Button(L10n.tr("移到底部"), action: onMoveBottom).disabled(!canMoveDown)
                Divider()
            }
            Button(L10n.tr("在访达中显示")) { NSWorkspace.shared.activateFileViewerSelecting([sample.url]) }
            Divider()
            Button(L10n.tr("从列表移除"), role: .destructive, action: onRemove)
        }
    }
}

// MARK: - Center Canvas
struct CenterWorkspaceView: View {
    @ObservedObject var state: AppState

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Picker(L10n.tr("视图"), selection: $state.viewMode) {
                    ForEach(WorkspaceViewMode.allCases) { m in Text(m.localizedTitle).tag(m) }
                }
                .frame(maxWidth: 140)
                Spacer(minLength: 8)
                Picker(L10n.tr("显示模式"), selection: $state.displayMode) {
                    ForEach(DisplayMode.allCases) { mode in
                        Text(mode.segmentTitle).tag(mode)
                            .disabled(mode.requiresBrightfield && !state.canDisplayBrightfield)
                    }
                }
                .frame(maxWidth: 360)
                .help(state.canDisplayBrightfield ? L10n.tr("切换显示模式") : L10n.tr("缺少明场时仅可查看发光图或透明层"))
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .controlSize(.regular)
            .frame(minHeight: 50)

            if state.viewMode == .single {
                SingleViewerPane(state: state)
                HStack(spacing: 6) {
                    Button {
                        state.zoomOut()
                    } label: {
                        Image(systemName: "minus.magnifyingglass")
                            .frame(minWidth: 26, minHeight: 26)
                            .contentShape(RoundedRectangle(cornerRadius: 6))
                    }
                    .disabled(state.zoomScale <= 0.5)
                    .accessibilityLabel(L10n.tr("缩小"))
                    .help(L10n.tr("缩小 (⌘-)"))

                    Button("\(state.zoomPercent)%") {
                        state.resetZoom()
                    }
                    .monospacedDigit()
                    .fixedSize()
                    .frame(minWidth: 44, minHeight: 26)
                    .contentShape(RoundedRectangle(cornerRadius: 6))
                    .accessibilityLabel(L10n.fmt("适应窗口，当前 %lld%%", state.zoomPercent))
                    .help(L10n.tr("适应窗口 (⌘0)"))

                    Button {
                        state.zoomIn()
                    } label: {
                        Image(systemName: "plus.magnifyingglass")
                            .frame(minWidth: 26, minHeight: 26)
                            .contentShape(RoundedRectangle(cornerRadius: 6))
                    }
                    .disabled(state.zoomScale >= 4)
                    .accessibilityLabel(L10n.tr("放大"))
                    .help(L10n.tr("放大 (⌘+)"))
                }
                .buttonStyle(.borderless)
                .padding(.horizontal, 10).padding(.vertical, 4)
                .workspaceHUD().padding(.vertical, 10)
            } else {
                GridViewerPane(state: state)
            }
            StatusFooterView(state: state)
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 12)
        .background(.background)
    }
}

struct EmptyCanvasView: View {
    @ObservedObject var state: AppState

    var body: some View {
        VStack(spacing: 24) {
            BrandHeader(subtitle: L10n.tr("查看发光信号与明场叠图，调整色标并测量 ROI。"))
            VStack(spacing: 12) {
                HStack(spacing: 12) {
                    CapsuleAction(L10n.tr("打开文件…"), systemImage: "doc.badge.plus", primary: true) {
                        state.presentOpenPanel()
                    }
                    CapsuleAction(L10n.tr("打开文件夹…"), systemImage: "folder") {
                        state.presentOpenPanel(foldersOnly: true)
                    }
                }
                .controlSize(.large)
                Text(state.statusBanner ?? L10n.tr("也可拖入 BLT2、16 位原始 TIFF 或实验文件夹"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .padding(20)
            .workspaceSurface()
        }
        .frame(maxWidth: 420)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct SingleViewerPane: View {
    @ObservedObject var state: AppState
    @Environment(\.colorScheme) private var scheme
    @State private var roiDragDraft: ROIRegion? = nil
    @State private var draggingExistingROI: ROIRegion? = nil
    @State private var dragStarted = false
    @State private var pinchBaseZoom: CGFloat? = nil

    var body: some View {
        HStack(spacing: 0) {
            GeometryReader { geo in
                ZStack {
                    if state.currentImageSettings.displayMode == .cutout {
                        CheckerboardBackground()
                    } else {
                        Color(white: scheme == .dark ? 0.10 : 0.94)
                    }

                    if let frame = state.activeRenderedFrame, let sample = state.activeSample {
                        let expectedCrop = state.settings.cropPixelRect(width: sample.width, height: sample.height)
                        let frameReady = frame.sampleID == sample.id && frame.cropRect == expectedCrop
                        let cgImg = frame.image
                        let crop = frame.cropRect
                        // Keep the whole image inside the rounded canvas, even at the scroll limits.
                        let inset: CGFloat = 12
                        let viewport = CGSize(
                            width: max(geo.size.width - 2 * inset, 1),
                            height: max(geo.size.height - 2 * inset, 1)
                        )
                        let fitSize = aspectFitSize(
                            imgW: CGFloat(cgImg.width), imgH: CGFloat(cgImg.height), container: viewport
                        )
                        let displaySize = CGSize(
                            width: fitSize.width * state.zoomScale, height: fitSize.height * state.zoomScale)

                        ScrollView([.horizontal, .vertical]) {
                            ZStack {
                                let displayedROI = roiDragDraft ?? state.activeROI
                                let baseImage = Image(decorative: cgImg, scale: 1.0)
                                    .resizable()
                                    .interpolation(.high)
                                    .frame(width: displaySize.width, height: displaySize.height)
                                    .overlay {
                                        if frameReady, let roi = displayedROI {
                                            ROIOverlayShape(
                                                roi: roi,
                                                crop: crop,
                                                containerSize: displaySize
                                            )
                                        }
                                    }
                                    .clipped()
                                    .contentShape(Rectangle())
                                    .onContinuousHover { phase in
                                        guard frameReady else {
                                            state.hover.update(nil)
                                            return
                                        }
                                        switch phase {
                                        case .active(let loc):
                                            let relX = min(
                                                max(Int(floor(loc.x / max(displaySize.width, 1) * Double(crop.w))), 0),
                                                max(crop.w - 1, 0)
                                            )
                                            let relY = min(
                                                max(Int(floor(loc.y / max(displaySize.height, 1) * Double(crop.h))), 0),
                                                max(crop.h - 1, 0)
                                            )
                                            let px = min(sample.width - 1, crop.x0 + relX)
                                            let py = min(sample.height - 1, crop.y0 + relY)
                                            let val = sample.luminescence[py * sample.width + px]
                                            state.hover.update(HoverReadout(x: px, y: py, raw: val))
                                        case .ended:
                                            state.hover.update(nil)
                                        }
                                    }

                                if state.activeTool != .none && frameReady {
                                    baseImage.gesture(
                                        roiGesture(sample: sample, crop: crop, displaySize: displaySize)
                                    )
                                } else {
                                    baseImage
                                }
                            }
                            .frame(minWidth: viewport.width, minHeight: viewport.height)
                        }
                        .padding(inset)
                        .gesture(
                            MagnifyGesture()
                                .onChanged { value in
                                    if pinchBaseZoom == nil { pinchBaseZoom = state.zoomScale }
                                    let base = pinchBaseZoom ?? 1
                                    state.zoomScale = min(max(base * value.magnification, 0.5), 4.0)
                                }
                                .onEnded { _ in
                                    pinchBaseZoom = nil
                                }
                        )
                    } else if state.activeSample != nil {
                        ProgressView()
                            .controlSize(.small)
                    }
                }
                .frame(width: geo.size.width, height: geo.size.height)
            }
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            PreviewScale(state: state)
        }
        .onChange(of: state.activeSampleID) { _, _ in
            roiDragDraft = nil
            draggingExistingROI = nil
            dragStarted = false
        }
        .onChange(of: state.activeTool) { _, _ in
            roiDragDraft = nil
            draggingExistingROI = nil
            dragStarted = false
        }
    }

    private func roiGesture(
        sample: BLT2Sample,
        crop: (x0: Int, y0: Int, w: Int, h: Int),
        displaySize: CGSize
    ) -> some Gesture {
        DragGesture(minimumDistance: 2)
            .onChanged { value in
                if !dragStarted {
                    dragStarted = true
                    if let existing = state.activeROI,
                       pointHitsROI(value.startLocation, roi: existing, crop: crop, containerSize: displaySize) {
                        draggingExistingROI = existing
                    } else {
                        draggingExistingROI = nil
                    }
                }
                if let existing = draggingExistingROI {
                    let dx = Int((value.translation.width * CGFloat(crop.w) / max(displaySize.width, 1)).rounded())
                    let dy = Int((value.translation.height * CGFloat(crop.h) / max(displaySize.height, 1)).rounded())
                    roiDragDraft = AppState.translateROI(
                        existing, dx: dx, dy: dy, width: sample.width, height: sample.height)
                } else {
                    let dist = hypot(value.translation.width, value.translation.height)
                    guard dist >= 4 else { return }
                    let sx = min(max(value.startLocation.x / max(displaySize.width, 1), 0), 1)
                    let sy = min(max(value.startLocation.y / max(displaySize.height, 1), 0), 1)
                    let cx = min(max(value.location.x / max(displaySize.width, 1), 0), 1)
                    let cy = min(max(value.location.y / max(displaySize.height, 1), 0), 1)
                    let rawMinX = Double(crop.x0) + min(sx, cx) * Double(crop.w)
                    let rawMinY = Double(crop.y0) + min(sy, cy) * Double(crop.h)
                    let rawMaxX = Double(crop.x0) + max(sx, cx) * Double(crop.w)
                    let rawMaxY = Double(crop.y0) + max(sy, cy) * Double(crop.h)
                    let minAllowedX = max(0, min(sample.width - 1, crop.x0))
                    let maxAllowedX = max(minAllowedX + 1, min(sample.width, crop.x0 + crop.w))
                    let minAllowedY = max(0, min(sample.height - 1, crop.y0))
                    let maxAllowedY = max(minAllowedY + 1, min(sample.height, crop.y0 + crop.h))
                    let x0 = max(minAllowedX, min(maxAllowedX - 1, Int(rawMinX.rounded())))
                    let y0 = max(minAllowedY, min(maxAllowedY - 1, Int(rawMinY.rounded())))
                    let x1 = max(x0 + 1, min(maxAllowedX, Int(rawMaxX.rounded())))
                    let y1 = max(y0 + 1, min(maxAllowedY, Int(rawMaxY.rounded())))
                    roiDragDraft = ROIRegion(
                        shape: state.activeTool,
                        pixelRect: CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
                    )
                }
            }
            .onEnded { value in
                defer {
                    roiDragDraft = nil
                    draggingExistingROI = nil
                    dragStarted = false
                }
                guard let draft = roiDragDraft else { return }
                if draggingExistingROI != nil {
                    state.setActiveROI(draft)
                } else {
                    let dist = hypot(value.translation.width, value.translation.height)
                    guard dist >= 4,
                          ImageRenderer.computeROIStats(
                              sample: sample, roi: draft, settings: state.currentImageSettings) != nil
                    else { return }
                    state.setActiveROI(draft)
                }
            }
    }

    private func pointHitsROI(
        _ point: CGPoint,
        roi: ROIRegion,
        crop: (x0: Int, y0: Int, w: Int, h: Int),
        containerSize: CGSize
    ) -> Bool {
        let sx = containerSize.width / max(CGFloat(crop.w), 1)
        let sy = containerSize.height / max(CGFloat(crop.h), 1)
        let rect = roi.pixelRect.standardized
        let viewRect = CGRect(
            x: (rect.minX - CGFloat(crop.x0)) * sx,
            y: (rect.minY - CGFloat(crop.y0)) * sy,
            width: rect.width * sx,
            height: rect.height * sy
        )
        guard viewRect.width >= 4, viewRect.height >= 4 else { return false }
        if roi.shape == .ellipse {
            let rx = max(viewRect.width * 0.5, 1)
            let ry = max(viewRect.height * 0.5, 1)
            let dx = (point.x - viewRect.midX) / rx
            let dy = (point.y - viewRect.midY) / ry
            return dx * dx + dy * dy <= 1.0
        }
        return viewRect.contains(point)
    }

    private func aspectFitSize(imgW: CGFloat, imgH: CGFloat, container: CGSize) -> CGSize {
        let scale = min(container.width / max(imgW, 1), container.height / max(imgH, 1))
        return CGSize(width: imgW * scale, height: imgH * scale)
    }
}

struct ROIOverlayShape: View {
    let roi: ROIRegion
    let crop: (x0: Int, y0: Int, w: Int, h: Int)
    let containerSize: CGSize

    var body: some View {
        let sx = containerSize.width / max(CGFloat(crop.w), 1)
        let sy = containerSize.height / max(CGFloat(crop.h), 1)
        let r = CGRect(
            x: (roi.pixelRect.minX - CGFloat(crop.x0)) * sx,
            y: (roi.pixelRect.minY - CGFloat(crop.y0)) * sy,
            width: roi.pixelRect.width * sx,
            height: roi.pixelRect.height * sy
        )
        let shape = roi.shape == .ellipse ? AnyShape(Ellipse()) : AnyShape(Rectangle())
        shape
            .stroke(.black.opacity(0.8), lineWidth: 3)
            .overlay(shape.stroke(.yellow, style: StrokeStyle(lineWidth: 2, dash: [5, 3])))
            .frame(width: max(r.width, 1), height: max(r.height, 1))
            .position(x: r.midX, y: r.midY)
            .allowsHitTesting(false)
    }
}

/// The renderer determines tick colors, independently of the system appearance.
private struct PreviewScale: View {
    @ObservedObject var state: AppState
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if state.settings.showColorbarInPreview, let image = state.colorbarCGImage {
            let theme = state.settings.colorbarTheme
            let black = theme == .black
            let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
            VStack(spacing: 6) {
                if state.viewMode == .grid {
                    Text(L10n.tr("全组统一标尺")).font(.footnote.weight(.semibold))
                        .foregroundStyle(black ? .white : .black)
                        .multilineTextAlignment(.center)
                }
                Image(decorative: image, scale: 1.0)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: 100, maxHeight: .infinity)
            }
            .frame(width: 100)
            .padding(.vertical, 12)
            .background {
                switch theme {
                case .black:
                    shape.fill(Color(white: 0.05))
                case .white:
                    shape.fill(Color.white)
                case .transparent:
                    // Transparent colorbars render black labels; use a dedicated light checkerboard for legibility.
                    CheckerboardBackground(forceLight: true)
                        .clipShape(shape)
                }
            }
            .overlay {
                if theme == .white && scheme == .dark {
                    // Gently soften paper-white preview surface in Dark Mode without altering exported #FFFFFF files.
                    shape.fill(Color.black.opacity(0.08)).allowsHitTesting(false)
                }
            }
            .overlay {
                if theme == .transparent || (theme == .white && scheme == .dark) {
                    shape.strokeBorder(.primary.opacity(0.14), lineWidth: 1).allowsHitTesting(false)
                }
            }
            .padding(.leading, 8)
        }
    }
}

struct GridViewerPane: View {
    @ObservedObject var state: AppState
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let targets = state.selectedSamples
        let displayLabels = ImageRenderer.disambiguatedDisplayLabels(for: targets)
        let cols = Array(
            repeating: GridItem(.flexible(), spacing: 10), count: max(1, min(targets.count, state.settings.gridColumns))
        )

        HStack(spacing: 0) {
            if targets.isEmpty {
                VStack {
                    Text(L10n.tr("请在左侧勾选至少 1 个样本进入拼图视图"))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVGrid(columns: cols, spacing: 12) {
                        ForEach(targets) { sample in
                            GridSampleTile(
                                sample: sample,
                                displayTitle: displayLabels[sample.id] ?? sample.displayName,
                                image: state.gridImages[sample.id],
                                isActive: state.activeSample?.id == sample.id,
                                showTitle: state.settings.showSampleTitleInGrid,
                                isCutout: state.displayMode == .cutout,
                                onSelect: { state.activeSampleID = sample.id },
                                onOpenSingle: {
                                    state.activeSampleID = sample.id
                                    state.viewMode = .single
                                }
                            )
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(12)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(white: scheme == .dark ? 0.10 : 0.94))
                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                PreviewScale(state: state)
            }
        }
    }
}

private struct GridSampleTile: View {
    let sample: BLT2Sample
    let displayTitle: String
    let image: CGImage?
    let isActive: Bool
    let showTitle: Bool
    let isCutout: Bool
    let onSelect: () -> Void
    let onOpenSingle: () -> Void

    @State private var isHovered = false

    var body: some View {
        VStack(spacing: 4) {
            if showTitle {
                Text(displayTitle)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
            }
            if let img = image {
                Image(decorative: img, scale: 1.0)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .background {
                        if isCutout { CheckerboardBackground() }
                    }
                    .padding(3)
                    .overlay(
                        RoundedRectangle(cornerRadius: 6)
                            .strokeBorder(
                                isActive
                                    ? Color.accentColor
                                    : (isHovered ? Color.primary.opacity(0.28) : Color.clear),
                                lineWidth: 2
                            )
                    )
            } else {
                Rectangle()
                    .fill(Color.gray.opacity(0.2))
                    .aspectRatio(1.2, contentMode: .fit)
            }
        }
        .contentShape(Rectangle())
        .focusable()
        .onHover { isHovered = $0 }
        .onTapGesture(count: 2) { onOpenSingle() }
        .onTapGesture { onSelect() }
        .onKeyPress(.return) {
            onOpenSingle()
            return .handled
        }
        .onKeyPress(.space) {
            onSelect()
            return .handled
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L10n.fmt("%@，峰值 %@", sample.displayName, sample.lumActualMax.formatted()))
        .accessibilityHint(L10n.tr("点击选中，回车或双击在单图中打开"))
        .accessibilityAddTraits(isActive ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { onSelect() }
        .accessibilityAction(named: L10n.tr("在单图中打开")) { onOpenSingle() }
    }
}

private struct HoverReadoutView: View {
    @ObservedObject var hover: HoverState

    var body: some View {
        if let h = hover.readout {
            Text(L10n.fmt("(%lld, %lld) 发光计数 %lld", h.x, h.y, Int(h.raw)))
                .fixedSize()
                .layoutPriority(1)
        }
    }
}

struct StatusFooterView: View {
    @ObservedObject var state: AppState

    private func warning(_ title: String) -> some View {
        Label {
            Text(title)
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        }
        .font(.footnote.weight(.medium))
        .fixedSize()
    }

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                if let sample = state.activeSample {
                    Text(sample.metadataSummary)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .help(sample.metadataSummary)
                } else {
                    Text(L10n.tr("就绪")).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                if state.hasMixedExposuresInSelection && state.selectedSamples.count > 1 {
                    warning(state.selectedSamples.contains { $0.exposureMs == nil } ? L10n.tr("曝光信息不全") : L10n.tr("曝光时长不一"))
                        .help(L10n.tr("已选样本的曝光时间不同或信息不全。比较原始计数时请结合曝光时间解读。"))
                }
                if state.isClipped {
                    warning(L10n.tr("超出上限"))
                        .help(L10n.tr("有像素超出显示上限，原始计数保持不变。"))
                }
                HoverReadoutView(hover: state.hover)
            }
            if let banner = state.statusBanner {
                Text(banner)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .help(banner)
            }
        }
        .font(.footnote.monospacedDigit())
        .padding(.top, state.viewMode == .grid ? 12 : 2)
    }
}

// MARK: - Right Inspector
struct InspectorView: View {
    @ObservedObject var state: AppState

    private var effectiveMode: DisplayMode {
        state.viewMode == .grid ? state.displayMode : state.currentImageSettings.displayMode
    }

    private var luminescenceDisabled: Bool {
        effectiveMode == .brightfield
    }

    private var brightfieldDisabled: Bool {
        !effectiveMode.requiresBrightfield
    }

    /// Safe non-crashing Min binding enforcing 0 <= scaleMin < scaleMax <= 65535
    private var safeMinBinding: Binding<Double> {
        Binding(
            get: { min(max(state.settings.scaleMin.isFinite ? state.settings.scaleMin : 0, 0), 65534) },
            set: { raw in
                guard raw.isFinite else { return }
                let clamped = min(max(raw.rounded(), state.settings.useLogScale ? 1 : 0), 65534)
                var s = state.settings
                s.scaleMin = clamped
                if s.scaleMax <= clamped {
                    s.scaleMax = min(65535, clamped + 10)
                }
                state.settings = s
            }
        )
    }

    /// Safe non-crashing Max binding enforcing 0 <= scaleMin < scaleMax <= 65535
    private var safeMaxBinding: Binding<Double> {
        Binding(
            get: { min(max(state.settings.scaleMax.isFinite ? state.settings.scaleMax : 15000, 1), 65535) },
            set: { raw in
                guard raw.isFinite else { return }
                let clamped = min(max(raw.rounded(), state.settings.useLogScale ? 2 : 1), 65535)
                var s = state.settings
                s.scaleMax = clamped
                if s.scaleMin >= clamped {
                    s.scaleMin = max(s.useLogScale ? 1 : 0, clamped - 10)
                }
                state.settings = s
            }
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            Picker(L10n.tr("检查器"), selection: $state.inspectorTab) {
                ForEach(InspectorTab.allCases) { item in
                    Text(item.localizedTitle).tag(item)
                }
            }
            .disabled(state.isCropping)
            .labelsHidden()
            .pickerStyle(.segmented)
            .controlSize(.regular)
            .padding(.horizontal, 12)
            .frame(minHeight: 50)

            ScrollView {
                VStack(spacing: 16) {
                    switch state.inspectorTab {
                    case .scale:
                        rangeCard
                        paletteCard
                        overlayCard
                    case .roi:
                        roiToolCard
                        roiStatsCard
                    case .export:
                        if let sample = state.activeSample {
                            CropCard(state: state, sample: sample)
                        }
                        if !state.isCropping {
                            scaleStyleCard
                            exportCard
                        }
                    }
                }
                .font(.callout)
                .padding(.horizontal, 12)
                .padding(.bottom, 12)
            }
            .id(state.inspectorTab)
        }
        .background(.background)
        .onChange(of: state.isCropping, initial: true) { _, cropping in
            if cropping { state.inspectorTab = .export }
        }
    }

    private var roiToolCard: some View {
        WorkspaceCard(L10n.tr("ROI 定量选区")) {
            if state.viewMode != .single {
                VStack(alignment: .leading, spacing: 8) {
                    Text(L10n.tr("请在单图视图下绘制或移动 ROI 选区。"))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    CapsuleAction(L10n.tr("切换到单图视图")) {
                        state.viewMode = .single
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    Text(L10n.tr("框选工具"))
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.secondary)
                    Picker(L10n.tr("框选工具"), selection: $state.activeTool) {
                        Text(L10n.tr("关闭")).tag(ROIShape.none)
                        Text(L10n.tr("椭圆")).tag(ROIShape.ellipse)
                        Text(L10n.tr("矩形")).tag(ROIShape.rectangle)
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                }
                Text(
                    state.activeTool == .none
                        ? L10n.tr("选择「椭圆」或「矩形」后在左侧图像上拖动框选；选回「关闭」可避免看图时误触。")
                        : L10n.tr("在已有选区外拖动绘制新选区；拖动选区内部可按原图整像素平移（保持面积不变）。")
                )
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

                if state.activeROI == nil {
                    HStack(spacing: 8) {
                        CapsuleAction(L10n.tr("新建椭圆")) { state.createDefaultROI(.ellipse) }
                        CapsuleAction(L10n.tr("新建矩形")) { state.createDefaultROI(.rectangle) }
                    }
                    .help(L10n.tr("在画面中央创建默认选区，方便键盘或旁白用户精确微调"))
                } else if let roi = state.activeROI, let sample = state.activeSample {
                    ROIGeometryControls(state: state, sample: sample, roi: roi)
                }
            }

            Divider()

            SwitchRow(
                L10n.tr("所有样本套用同一选区"),
                isOn: Binding(
                    get: { state.shareROIAcrossSamples },
                    set: { state.setShareROIAcrossSamples($0) }
                )
            )
            .help(L10n.tr("开启后所有样本共用原图坐标中的同一个 ROI；再次开启时保留已有共用选区，不自动覆盖。"))

            if state.shareROIAcrossSamples && state.canReplaceSharedROI {
                CapsuleAction(L10n.tr("用当前样本的选区替换共用 ROI"), systemImage: "arrow.triangle.2.circlepath") {
                    state.replaceSharedROIWithActive()
                }
            }

            CapsuleAction(L10n.tr("清除当前选区"), systemImage: "trash") {
                state.setActiveROI(nil)
            }
            .disabled(state.activeROI == nil)
        }
    }

    private var roiStatsCard: some View {
        WorkspaceCard(L10n.tr("发光定量读数")) {
            if state.activeROI != nil {
                if state.currentImageSettings.displayMode == .brightfield {
                    Text(L10n.tr("读数始终来自原始 16 位发光通道，不受当前明场预览或裁切影响。"))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                let notes = state.activeROIVisibilityNotes
                if !notes.isEmpty {
                    Label {
                        Text(notes.joined(separator: L10n.tr("；")))
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    }
                    .font(.footnote)
                    .fixedSize(horizontal: false, vertical: true)
                }
                if let stats = state.activeROIStats {
                    VStack(spacing: 6) {
                        roiMetricRow(L10n.tr("总计数"), stats.totalCounts.formatted(.number.precision(.fractionLength(0))))
                        roiMetricRow(L10n.tr("超阈值和"), stats.netTotalAboveMin.formatted(.number.precision(.fractionLength(0))))
                        roiMetricRow(L10n.tr("均值"), stats.mean.formatted(.number.precision(.fractionLength(1))))
                        roiMetricRow(L10n.tr("峰值"), stats.maxVal.formatted())
                        roiMetricRow(L10n.tr("总体标准差"), stats.stdDev.formatted(.number.precision(.fractionLength(2))))
                        roiMetricRow(L10n.tr("采样像素数"), "\(stats.pixelCount.formatted()) px")
                    }
                } else {
                    Text(L10n.tr("当前 ROI 完全超出本样本图像边界，无图内采样像素。"))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Divider()
                VStack(spacing: 8) {
                    CapsuleAction(L10n.tr("复制当前"), systemImage: "doc.on.doc", primary: true) {
                        state.copyROICSVToClipboard()
                    }
                    .disabled(state.activeROIStats == nil)
                    .help(L10n.tr("复制当前样本的 ROI 统计表格"))
                    CapsuleAction(L10n.fmt("复制勾选（%lld）", state.selectedSampleIDs.count)) {
                        state.copyROICSVToClipboard(selected: true)
                    }
                    .disabled(!state.selectionHasAnyValidROI)
                }
            } else {
                Text(L10n.tr("尚未在当前样本绘制 ROI 选区。选择上方「椭圆」或「矩形」后在单图上拖动即可实时计算发光定量数据。"))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if state.selectionHasAnyValidROI {
                    CapsuleAction(L10n.fmt("复制勾选（%lld）", state.selectedSampleIDs.count)) {
                        state.copyROICSVToClipboard(selected: true)
                    }
                }
            }
        }
    }

    private func roiMetricRow(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title).foregroundStyle(.secondary)
            Spacer()
            Text(value).monospacedDigit().fontWeight(.medium)
        }
    }

    private var rangeCard: some View {
        WorkspaceCard(L10n.tr("发光范围")) {
            SwitchRow(
                L10n.tr("全组统一标尺"),
                isOn: Binding(
                    get: { state.effectiveUseUnifiedScale },
                    set: { state.settings.useUnifiedScale = $0 }
                )
            )
            .disabled(state.viewMode == .grid)

            if state.viewMode == .grid {
                Text(L10n.tr("拼图视图自动使用全组统一标尺，切回单图将恢复原设置。"))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            SwitchRow(L10n.tr("对数标尺 (Log₁₀)"), isOn: $state.settings.useLogScale)
                .onChange(of: state.settings.useLogScale) { _, log in
                    if log { state.settings.scaleMin = max(1, state.settings.scaleMin) }
                    state.settings.sanitize()
                }

            VStack(spacing: 8) {
                limitRow(L10n.tr("下限"), value: safeMinBinding, range: (state.settings.useLogScale ? 1 : 0)...65534, step: 10)
                limitRow(L10n.tr("上限"), value: safeMaxBinding, range: (state.settings.useLogScale ? 2 : 1)...65535, step: 50)
            }
            .disabled(!state.effectiveUseUnifiedScale)

            CapsuleAction(L10n.tr("自动（组原生范围）")) {
                state.applyAutoGroupRange()
            }
            .help(L10n.tr("按当前勾选样本的最小下限与最大上限设置全组统一标尺"))

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                CapsuleAction(L10n.tr("700 – 组峰值")) {
                    state.applyPreset(minVal: 700, maxVal: state.selectedGroupMaxRaw)
                }
                CapsuleAction("700 – 10,000") { state.applyPreset(minVal: 700, maxVal: 10000) }
                CapsuleAction("700 – 15,000") { state.applyPreset(minVal: 700, maxVal: 15000) }
                CapsuleAction("700 – 25,000") { state.applyPreset(minVal: 700, maxVal: 25000) }
            }
            .monospacedDigit()

            if !state.effectiveUseUnifiedScale, let sample = state.activeSample {
                let range = state.currentImageSettings.effectiveRange(for: sample)
                Text(L10n.fmt("当前样本范围  %@ – %@", Int(range.0).formatted(), Int(range.1).formatted()))
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .disabled(luminescenceDisabled)
    }

    private func limitRow(_ name: String, value: Binding<Double>, range: ClosedRange<Double>, step: Double) -> some View {
        let span = max(range.upperBound - range.lowerBound, 1)
        // Quadratic slider mapping gives fine control over low luminescence counts (0–5,000) while preserving exact integer text entry.
        let quadraticBinding = Binding<Double>(
            get: {
                let norm = min(max((value.wrappedValue - range.lowerBound) / span, 0), 1)
                return sqrt(norm)
            },
            set: { pos in
                let clampedPos = min(max(pos, 0), 1)
                let raw = range.lowerBound + clampedPos * clampedPos * span
                let snapped: Double
                if clampedPos <= 0 {
                    snapped = range.lowerBound
                } else if clampedPos >= 1 {
                    snapped = range.upperBound
                } else if raw < 1000 {
                    snapped = raw.rounded()
                } else {
                    snapped = (raw / step).rounded() * step
                }
                value.wrappedValue = min(range.upperBound, max(range.lowerBound, snapped))
            }
        )
        return HStack(spacing: 10) {
            Text(name)
            TextField(name, value: value, format: .number)
                .textFieldStyle(.roundedBorder)
                .monospacedDigit()
                .frame(width: 76)
            Slider(value: quadraticBinding, in: 0...1)
                .accessibilityLabel(name)
                .accessibilityValue("\(Int(value.wrappedValue.rounded()))")
        }
    }

    private var paletteCard: some View {
        WorkspaceCard(L10n.tr("伪彩")) {
            VStack(spacing: 2) {
                ForEach(FluorescenceColormap.allCases) { map in
                    PaletteOptionRow(
                        map: map,
                        selected: state.settings.colormap == map,
                        action: { state.settings.colormap = map }
                    )
                }
            }
            .padding(.horizontal, -6)
        }
        .disabled(luminescenceDisabled)
    }

    private var overlayCard: some View {
        let transparentActive = effectiveMode == .cutout || state.settings.transparentBelowMin
        let isDefaultBrightfield = state.settings.bfAutoLevel
            && abs(state.settings.bfBrightness) < 0.001
            && abs(state.settings.bfContrast - 1.0) < 0.001
        return WorkspaceCard(L10n.tr("叠加与明场")) {
            SwitchRow(L10n.tr("隐藏不高于下限的信号"), isOn: Binding(
                get: { effectiveMode == .cutout || state.settings.transparentBelowMin },
                set: { state.settings.transparentBelowMin = $0 }
            ))
            .disabled(luminescenceDisabled || effectiveMode == .cutout)

            let overlayBlendDisabled = luminescenceDisabled || effectiveMode == .luminescence
            adjustment(
                L10n.tr("不透明度"),
                value: $state.settings.lumOpacity,
                range: 0.1...1,
                readout: state.settings.lumOpacity.formatted(.percent.precision(.fractionLength(0)))
            )
            .disabled(overlayBlendDisabled)

            adjustment(
                L10n.tr("边缘柔化"),
                value: $state.settings.softEdgeFeather,
                range: 0...0.25,
                readout: state.settings.softEdgeFeather.formatted(.percent.precision(.fractionLength(0)))
            )
            .disabled(overlayBlendDisabled || !transparentActive)

            Divider()

            HStack {
                Text(L10n.tr("明场调整")).font(.footnote.weight(.medium)).foregroundStyle(.secondary)
                Spacer()
                Button(L10n.tr("重置明场")) {
                    state.resetBrightfield()
                }
                .buttonStyle(.link)
                .font(.footnote)
                .disabled(brightfieldDisabled || isDefaultBrightfield)
            }

            SwitchRow(L10n.tr("明场自动窗口"), isOn: $state.settings.bfAutoLevel)
                .disabled(brightfieldDisabled)

            adjustment(
                L10n.tr("明场亮度"),
                value: $state.settings.bfBrightness,
                range: -0.4...0.4,
                readout: String(format: "%+.2f", state.settings.bfBrightness)
            )
            .disabled(brightfieldDisabled)

            adjustment(
                L10n.tr("明场对比"),
                value: $state.settings.bfContrast,
                range: 0.5...2.5,
                readout: String(format: "%.2f×", state.settings.bfContrast)
            )
            .disabled(brightfieldDisabled)
        }
    }

    private func adjustment(
        _ name: String, value: Binding<Double>, range: ClosedRange<Double>, readout: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(name)
                Spacer(minLength: 8)
                Text(readout)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            Slider(value: value, in: range).accessibilityLabel(name)
        }
    }

    private var scaleStyleCard: some View {
        WorkspaceCard(L10n.tr("标尺与拼图")) {
            Picker(L10n.tr("标尺底色"), selection: $state.settings.colorbarTheme) {
                ForEach(ColorbarTheme.allCases) { theme in Text(theme.localizedTitle).tag(theme) }
            }
            HStack {
                Text(L10n.tr("单位标签"))
                TextField("Counts", text: $state.settings.colorbarUnit)
                    .textFieldStyle(.roundedBorder)
            }
            .help(L10n.tr("仅修改标注，不改变原始计数或换算单位。"))

            SwitchRow(L10n.tr("科学计数法刻度 (1.5×10⁴)"), isOn: $state.settings.scientificNotation)
            SwitchRow(L10n.tr("右侧预览标尺"), isOn: $state.settings.showColorbarInPreview)
            SwitchRow(L10n.tr("拼图显示样本名"), isOn: $state.settings.showSampleTitleInGrid)
            Stepper(L10n.fmt("拼图列数  %lld 列", state.settings.gridColumns), value: $state.settings.gridColumns, in: 1...10)
        }
    }

    private var exportCard: some View {
        let fmt = state.exportImageFormat.rawValue
        let hasBF = state.activeSample?.brightfield != nil
        return WorkspaceCard(L10n.tr("导出 · 300 DPI")) {
            HStack {
                Text(L10n.tr("导出格式"))
                Spacer()
                Picker(L10n.tr("导出格式"), selection: $state.exportImageFormat) {
                    ForEach(ExportImageFormat.allCases) { format in
                        Text(format.rawValue).tag(format)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .fixedSize()
            }
            .help(L10n.tr("应用于组合图、明场图、发光图、透明层、标尺与拼图（TIFF 为无损 LZW，保留透明通道与 300 DPI）"))

            CapsuleAction(
                hasBF
                    ? L10n.fmt("导出组合图（明场 + 发光 + 标尺 · %@）", fmt)
                    : L10n.fmt("导出组合图（发光 + 标尺 · %@）", fmt),
                systemImage: "square.stack.3d.up",
                primary: true
            ) {
                state.exportCompositeWithScale()
            }
            .controlSize(.large)
            .disabled(state.activeSample == nil)
            .help(
                hasBF
                    ? L10n.fmt("将当前样本的明场 + 发光 + 标尺合成一张 300 DPI %@ 导出 (⌘E)", fmt)
                    : L10n.fmt("当前样本无明场，将发光图与标尺合成一张 300 DPI %@ 导出 (⌘E)", fmt)
            )

            VStack(alignment: .leading, spacing: 8) {
                Text(L10n.fmt("分图分别导出（%@）", fmt))
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    CapsuleAction(L10n.tr("明场图")) { state.exportSampleLayer(.brightfield) }
                        .disabled(!hasBF)
                        .help(L10n.fmt("单独导出当前样本的明场渲染图（300 DPI %@）", fmt))
                    CapsuleAction(L10n.tr("发光图")) { state.exportSampleLayer(.luminescence) }
                        .help(L10n.fmt("单独导出当前样本的发光图（300 DPI %@）", fmt))
                }
                HStack(spacing: 8) {
                    CapsuleAction(L10n.tr("透明发光层")) { state.exportSampleLayer(.cutout) }
                        .help(L10n.fmt("单独导出透明底发光层，保留透明通道（300 DPI %@）", fmt))
                    CapsuleAction(L10n.tr("独立标尺")) { state.exportStandaloneColorbar() }
                        .help(L10n.fmt("单独导出高清标尺条（300 DPI %@）", fmt))
                }
            }
            .disabled(state.activeSample == nil)

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                Text(L10n.tr("多样本与原始数据"))
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.secondary)
                let gridExportDisabled = state.selectedSamples.isEmpty || !state.effectiveUseUnifiedScale ||
                    (state.displayMode.requiresBrightfield && !state.selectionHasBrightfield)
                let gridExportTitle = L10n.fmt("导出拼图（%lld）", state.selectedSamples.count)
                let gridExportHelp = L10n.fmt("导出已选样本的统一标尺拼图（300 DPI %@）", fmt)
                let rawExportTitle = L10n.tr("16 位原始 TIFF")
                let rawExportHelp = L10n.tr("导出未经裁切与着色的无损 16 位单通道原始发光 TIFF")
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        CapsuleAction(gridExportTitle, preventTruncation: true) {
                            state.exportFigureGridNow()
                        }
                        .disabled(gridExportDisabled)
                        .help(gridExportHelp)

                        CapsuleAction(rawExportTitle, preventTruncation: true) {
                            state.exportCurrentRaw16TIFF()
                        }
                        .disabled(state.activeSample == nil)
                        .help(rawExportHelp)
                    }
                    VStack(spacing: 8) {
                        CapsuleAction(gridExportTitle) {
                            state.exportFigureGridNow()
                        }
                        .disabled(gridExportDisabled)
                        .help(gridExportHelp)

                        CapsuleAction(rawExportTitle) {
                            state.exportCurrentRaw16TIFF()
                        }
                        .disabled(state.activeSample == nil)
                        .help(rawExportHelp)
                    }
                }
                if !state.effectiveUseUnifiedScale && !state.selectedSampleIDs.isEmpty {
                    Text(L10n.tr("导出多样本拼图需开启「全组统一标尺」或在拼图视图下导出。"))
                        .font(.footnote).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else if state.displayMode.requiresBrightfield && !state.selectedSampleIDs.isEmpty && !state.selectionHasBrightfield {
                    Text(L10n.tr("勾选的样本中有缺少明场的图像，请切换到发光图或透明层再导出拼图。"))
                        .font(.footnote).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                CapsuleAction(L10n.tr("批量导出已选样本…"), systemImage: "square.and.arrow.up") {
                    state.showBatchOptions()
                }
                .disabled(state.selectedSamples.isEmpty)
            }
        }
    }
}

private struct PaletteOptionRow: View {
    let map: FluorescenceColormap
    let selected: Bool
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Capsule()
                    .fill(map.swiftUIGradient)
                    .frame(width: 78, height: 12)
                    .overlay(Capsule().strokeBorder(.primary.opacity(0.15), lineWidth: 0.5))
                Text(map.localizedTitle).lineLimit(1)
                Spacer(minLength: 0)
                if selected {
                    Image(systemName: "checkmark")
                        .font(.callout.bold())
                        .foregroundStyle(Color.accentColor)
                }
            }
            .padding(.horizontal, 8)
            .frame(minHeight: 28)
            .background(
                selected
                    ? Color.accentColor.opacity(0.12)
                    : (isHovered ? Color.primary.opacity(0.06) : Color.clear),
                in: RoundedRectangle(cornerRadius: 9)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct SwitchRow: View {
    let title: String
    @Binding var isOn: Bool

    init(_ title: String, isOn: Binding<Bool>) {
        self.title = title
        _isOn = isOn
    }

    var body: some View {
        HStack {
            Text(title).accessibilityHidden(true)
            Spacer()
            Toggle(title, isOn: $isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
        }
    }
}

struct BatchExportSheet: View {
    @ObservedObject var state: AppState

    var body: some View {
        let count = state.selectedSamples.count
        let ext = state.batchOptions.imageFormat.fileExtension
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text(L10n.tr("批量导出")).font(.title2.bold())
                Spacer()
                Text(L10n.fmt("已选 %lld 个样本", count)).foregroundStyle(.secondary)
            }

            HStack {
                Text(L10n.tr("渲染图格式（300 DPI）")).font(.callout.weight(.medium))
                Spacer()
                Picker(L10n.tr("渲染图格式"), selection: $state.batchOptions.imageFormat) {
                    ForEach(ExportImageFormat.allCases) { format in
                        Text(format.rawValue).tag(format)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .fixedSize()
            }

            SwitchRow(
                L10n.fmt("全组统一标尺导出（%@–%@）", Int(state.settings.scaleMin).formatted(), Int(state.settings.scaleMax).formatted()),
                isOn: Binding(get: { state.batchOptions.forceUnifiedScale }, set: { state.configureBatch(unified: $0) })
            )
            .font(.callout.weight(.medium))

            if !state.batchOptions.forceUnifiedScale {
                Label(L10n.tr("各样本使用独立标尺，已关闭拼图和共用标尺导出。"), systemImage: "info.circle")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if !state.selectionHasBrightfield {
                Label(L10n.tr("所选样本中有缺少明场的图像，已禁用明场叠图和明场图，可导出组合图、发光图、透明层和发光拼图。"), systemImage: "info.circle")
                    .font(.callout).foregroundStyle(.secondary)
            }

            WorkspaceCard(L10n.tr("导出内容")) {
                Toggle(isOn: $state.batchOptions.exportOverlayWithScale) {
                    Text(
                        state.selectionHasBrightfield
                            ? L10n.fmt("组合图：明场 + 发光 + 标尺 (*_with_scale.%@)", ext)
                            : (state.selectionHasMixedBrightfield
                                ? L10n.fmt("组合图：按样本自动叠图 + 标尺 (*_with_scale.%@)", ext)
                                : L10n.fmt("组合图：发光 + 标尺 (*_with_scale.%@)", ext))
                    )
                    .fixedSize(horizontal: false, vertical: true)
                }
                Toggle(L10n.fmt("明场叠加图（不含标尺）(*_overlay.%@)", ext), isOn: $state.batchOptions.exportOverlay)
                    .disabled(!state.selectionHasBrightfield)
                Divider()
                Toggle(L10n.fmt("单独明场图 (*_brightfield.%@)", ext), isOn: $state.batchOptions.exportBrightfield)
                    .disabled(!state.selectionHasBrightfield)
                Toggle(L10n.fmt("单独发光图 (*_luminescence.%@)", ext), isOn: $state.batchOptions.exportLuminescence)
                Toggle(L10n.fmt("单独透明发光层 (*_cutout.%@)", ext), isOn: $state.batchOptions.exportCutout)
                Toggle(L10n.fmt("独立 300 DPI 高清标尺条 (00_Colorbar.%@)", ext), isOn: $state.batchOptions.exportColorbar)
                    .disabled(!state.batchOptions.forceUnifiedScale)
                Divider()
                Toggle(L10n.fmt("统一标尺多样本拼图 (00_Figure_Grid.%@)", ext), isOn: $state.batchOptions.exportGrid)
                    .disabled(!state.batchOptions.forceUnifiedScale)
                if state.batchOptions.exportGrid && state.batchOptions.forceUnifiedScale {
                    Picker(
                        L10n.tr("拼图模式"),
                        selection: Binding(
                            get: { state.batchGridDisplayMode },
                            set: { state.batchGridDisplayMode = $0 }
                        )
                    ) {
                        Text(DisplayMode.overlay.segmentTitle).tag(DisplayMode.overlay)
                            .disabled(!state.selectionHasBrightfield)
                        Text(DisplayMode.luminescence.segmentTitle).tag(DisplayMode.luminescence)
                        Text(DisplayMode.cutout.segmentTitle).tag(DisplayMode.cutout)
                        Text(DisplayMode.brightfield.segmentTitle).tag(DisplayMode.brightfield)
                            .disabled(!state.selectionHasBrightfield)
                    }
                    .pickerStyle(.segmented)
                    .padding(.leading, 20)
                }
                Toggle(L10n.tr("标尺与 ROI 定量元数据表 (00_Scale_Metadata.csv)"), isOn: $state.batchOptions.exportMetadataCSV)
                Toggle(L10n.tr("16 位原始发光 TIFF 和 BLT2 明场 TIFF (*_raw16.tif)"), isOn: $state.batchOptions.exportRaw16TIFF)
            }

            HStack {
                Spacer()
                Button(L10n.tr("取消")) {
                    state.showBatchExportSheet = false
                }
                .keyboardShortcut(.cancelAction)
                Button(L10n.tr("选择目录并开始导出…")) {
                    state.runBatchExport()
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(
                    count == 0
                        || !state.batchOptions.hasOutput
                        || (state.batchOptions.requiresBrightfield && !state.selectionHasBrightfield)
                )
            }
            .buttonBorderShape(.capsule)
            .controlSize(.large)
        }
        .padding(24)
        .frame(minWidth: 500, idealWidth: 540, maxWidth: 620)
        .background(.background)
    }
}

private struct ROIGeometryControls: View {
    @ObservedObject var state: AppState
    let sample: BLT2Sample
    let roi: ROIRegion

    var body: some View {
        let r = roi.pixelRect.standardized
        let x = Int(r.minX.rounded())
        let y = Int(r.minY.rounded())
        let w = max(1, Int(r.width.rounded()))
        let h = max(1, Int(r.height.rounded()))
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text(L10n.tr("位置与尺寸")).font(.footnote.weight(.medium)).foregroundStyle(.secondary)
                Spacer()
                HStack(spacing: 4) {
                    nudgeButton("arrow.left", label: L10n.tr("ROI 向左移动 1 像素"), dx: -1, dy: 0)
                    nudgeButton("arrow.up", label: L10n.tr("ROI 向上移动 1 像素"), dx: 0, dy: -1)
                    nudgeButton("arrow.down", label: L10n.tr("ROI 向下移动 1 像素"), dx: 0, dy: 1)
                    nudgeButton("arrow.right", label: L10n.tr("ROI 向右移动 1 像素"), dx: 1, dy: 0)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            HStack(spacing: 8) {
                roiField("X", accessibilityLabel: "ROI X", value: x) { state.updateActiveROICoordinate(.x, to: $0) }
                roiField("Y", accessibilityLabel: "ROI Y", value: y) { state.updateActiveROICoordinate(.y, to: $0) }
            }
            HStack(spacing: 8) {
                roiField(L10n.tr("宽"), accessibilityLabel: L10n.tr("ROI 宽度"), value: w) { state.updateActiveROICoordinate(.width, to: $0) }
                roiField(L10n.tr("高"), accessibilityLabel: L10n.tr("ROI 高度"), value: h) { state.updateActiveROICoordinate(.height, to: $0) }
            }
        }
    }

    private func nudgeButton(_ symbol: String, label: String, dx: Int, dy: Int) -> some View {
        Button {
            let step = NSEvent.modifierFlags.contains(.shift) ? 10 : 1
            state.nudgeActiveROI(dx: dx * step, dy: dy * step)
        } label: {
            Image(systemName: symbol)
        }
        .accessibilityLabel(label)
        .help(L10n.fmt("%@（按住 Shift 每次 10 像素）", label))
    }

    private func roiField(_ title: String, accessibilityLabel: String, value: Int, commit: @escaping (Int) -> Void) -> some View {
        HStack(spacing: 4) {
            Text(title)
                .foregroundStyle(.secondary)
                .frame(minWidth: 16, alignment: .leading)
                .accessibilityHidden(true)
            TextField(title, value: Binding(get: { value }, set: { commit($0) }), format: .number)
                .textFieldStyle(.roundedBorder)
                .monospacedDigit()
                .multilineTextAlignment(.trailing)
                .accessibilityLabel(accessibilityLabel)
        }
    }
}

struct CheckerboardBackground: View {
    var forceLight: Bool = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let darkAppearance = !forceLight && scheme == .dark
        let light = Color(white: darkAppearance ? 0.30 : 0.94)
        let dark = Color(white: darkAppearance ? 0.22 : 0.84)
        Canvas { ctx, size in
            let sq: CGFloat = 12
            let cols = Int(ceil(size.width / sq))
            let rows = Int(ceil(size.height / sq))
            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(light))
            var darkSquares = Path()
            for r in 0..<rows {
                for c in 0..<cols where !(r + c).isMultiple(of: 2) {
                    darkSquares.addRect(CGRect(x: CGFloat(c) * sq, y: CGFloat(r) * sq, width: sq, height: sq))
                }
            }
            ctx.fill(darkSquares, with: .color(dark))
        }
    }
}
