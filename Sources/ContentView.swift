import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @ObservedObject var state: AppState
    @State private var isDropTargeted = false

    @State private var inspectorVisible = true
    @State private var sidebarVisible = true

    var body: some View {
        Group {
            if state.samples.isEmpty {
                EmptyCanvasView(state: state)
            } else {
                HSplitView {
                    if sidebarVisible {
                        SidebarView(state: state)
                            .frame(minWidth: 212, idealWidth: 228, maxWidth: 280)
                    }
                    CenterWorkspaceView(state: state)
                        .frame(minWidth: 475, idealWidth: 680)
                    if inspectorVisible {
                        InspectorView(state: state)
                            .frame(minWidth: 300, idealWidth: 316, maxWidth: 360)
                    }
                }
                .navigationTitle(state.viewMode == .grid ? "拼图" : state.activeSample?.displayName ?? "OpenBLT2")
                .navigationSubtitle("已选 \(state.selectedSamples.count) / \(state.samples.count)")
                .toolbar(id: "Workspace") {
                    ToolbarItem(id: "samples", placement: .navigation) {
                        Button {
                            sidebarVisible.toggle()
                        } label: {
                            Label("样本列表", systemImage: "sidebar.left")
                        }
                        .keyboardShortcut("s", modifiers: [.control, .command])
                        .help("显示或隐藏样本列表 (⌃⌘S)")
                    }
                    ToolbarItem(id: "open", placement: .navigation) {
                        Button {
                            state.presentOpenPanel()
                        } label: {
                            Label("添加样本", systemImage: "folder.badge.plus")
                        }.help("添加样本或文件夹 (⌘O)")
                    }
                    ToolbarItem(id: "export") {
                        Button {
                            state.showBatchOptions()
                        } label: {
                            Label("批量导出", systemImage: "square.and.arrow.up")
                        }
                        .disabled(state.selectedSamples.isEmpty)
                        .help("批量导出 (⇧⌘E)")
                    }
                    ToolbarItem(id: "inspector") {
                        Button {
                            inspectorVisible.toggle()
                        } label: {
                            Label("检查器", systemImage: "sidebar.right")
                        }
                        .keyboardShortcut("i", modifiers: [.option, .command])
                        .help("显示或隐藏检查器 (⌥⌘I)")
                    }
                }
            }
        }
        .frame(minWidth: 1000, minHeight: 600)
        .background(.background)
        .disabled(state.isBusy)
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 12)
                    .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 3, dash: [8]))
                    .background(Color.accentColor.opacity(0.08))
                    .padding(10)
                    .allowsHitTesting(false)
            }
        }
        .overlay {
            if state.isBusy {
                ZStack {
                    Color.black.opacity(0.22)
                    HStack(spacing: 12) {
                        ProgressView()
                            .controlSize(.small)
                        Text(state.busyLabel.isEmpty ? "处理中..." : state.busyLabel)
                            .font(.callout.weight(.medium))
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 12)
                    .workspaceHUD()
                }
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            let files = urls.filter(\.isFileURL)
            guard !files.isEmpty else { return false }
            state.openURLs(files)
            return true
        } isTargeted: { active in
            isDropTargeted = active
        }
        // Fine-grained reactive updates: only re-render what actually changed
        .onChange(of: state.displaySettings.pixelKey) { _, _ in
            state.scheduleSingleRender(debounceMs: 12)
            state.scheduleGridRender(debounceMs: 45)
        }
        .onChange(of: state.settings.colorbarKey) { _, _ in
            state.scheduleColorbarRender()
        }
        .onChange(of: state.displayMode) { _, _ in state.scheduleColorbarRender() }
        .onChange(of: state.activeSampleID) { _, _ in
            state.scheduleSingleRender(debounceMs: 0)
            state.scheduleColorbarRender()
        }
        .onChange(of: state.viewMode) { _, _ in
            state.scheduleColorbarRender()
            state.scheduleGridRender(debounceMs: 0)
        }
        .sheet(isPresented: $state.showBatchExportSheet) {
            BatchExportSheet(state: state)
        }
        .alert(
            "提示",
            isPresented: Binding(
                get: { state.errorMessage != nil },
                set: { if !$0 { state.errorMessage = nil } }
            )
        ) {
            Button("确定", role: .cancel) { state.errorMessage = nil }
        } message: {
            Text(state.errorMessage ?? "")
        }
    }
}

// MARK: - Left Sidebar
struct SidebarView: View {
    @ObservedObject var state: AppState

    var body: some View {
        VStack(spacing: 16) {
            VStack(spacing: 12) {
                HStack {
                    Text("样本").font(.headline)
                    Text("\(state.selectedSampleIDs.count)/\(state.samples.count)")
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("已选 \(state.selectedSampleIDs.count) 个，共 \(state.samples.count) 个")
                    Spacer(minLength: 4)
                    Button {
                        state.presentOpenPanel()
                    } label: {
                        Label("添加样本", systemImage: "plus")
                            .labelStyle(.iconOnly)
                    }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.circle)
                    .help("添加 BLT2、16 位 TIFF 或实验文件夹 (⌘O)")
                }
                HStack(spacing: 8) {
                    CapsuleAction(state.selectedSampleIDs.count == state.samples.count ? "取消全选" : "全选") {
                        state.toggleSelectAll()
                    }
                    Button(role: .destructive) {
                        state.clearAllSamples()
                    } label: {
                        Text("清空").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                    .help("从工作区移除所有样本，保留原文件")
                }
            }
            .padding(14)
            .workspaceSurface()

            List(state.samples) { sample in
                SampleRow(
                    sample: sample,
                    isActive: state.activeSample?.id == sample.id,
                    isChecked: state.selectedSampleIDs.contains(sample.id),
                    onToggleCheck: {
                        if state.selectedSampleIDs.contains(sample.id) {
                            state.selectedSampleIDs.remove(sample.id)
                        } else {
                            state.selectedSampleIDs.insert(sample.id)
                        }
                        state.scheduleGridRender(debounceMs: 0)
                    },
                    onSelect: { state.activeSampleID = sample.id },
                    onRemove: { state.removeSample(sample.id) }
                )
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 2, leading: 0, bottom: 2, trailing: 0))
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .padding(.vertical, 6)
            .workspaceSurface()
        }
        .padding(12)
        .background(.background)
    }
}

struct SampleRow: View {
    let sample: BLT2Sample
    let isActive: Bool
    let isChecked: Bool
    let onToggleCheck: () -> Void
    let onSelect: () -> Void
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Toggle("选择 \(sample.displayName) 用于拼图和导出", isOn: Binding(
                get: { isChecked },
                set: { if $0 != isChecked { onToggleCheck() } }
            ))
            .toggleStyle(.checkbox)
            .labelsHidden()

            Button(action: onSelect) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 4) {
                        Text(sample.displayName)
                            .font(.body.weight(isActive ? .semibold : .regular))
                            .foregroundStyle(isActive ? Color.accentColor : .primary)
                            .truncationMode(.middle)
                        Spacer(minLength: 0)
                        Text(sample.sourceFormat)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                            .fixedSize()
                    }
                    let peak = "峰值 \(sample.lumActualMax.formatted())"
                    let exposure = sample.exposureMs == nil ? "" : " · \(sample.formattedExposure)"
                    Text(peak + exposure)
                        .font(.footnote.monospacedDigit())
                        .minimumScaleFactor(0.91)
                        .foregroundStyle(.secondary)
                        .help(peak + exposure)
                }
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isActive ? .isSelected : [])
            .help(sample.url.lastPathComponent)
        }
        .padding(.horizontal, 10)
        .background(Color.accentColor.opacity(isActive ? 0.12 : 0), in: RoundedRectangle(cornerRadius: 12))
        .contextMenu {
            Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([sample.url]) }
            Divider()
            Button("从列表移除", role: .destructive, action: onRemove)
        }
    }
}

// MARK: - Center Canvas
struct CenterWorkspaceView: View {
    @ObservedObject var state: AppState

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Picker("视图", selection: $state.viewMode) {
                    ForEach(WorkspaceViewMode.allCases) { m in Text(m.rawValue).tag(m) }
                }.frame(width: 122)
                Spacer(minLength: 0)
                Picker("显示", selection: $state.displayMode) {
                    ForEach(DisplayMode.allCases) { mode in
                        Text(mode.rawValue).tag(mode)
                            .disabled(mode.requiresBrightfield && !state.canDisplayBrightfield)
                    }
                }
                .frame(width: 265)
                .help(state.canDisplayBrightfield ? "切换显示模式" : "缺少明场时仅可查看发光图或透明层")
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .controlSize(.large)
            .frame(minHeight: 56)
            if state.viewMode == .single {
                SingleViewerPane(state: state)
                HStack(spacing: 10) {
                    Picker("ROI", selection: $state.activeTool) {
                        ForEach(ROIShape.allCases) { tool in Text(tool.rawValue).tag(tool) }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(width: 192)
                    Toggle(
                        "共用",
                        isOn: Binding(
                            get: { state.shareROIAcrossSamples },
                            set: { shared in
                                if shared { state.sharedROI = state.activeROI }
                                state.shareROIAcrossSamples = shared
                            })
                    )
                    .toggleStyle(.checkbox)
                    .help("所有样本共用原图坐标中的同一个 ROI")
                    Button {
                        state.setActiveROI(nil)
                    } label: {
                        Label("清除 ROI", systemImage: "eraser")
                    }.disabled(state.activeROI == nil).help("清除 ROI")
                    Divider().frame(height: 16)
                    Button {
                        state.zoomScale = max(0.5, state.zoomScale - 0.25)
                    } label: {
                        Label("缩小", systemImage: "minus.magnifyingglass")
                    }.disabled(state.zoomScale <= 0.5)
                    Button("\(Int(state.zoomScale * 100))%") { state.zoomScale = 1 }
                        .monospacedDigit().frame(width: 44).help("适应窗口")
                    Button {
                        state.zoomScale = min(4, state.zoomScale + 0.25)
                    } label: {
                        Label("放大", systemImage: "plus.magnifyingglass")
                    }.disabled(state.zoomScale >= 4)
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .controlSize(.small)
                .padding(.horizontal, 14).padding(.vertical, 8)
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
            BrandHeader(subtitle: "查看发光信号与明场叠图，调整色标并测量 ROI。")
            VStack(spacing: 12) {
                HStack(spacing: 12) {
                    CapsuleAction("打开文件…", systemImage: "doc.badge.plus", primary: true) {
                        state.presentOpenPanel()
                    }
                    CapsuleAction("打开文件夹…", systemImage: "folder") {
                        state.presentOpenPanel(foldersOnly: true)
                    }
                }
                .controlSize(.large)
                Text(state.statusBanner ?? "也可拖入 BLT2、16 位 TIFF 或实验文件夹")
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

    var body: some View {
        HStack(spacing: 0) {
            GeometryReader { geo in
                ZStack {
                    if state.displayMode == .cutout {
                        CheckerboardBackground()
                    } else {
                        Color(white: state.settings.colorbarTheme == .black ? 0.06 : 0.96)
                    }

                    if let cgImg = state.activeCGImage, let sample = state.activeSample {
                        let crop = state.settings.cropPixelRect(width: sample.width, height: sample.height)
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
                                Image(decorative: cgImg, scale: 1.0)
                                    .resizable()
                                    .interpolation(.high)
                                    .frame(width: displaySize.width, height: displaySize.height)
                                    .overlay {
                                        if let roi = state.activeROI {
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
                                        switch phase {
                                        case .active(let loc):
                                            let nx = min(max(loc.x / max(displaySize.width, 1), 0), 0.9999)
                                            let ny = min(max(loc.y / max(displaySize.height, 1), 0), 0.9999)
                                            let px = min(sample.width - 1, crop.x0 + Int(nx * Double(crop.w)))
                                            let py = min(sample.height - 1, crop.y0 + Int(ny * Double(crop.h)))
                                            let val = sample.luminescence[py * sample.width + px]
                                            state.hoverCoord = (px, py, val)
                                        case .ended:
                                            state.hoverCoord = nil
                                        }
                                    }
                                    .gesture(
                                        DragGesture(minimumDistance: 2)
                                            .onChanged { value in
                                                guard state.activeTool != .none else { return }
                                                let sx = min(
                                                    max(value.startLocation.x / max(displaySize.width, 1), 0), 1)
                                                let sy = min(
                                                    max(value.startLocation.y / max(displaySize.height, 1), 0), 1)
                                                let cx = min(max(value.location.x / max(displaySize.width, 1), 0), 1)
                                                let cy = min(max(value.location.y / max(displaySize.height, 1), 0), 1)
                                                // Convert directly into original full-image pixel coordinates
                                                let px0 = Double(crop.x0) + min(sx, cx) * Double(crop.w)
                                                let py0 = Double(crop.y0) + min(sy, cy) * Double(crop.h)
                                                let pw = abs(cx - sx) * Double(crop.w)
                                                let ph = abs(cy - sy) * Double(crop.h)
                                                state.setActiveROI(
                                                    ROIRegion(
                                                        shape: state.activeTool,
                                                        pixelRect: CGRect(x: px0, y: py0, width: pw, height: ph)
                                                    ))
                                            }
                                    )
                            }
                            .frame(minWidth: viewport.width, minHeight: viewport.height)
                        }
                        .padding(inset)
                    }
                }
                .frame(width: geo.size.width, height: geo.size.height)
            }
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            PreviewScale(state: state)
        }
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

    var body: some View {
        if state.settings.showColorbarInPreview, let image = state.colorbarCGImage {
            let black = state.settings.colorbarTheme == .black
            VStack(spacing: 6) {
                if state.viewMode == .grid {
                    Text("全组统一标尺").font(.footnote.weight(.semibold))
                        .foregroundStyle(black ? .white : .black)
                }
                Image(decorative: image, scale: 1.0)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: 100, maxHeight: .infinity)
            }
            .frame(width: 100)
            .padding(.vertical, 12)
            .background(black ? Color.black : Color.white, in: RoundedRectangle(cornerRadius: 20))
            .padding(.leading, 8)
        }
    }
}

struct GridViewerPane: View {
    @ObservedObject var state: AppState

    var body: some View {
        let targets = state.selectedSamples
        let cols = Array(
            repeating: GridItem(.flexible(), spacing: 10), count: max(1, min(targets.count, state.settings.gridColumns))
        )

        HStack(spacing: 0) {
            if targets.isEmpty {
                VStack {
                    Text("请在左侧勾选至少 1 只小鼠进入多鼠拼图视图")
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVGrid(columns: cols, spacing: 12) {
                        ForEach(targets) { sample in
                            VStack(spacing: 4) {
                                if state.settings.showSampleTitleInGrid {
                                    Text(sample.displayName)
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(state.settings.colorbarTheme == .black ? .white : .black)
                                        .lineLimit(1)
                                }
                                if let img = state.gridImages[sample.id] {
                                    Image(decorative: img, scale: 1.0)
                                        .resizable()
                                        .aspectRatio(contentMode: .fit)
                                        .background {
                                            if state.displayMode == .cutout { CheckerboardBackground() }
                                        }
                                        .padding(3)
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 6)
                                                .strokeBorder(
                                                    state.activeSample?.id == sample.id
                                                        ? Color.accentColor : Color.clear, lineWidth: 2)
                                        )
                                } else {
                                    Rectangle()
                                        .fill(Color.gray.opacity(0.2))
                                        .aspectRatio(1.2, contentMode: .fit)
                                }
                            }
                            .onTapGesture(count: 2) {
                                state.activeSampleID = sample.id
                                state.viewMode = .single
                            }
                            .onTapGesture { state.activeSampleID = sample.id }
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(12)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(state.settings.colorbarTheme == .black ? Color(white: 0.06) : Color(white: 0.96))
                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            }
            PreviewScale(state: state)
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
                    Text("就绪").foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                if state.hasMixedExposuresInSelection && state.selectedSamples.count > 1 {
                    warning(state.selectedSamples.contains { $0.exposureMs == nil } ? "曝光信息不全" : "曝光时长不一")
                        .help("已选样本的曝光时间不同或信息不全。比较原始计数时请结合曝光时间解读。")
                }
                if state.settings.useUnifiedScale && state.isClipped {
                    warning("超出上限")
                        .help("有像素超出显示上限，原始计数保持不变。")
                }
                if let hover = state.hoverCoord {
                    Text("(\(hover.x), \(hover.y)) Raw: \(hover.raw)")
                        .fixedSize()
                        .layoutPriority(1)
                }
            }
            if state.viewMode == .single, let stats = state.activeROIStats {
                HStack(spacing: 8) {
                    let totals = String(format: "总计 %.0f · 超阈值和 %.0f", stats.totalCounts, stats.netTotalAboveMin)
                    let detail = String(format: "均值 %.1f · 峰值 %d · %d px", stats.mean, stats.maxVal, stats.pixelCount)
                    ViewThatFits(in: .horizontal) {
                        Text(totals + " · " + detail).fixedSize()
                        VStack(alignment: .leading, spacing: 2) {
                            Text(totals)
                            Text(detail)
                        }
                        .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                    Menu("复制当前") {
                        Button("复制当前样本 ROI") { state.copyROICSVToClipboard() }
                        Button("复制勾选样本 ROI（\(state.selectedSampleIDs.count)）") {
                            state.copyROICSVToClipboard(selected: true)
                        }
                        .disabled(state.selectedSampleIDs.isEmpty)
                    } primaryAction: {
                        state.copyROICSVToClipboard()
                    }
                    .controlSize(.small)
                    .fixedSize()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .workspaceSurface()
            }
            if let banner = state.statusBanner {
                Text(banner)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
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

    @State private var tab = 0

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
            Picker("检查器", selection: $tab) {
                Text("标尺与配色").tag(0)
                Text("裁切与导出").tag(1)
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .controlSize(.large)
            .frame(minHeight: 56)
            ScrollView {
                VStack(spacing: 16) {
                    if tab == 0 {
                        rangeCard
                        paletteCard
                        overlayCard
                    } else {
                        cropCard
                        scaleStyleCard
                        exportCard
                    }
                }
                .font(.callout)
                .padding(.horizontal, 12)
                .padding(.bottom, 12)
            }
            .id(tab)
        }
        .background(.background)
    }

    private var rangeCard: some View {
        WorkspaceCard("发光范围") {
            SwitchRow("全组统一标尺", isOn: $state.settings.useUnifiedScale)
                .disabled(state.viewMode == .grid)
            SwitchRow("对数标尺 (Log₁₀)", isOn: $state.settings.useLogScale)
                .onChange(of: state.settings.useLogScale) { _, log in
                    if log { state.settings.scaleMin = max(1, state.settings.scaleMin) }
                    state.settings.sanitize()
                }

            VStack(spacing: 8) {
                limitRow("下限", value: safeMinBinding, range: 0...65534, step: 10)
                limitRow("上限", value: safeMaxBinding, range: 1...65535, step: 50)
            }
            .disabled(!state.settings.useUnifiedScale)

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                CapsuleAction("700 – 组峰值") {
                    state.applyPreset(minVal: 700, maxVal: state.selectedGroupMaxRaw)
                }
                CapsuleAction("700 – 10,000") { state.applyPreset(minVal: 700, maxVal: 10000) }
                CapsuleAction("700 – 15,000") { state.applyPreset(minVal: 700, maxVal: 15000) }
                CapsuleAction("700 – 25,000") { state.applyPreset(minVal: 700, maxVal: 25000) }
            }
            .monospacedDigit()
            if !state.settings.useUnifiedScale, let sample = state.activeSample {
                let range = state.settings.effectiveRange(for: sample)
                Text("当前样本范围  \(Int(range.0)) – \(Int(range.1))")
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func limitRow(_ name: String, value: Binding<Double>, range: ClosedRange<Double>, step: Double) -> some View {
        HStack(spacing: 10) {
            Text(name)
            TextField(name, value: value, format: .number)
                .textFieldStyle(.roundedBorder)
                .monospacedDigit()
                .frame(width: 76)
            // Snap only slider edits. A native tick at each of 6,554 stops obscures the track.
            Slider(value: Binding(
                get: { value.wrappedValue },
                set: { raw in
                    let steps = ((raw - range.lowerBound) / step).rounded()
                    value.wrappedValue = min(range.upperBound, range.lowerBound + steps * step)
                }
            ), in: range)
            .accessibilityLabel(name)
        }
    }

    private var paletteCard: some View {
        WorkspaceCard("伪彩") {
            VStack(spacing: 2) {
                ForEach(FluorescenceColormap.allCases) { map in
                    let selected = state.settings.colormap == map
                    Button {
                        state.settings.colormap = map
                    } label: {
                        HStack(spacing: 10) {
                            Capsule()
                                .fill(map.swiftUIGradient)
                                .frame(width: 78, height: 12)
                                .overlay(Capsule().strokeBorder(.primary.opacity(0.15), lineWidth: 0.5))
                            Text(map.rawValue).lineLimit(1)
                            Spacer(minLength: 0)
                            if selected {
                                Image(systemName: "checkmark")
                                    .font(.callout.bold())
                                    .foregroundStyle(Color.accentColor)
                            }
                        }
                        .padding(.horizontal, 8)
                        .frame(minHeight: 28)
                        .background(Color.accentColor.opacity(selected ? 0.12 : 0), in: RoundedRectangle(cornerRadius: 9))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            .padding(.horizontal, -6)
        }
    }

    private var overlayCard: some View {
        WorkspaceCard("叠加与明场") {
            SwitchRow("隐藏不高于下限的信号", isOn: Binding(
                get: { state.settings.displayMode == .cutout || state.settings.transparentBelowMin },
                set: { state.settings.transparentBelowMin = $0 }
            ))
            .disabled(state.settings.displayMode == .cutout)

            adjustment("不透明度", value: $state.settings.lumOpacity, range: 0.1...1, percentage: true)
            adjustment("边缘柔化", value: $state.settings.softEdgeFeather, range: 0...0.25, percentage: true)
            Divider()
            SwitchRow("明场自动窗口", isOn: $state.settings.bfAutoLevel)
            adjustment("明场亮度", value: $state.settings.bfBrightness, range: -0.4...0.4)
            adjustment("明场对比", value: $state.settings.bfContrast, range: 0.5...2.5)
        }
    }

    private func adjustment(
        _ name: String, value: Binding<Double>, range: ClosedRange<Double>, percentage: Bool = false
    ) -> some View {
        HStack {
            Text(name).frame(width: 56, alignment: .leading)
            Slider(value: value, in: range).accessibilityLabel(name)
            if percentage {
                Text(value.wrappedValue, format: .percent.precision(.fractionLength(0)))
                    .monospacedDigit()
                    .frame(width: 40, alignment: .trailing)
            }
        }
    }

    private var cropCard: some View {
        WorkspaceCard("裁切") {
            HStack {
                CapsuleAction("居中裁黑边") { state.applyCenterCropPreset() }
                CapsuleAction("重置裁切") { state.resetCrop() }
            }
            HStack {
                Text("左 / 右")
                Slider(value: $state.settings.cropLeft, in: 0...0.40).accessibilityLabel("左侧裁切")
                Slider(value: $state.settings.cropRight, in: 0...0.40).accessibilityLabel("右侧裁切")
            }
            HStack {
                Text("上 / 下")
                Slider(value: $state.settings.cropTop, in: 0...0.40).accessibilityLabel("上方裁切")
                Slider(value: $state.settings.cropBottom, in: 0...0.40).accessibilityLabel("下方裁切")
            }
        }
    }

    private var scaleStyleCard: some View {
        WorkspaceCard("标尺与拼图") {
            Picker("标尺底色", selection: $state.settings.colorbarTheme) {
                ForEach(ColorbarTheme.allCases) { theme in Text(theme.rawValue).tag(theme) }
            }
            HStack {
                Text("单位标签")
                TextField("Counts", text: $state.settings.colorbarUnit)
                    .textFieldStyle(.roundedBorder)
            }
            .help("仅修改标注，不改变原始计数或换算单位。")

            SwitchRow("科学计数法刻度 (1.5×10⁴)", isOn: $state.settings.scientificNotation)
            SwitchRow("右侧预览标尺", isOn: $state.settings.showColorbarInPreview)
            SwitchRow("拼图显示样本名", isOn: $state.settings.showSampleTitleInGrid)
            Stepper("拼图列数  \(state.settings.gridColumns) 列", value: $state.settings.gridColumns, in: 1...10)
        }
    }

    private var exportCard: some View {
        WorkspaceCard("导出 · 300 DPI") {
            VStack(spacing: 8) {
                HStack {
                    CapsuleAction("导出当前图") { state.exportCurrentImage(includeColorbar: false) }
                    CapsuleAction("当前图＋标尺") { state.exportCurrentImage(includeColorbar: true) }
                        .disabled(state.currentImageSettings.displayMode == .brightfield)
                }
                .help("当前样本：\(state.activeSample?.displayName ?? "—") · \(state.currentImageSettings.displayMode.rawValue)")
                HStack {
                    CapsuleAction("独立标尺 PNG") { state.exportStandaloneColorbar() }
                        .disabled(state.displayMode == .brightfield)
                    CapsuleAction("16-bit 原始 TIFF") { state.exportCurrentRaw16TIFF() }
                }
            }
            .disabled(state.activeSample == nil)
            CapsuleAction("导出拼图 PNG（\(state.selectedSamples.count) 个样本）") {
                state.exportFigureGridNow()
            }
            .disabled(state.selectedSamples.isEmpty || !state.settings.useUnifiedScale ||
                (state.displayMode.requiresBrightfield && !state.selectionHasBrightfield))
            if state.displayMode.requiresBrightfield && !state.selectedSampleIDs.isEmpty && !state.selectionHasBrightfield {
                Text("勾选的样本中有缺少明场的图像，请切换到发光图或透明层再导出拼图。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            CapsuleAction("批量导出已选样本…", systemImage: "square.and.arrow.up", primary: true) {
                state.showBatchOptions()
            }
            .controlSize(.large)
            .disabled(state.selectedSamples.isEmpty)
        }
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
                .tint(.green)
        }
    }
}

struct BatchExportSheet: View {
    @ObservedObject var state: AppState

    var body: some View {
        let count = state.selectedSamples.count
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("批量导出").font(.title2.bold())
                Spacer()
                Text("已选 \(count) 个样本").foregroundStyle(.secondary)
            }

            SwitchRow(
                "全组统一标尺导出（\(Int(state.settings.scaleMin))–\(Int(state.settings.scaleMax))）",
                isOn: Binding(get: { state.batchOptions.forceUnifiedScale }, set: { state.configureBatch(unified: $0) })
            )
            .font(.callout.weight(.medium))

            if !state.batchOptions.forceUnifiedScale {
                Label("各样本使用独立标尺，已关闭拼图和共用标尺导出。", systemImage: "info.circle")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if !state.selectionHasBrightfield {
                Label("所选样本缺少明场，无法批量导出叠图。可单独导出发光拼图。", systemImage: "info.circle")
                    .font(.callout).foregroundStyle(.secondary)
            }

            WorkspaceCard("导出内容") {
                Toggle("每只小鼠明场叠加图 (*_overlay.png)", isOn: $state.batchOptions.exportOverlay)
                    .disabled(!state.selectionHasBrightfield)
                Toggle("每只小鼠带独立标尺叠图 (*_with_scale.png)", isOn: $state.batchOptions.exportOverlayWithScale)
                    .disabled(!state.selectionHasBrightfield)
                Toggle("透明发光层 (*_cutout.png)", isOn: $state.batchOptions.exportCutout)
                Toggle("统一标尺明场叠加拼图 (00_Figure_Grid.png)", isOn: $state.batchOptions.exportGrid)
                    .disabled(!state.batchOptions.forceUnifiedScale || !state.selectionHasBrightfield)
                Toggle("独立 300 DPI 高清标尺条 (00_Colorbar.png)", isOn: $state.batchOptions.exportColorbar)
                    .disabled(!state.batchOptions.forceUnifiedScale)
                Toggle("标尺与 ROI 定量元数据表 (00_Scale_Metadata.csv)", isOn: $state.batchOptions.exportMetadataCSV)
                Toggle("16-bit 发光 TIFF 和 BLT2 原始明场 TIFF (*_raw16.tif)", isOn: $state.batchOptions.exportRaw16TIFF)
            }

            HStack {
                Spacer()
                Button("取消") {
                    state.showBatchExportSheet = false
                }
                .keyboardShortcut(.cancelAction)
                Button("选择目录并开始导出…") {
                    state.runBatchExport()
                }
                .buttonStyle(.borderedProminent)
                .disabled(count == 0 || !state.batchOptions.hasOutput)
            }
            .buttonBorderShape(.capsule)
            .controlSize(.large)
        }
        .padding(24)
        .frame(width: 470)
        .background(.background)
    }
}

struct CheckerboardBackground: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let light = Color(white: scheme == .dark ? 0.30 : 0.92)
        let dark = Color(white: scheme == .dark ? 0.22 : 0.80)
        Canvas { ctx, size in
            let sq: CGFloat = 12
            let cols = Int(ceil(size.width / sq))
            let rows = Int(ceil(size.height / sq))
            for r in 0..<rows {
                for c in 0..<cols {
                    let isLight = (r + c).isMultiple(of: 2)
                    ctx.fill(
                        Path(CGRect(x: CGFloat(c) * sq, y: CGFloat(r) * sq, width: sq, height: sq)),
                        with: .color(isLight ? light : dark)
                    )
                }
            }
        }
    }
}
