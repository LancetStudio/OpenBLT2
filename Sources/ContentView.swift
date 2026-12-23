import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @ObservedObject var state: AppState
    @State private var isDropTargeted = false

    @State private var inspectorVisible = true
    @State private var visibility = NavigationSplitViewVisibility.all

    var body: some View {
        Group {
            if state.samples.isEmpty {
                EmptyCanvasView(state: state)
            } else {
                NavigationSplitView(columnVisibility: $visibility) {
                    SidebarView(state: state)
                        .navigationSplitViewColumnWidth(min: 190, ideal: 228, max: 310)
                } detail: {
                    CenterWorkspaceView(state: state)
                        .frame(minWidth: 475)
                        .navigationTitle(state.viewMode == .grid ? "拼图" : state.activeSample?.displayName ?? "OpenBLT2")
                        .navigationSubtitle("已选 \(state.selectedSamples.count) / \(state.samples.count)")
                        .inspector(isPresented: $inspectorVisible) {
                            InspectorView(state: state)
                                .inspectorColumnWidth(min: 300, ideal: 316, max: 400)
                        }
                        .toolbar(id: "Workspace") {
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
                .navigationSplitViewStyle(.balanced)
            }
        }
        .frame(minWidth: 1000, minHeight: 600)
        .background(Color(nsColor: .windowBackgroundColor))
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
        .onChange(of: state.settings.pixelKey) { _, _ in
            state.scheduleSingleRender(debounceMs: 12)
            state.scheduleGridRender(debounceMs: 45)
        }
        .onChange(of: state.settings.colorbarKey) { _, _ in
            state.scheduleColorbarRender()
        }
        .onChange(of: state.settings.displayMode) { _, _ in state.scheduleColorbarRender() }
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

private struct CompactAction: ButtonStyle {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        let ink = scheme == .dark ? Color.white : Color.black
        configuration.label
            .font(.callout)
            .foregroundStyle(ink.opacity(enabled ? 0.92 : 0.45))
            .frame(maxWidth: .infinity, minHeight: 24)
            .background(ink.opacity(configuration.isPressed ? 0.20 : 0.08), in: Capsule())
            .contentShape(Capsule())
    }
}

private struct WorkspaceHUD: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) var solid
    @Environment(\.colorSchemeContrast) var contrast
    func body(content: Content) -> some View {
        content
            .background(.thickMaterial, in: Capsule())
            .background(Color(nsColor: .windowBackgroundColor).opacity(solid ? 1 : 0.86), in: Capsule())
            .overlay(Capsule().strokeBorder(Color.primary.opacity(contrast == .increased ? 0.40 : 0.14)))
            .shadow(color: .black.opacity(0.12), radius: 8, y: 3)
    }
}

extension View {
    fileprivate func workspaceHUD() -> some View { modifier(WorkspaceHUD()) }
}

private struct WorkspaceCard<Content: View>: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) var contrast
    let title: String
    @ViewBuilder let content: Content
    init(_ title: String = "", @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        VStack(alignment: .leading, spacing: 8) {
            if !title.isEmpty { Text(title).font(.headline) }
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .foregroundStyle(scheme == .dark ? Color(white: 0.95) : Color(white: 0.10))
        .background(scheme == .dark ? Color(white: 0.185) : Color(white: 0.978), in: shape)
        .overlay(shape.strokeBorder(.primary.opacity(contrast == .increased ? 0.30 : 0.11)))
    }
}

// MARK: - Left Sidebar
struct SidebarView: View {
    @Environment(\.colorScheme) private var scheme
    @ObservedObject var state: AppState

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("样本列表")
                    .foregroundStyle(scheme == .dark ? Color.white : Color.black)
                    .font(.headline)
                Spacer()
                Button {
                    state.presentOpenPanel()
                } label: {
                    Image(systemName: "plus.circle.fill")
                        .font(.title3)
                }
                .buttonStyle(.borderless)
                .help("打开 .blt2 文件、16-bit -raw.tif 或实验文件夹 (⌘O)")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)

            if !state.samples.isEmpty {
                HStack(spacing: 8) {
                    Button(state.selectedSampleIDs.count == state.samples.count ? "取消全选" : "全选") {
                        state.toggleSelectAll()
                    }
                    .controlSize(.small)
                    Text("已选 \(state.selectedSampleIDs.count)/\(state.samples.count)")
                        .font(.caption)
                        .foregroundStyle(scheme == .dark ? Color(white: 0.80) : Color(white: 0.32))
                    Spacer()
                    Button("清空") {
                        state.clearAllSamples()
                    }
                    .controlSize(.small)
                    .foregroundStyle(.red)
                }
                .buttonStyle(CompactAction())
                .padding(.horizontal, 12)
                .padding(.bottom, 8)
            }

            Divider()

            Group {
                List {
                    ForEach(state.samples) { sample in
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
                            onSelect: {
                                state.activeSampleID = sample.id
                            },
                            onRemove: {
                                state.removeSample(sample.id)
                            }
                        )
                    }
                }
                .listStyle(.sidebar)
            }
        }

    }
}

struct SampleRow: View {
    @Environment(\.colorScheme) private var scheme
    let sample: BLT2Sample
    let isActive: Bool
    let isChecked: Bool
    let onToggleCheck: () -> Void
    let onSelect: () -> Void
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Button(action: onToggleCheck) {
                Image(systemName: isChecked ? "checkmark.square.fill" : "square")
                    .foregroundStyle(isChecked ? Color.accentColor : .secondary)
            }
            .buttonStyle(.plain)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(sample.displayName)
                        .foregroundStyle(scheme == .dark ? Color.white : Color.black)
                        .font(.system(size: 12.5, weight: isActive ? .semibold : .regular))
                        .lineLimit(1)
                    Spacer()
                    Text(sample.sourceFormat)
                        .font(.system(size: 9.5, weight: .medium))
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(
                            sample.sourceFormat == "BLT2" ? Color.blue.opacity(0.15) : Color.green.opacity(0.15)
                        )
                        .foregroundStyle(scheme == .dark ? Color(white: 0.92) : Color(white: 0.20))
                        .clipShape(RoundedRectangle(cornerRadius: 3))
                }
                HStack(spacing: 6) {
                    Text("峰值 \(sample.lumActualMax)")
                        .font(.caption2)
                        .foregroundStyle(scheme == .dark ? Color(white: 0.78) : Color(white: 0.34))
                    if sample.exposureMs != nil {
                        Text("· \(sample.formattedExposure)")
                            .font(.caption2)
                            .foregroundStyle(scheme == .dark ? Color(white: 0.78) : Color(white: 0.34))
                    }
                }
            }
            .contentShape(Rectangle())
            .onTapGesture(perform: onSelect)
        }
        .padding(.vertical, 3)
        .padding(.horizontal, 4)
        .background(isActive ? Color.accentColor.opacity(0.15) : Color.clear)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .contextMenu {
            Button("在访达中显示") {
                NSWorkspace.shared.activateFileViewerSelecting([sample.url])
            }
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
                Picker("显示", selection: $state.settings.displayMode) {
                    ForEach(DisplayMode.allCases) { mode in Text(mode.rawValue).tag(mode) }
                }.frame(width: 265)
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            Divider()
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
            Divider()
            StatusFooterView(state: state)
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

struct EmptyCanvasView: View {
    @ObservedObject var state: AppState
    var body: some View {
        WorkspaceCard {
            VStack(spacing: 18) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable().interpolation(.high).frame(width: 84, height: 84)
                    .accessibilityHidden(true)
                VStack(spacing: 6) {
                    Text("OpenBLT2").font(.title2.bold())
                    Text("拖入活体成像文件或实验文件夹，查看发光信号与明场叠图。")
                        .font(.callout).foregroundStyle(.secondary)
                }
                HStack(spacing: 10) {
                    Button {
                        state.presentOpenPanel()
                    } label: {
                        Label("打开文件…", systemImage: "doc.badge.plus").frame(maxWidth: .infinity)
                    }.buttonStyle(.borderedProminent)
                    Button {
                        state.presentOpenPanel(foldersOnly: true)
                    } label: {
                        Label("打开文件夹…", systemImage: "folder").frame(maxWidth: .infinity)
                    }.buttonStyle(.bordered)
                }
                .buttonBorderShape(.capsule).controlSize(.large).frame(maxWidth: 420)
                HStack {
                    ForEach([".blt2", "16-bit TIFF"], id: \.self) { type in
                        Text(type).font(.caption.monospaced()).foregroundStyle(.secondary)
                            .padding(.horizontal, 10).padding(.vertical, 4)
                            .background(.primary.opacity(0.06), in: Capsule())
                    }
                }
            }
            .padding(16).frame(maxWidth: .infinity)
        }.frame(maxWidth: 620).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct SingleViewerPane: View {
    @ObservedObject var state: AppState

    var body: some View {
        HStack(spacing: 0) {
            GeometryReader { geo in
                ZStack {
                    if state.settings.displayMode == .cutout {
                        CheckerboardBackground()
                    } else {
                        Color(white: state.settings.colorbarTheme == .white ? 0.94 : 0.08)
                    }

                    if let cgImg = state.activeCGImage, let sample = state.activeSample {
                        let crop = state.settings.cropPixelRect(width: sample.width, height: sample.height)
                        let fitSize = aspectFitSize(
                            imgW: CGFloat(cgImg.width),
                            imgH: CGFloat(cgImg.height),
                            container: CGSize(
                                width: max(geo.size.width - 24, 100), height: max(geo.size.height - 24, 100))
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
                            .frame(
                                minWidth: geo.size.width,
                                minHeight: geo.size.height
                            )
                        }
                    }
                }
                .frame(width: geo.size.width, height: geo.size.height)
            }

            if state.settings.showColorbarInPreview, let barImg = state.colorbarCGImage {
                Divider()
                VStack {
                    Image(decorative: barImg, scale: 1.0)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(maxWidth: 100, maxHeight: .infinity)
                        .padding(8)
                }
                .frame(width: 116)
                .background(state.settings.colorbarTheme == .black ? Color(white: 0.05) : Color.white)
            }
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
        ZStack {
            if roi.shape == .ellipse {
                Ellipse()
                    .stroke(Color.yellow, style: StrokeStyle(lineWidth: 2, dash: [5, 3]))
                    .background(Ellipse().fill(Color.yellow.opacity(0.10)))
                    .frame(width: max(r.width, 1), height: max(r.height, 1))
                    .position(x: r.midX, y: r.midY)
            } else {
                Rectangle()
                    .stroke(Color.yellow, style: StrokeStyle(lineWidth: 2, dash: [5, 3]))
                    .background(Rectangle().fill(Color.yellow.opacity(0.10)))
                    .frame(width: max(r.width, 1), height: max(r.height, 1))
                    .position(x: r.midX, y: r.midY)
            }
        }
        .allowsHitTesting(false)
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
                                        .clipShape(RoundedRectangle(cornerRadius: 4))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 4)
                                                .stroke(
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
                    .padding(10)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(state.settings.colorbarTheme == .black ? Color(white: 0.06) : Color(white: 0.96))
            }

            if state.settings.showColorbarInPreview, let barImg = state.colorbarCGImage {
                Divider()
                VStack {
                    Text("全组统一标尺")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(state.settings.colorbarTheme == .black ? .white : .black)
                        .padding(.top, 8)
                    Image(decorative: barImg, scale: 1.0)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(maxWidth: 100, maxHeight: .infinity)
                        .padding(.horizontal, 6)
                        .padding(.bottom, 8)
                }
                .frame(width: 116)
                .background(state.settings.colorbarTheme == .black ? Color(white: 0.05) : Color.white)
            }
        }
    }
}

struct StatusFooterView: View {
    @ObservedObject var state: AppState

    var body: some View {
        VStack(spacing: 4) {
            HStack(spacing: 8) {
                if let sample = state.activeSample {
                    Text(sample.metadataSummary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .help(sample.metadataSummary)
                } else {
                    Text("就绪")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if state.hasMixedExposuresInSelection && state.selectedSamples.count > 1 {
                    Text(state.selectedSamples.contains { $0.exposureMs == nil } ? "曝光信息不全" : "曝光时长不一")
                        .font(.caption2)
                        .fixedSize()
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Color.orange.opacity(0.18))
                        .foregroundStyle(.orange)
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                        .help("当前勾选小鼠的自动曝光时间不同，原始 Counts 受曝光时长影响，比较绝对强度时请注意结合曝光时间解读。")
                }

                if state.settings.useUnifiedScale && state.isClipped {
                    Text("超出上限").font(.caption2).foregroundStyle(.orange).fixedSize()
                        .help("有像素超出显示上限，原始计数保持不变。")
                }
                Spacer()

                if let hover = state.hoverCoord {
                    Text("(\(hover.x), \(hover.y)) Raw: \(hover.raw)")
                        .font(.caption.monospacedDigit())
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.accentColor.opacity(0.12))
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                }

            }
            if state.viewMode == .single, let stats = state.activeROIStats {
                HStack(spacing: 8) {
                    Text(
                        String(
                            format: "总计 %.0f · 超阈值和 %.0f · 均值 %.1f · 峰值 %d · %d px",
                            stats.totalCounts, stats.netTotalAboveMin, stats.mean, stats.maxVal, stats.pixelCount)
                    )
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.primary)
                    Button("复制表格") {
                        state.copyROICSVToClipboard()
                    }
                    .controlSize(.mini)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 2)
                .background(Color.yellow.opacity(0.18))
                .clipShape(RoundedRectangle(cornerRadius: 4))
            } else if let banner = state.statusBanner {
                Text(banner)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Color(NSColor.windowBackgroundColor))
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
            }.labelsHidden().pickerStyle(.segmented).padding(12)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if tab == 0 {
                        WorkspaceCard("发光范围") {
                            VStack(alignment: .leading, spacing: 8) {
                                Toggle("全组统一标尺", isOn: $state.settings.useUnifiedScale)
                                    .disabled(state.viewMode == .grid)
                                    .font(.callout.weight(.medium))

                                Toggle("对数标尺 (Log10)", isOn: $state.settings.useLogScale)
                                    .font(.caption)
                                    .onChange(of: state.settings.useLogScale) { _, log in
                                        if log { state.settings.scaleMin = max(1, state.settings.scaleMin) }
                                        state.settings.sanitize()
                                    }

                                HStack {
                                    Text("下限 Min")
                                        .font(.caption)
                                        .frame(width: 58, alignment: .leading)
                                    TextField("Min", value: safeMinBinding, format: .number)
                                        .textFieldStyle(.roundedBorder)
                                        .frame(width: 78)
                                    Slider(value: safeMinBinding, in: 0...65534, step: 10)
                                }
                                .disabled(!state.settings.useUnifiedScale)

                                HStack {
                                    Text("上限 Max")
                                        .font(.caption)
                                        .frame(width: 58, alignment: .leading)
                                    TextField("Max", value: safeMaxBinding, format: .number)
                                        .textFieldStyle(.roundedBorder)
                                        .frame(width: 78)
                                    Slider(value: safeMaxBinding, in: 1...65535, step: 50)
                                }
                                .disabled(!state.settings.useUnifiedScale)

                                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 6) {
                                    Button("700 – 组峰值") {
                                        state.applyPreset(minVal: 700, maxVal: state.selectedGroupMaxRaw)
                                    }
                                    Button("700 – 10,000") {
                                        state.applyPreset(minVal: 700, maxVal: 10000)
                                    }
                                    Button("700 – 15,000") {
                                        state.applyPreset(minVal: 700, maxVal: 15000)
                                    }
                                    Button("700 – 25,000") {
                                        state.applyPreset(minVal: 700, maxVal: 25000)
                                    }
                                }
                                .buttonStyle(CompactAction())
                                if !state.settings.useUnifiedScale, let sample = state.activeSample {
                                    let range = state.settings.effectiveRange(for: sample)
                                    Text("当前样本范围  \(Int(range.0)) – \(Int(range.1))").font(.caption).foregroundStyle(
                                        .secondary)
                                }
                            }
                            .padding(.vertical, 4)
                        }

                        WorkspaceCard("伪彩与叠加") {
                            VStack(alignment: .leading, spacing: 8) {
                                ForEach(FluorescenceColormap.allCases) { cmap in
                                    Button {
                                        state.settings.colormap = cmap
                                    } label: {
                                        HStack(spacing: 8) {
                                            RoundedRectangle(cornerRadius: 3)
                                                .fill(cmap.swiftUIGradient)
                                                .frame(width: 82, height: 14)
                                                .overlay(
                                                    RoundedRectangle(cornerRadius: 3).stroke(
                                                        Color.primary.opacity(0.2), lineWidth: 0.5))
                                            Text(cmap.rawValue)
                                                .font(.caption)
                                            Spacer()
                                            if state.settings.colormap == cmap {
                                                Image(systemName: "checkmark.circle.fill")
                                                    .foregroundStyle(Color.accentColor)
                                                    .font(.caption)
                                            }
                                        }
                                        .padding(.vertical, 2)
                                        .padding(.horizontal, 4)
                                        .background(
                                            state.settings.colormap == cmap
                                                ? Color.accentColor.opacity(0.12) : Color.clear
                                        )
                                        .clipShape(RoundedRectangle(cornerRadius: 5))
                                    }
                                    .buttonStyle(.plain)
                                }

                                Divider()

                                Toggle(
                                    "隐藏不高于下限的信号",
                                    isOn: Binding(
                                        get: {
                                            state.settings.displayMode == .cutout || state.settings.transparentBelowMin
                                        },
                                        set: { state.settings.transparentBelowMin = $0 })
                                )
                                .disabled(state.settings.displayMode == .cutout)
                                .font(.caption)

                                HStack {
                                    Text("不透明度")
                                        .font(.caption)
                                        .frame(width: 66, alignment: .leading)
                                    Slider(value: $state.settings.lumOpacity, in: 0.1...1.0)
                                    Text("\(Int((state.settings.lumOpacity * 100).rounded()))%")
                                        .font(.caption.monospacedDigit())
                                        .frame(width: 36, alignment: .trailing)
                                }

                                HStack {
                                    Text("边缘柔化")
                                        .font(.caption)
                                        .frame(width: 66, alignment: .leading)
                                    Slider(value: $state.settings.softEdgeFeather, in: 0.0...0.25)
                                    Text("\(Int((state.settings.softEdgeFeather * 100).rounded()))%")
                                        .font(.caption.monospacedDigit())
                                        .frame(width: 36, alignment: .trailing)
                                }

                                Divider()

                                Toggle("明场自动窗口", isOn: $state.settings.bfAutoLevel)
                                    .font(.caption)

                                HStack {
                                    Text("明场亮度")
                                        .font(.caption)
                                        .frame(width: 58, alignment: .leading)
                                    Slider(value: $state.settings.bfBrightness, in: -0.4...0.4)
                                }

                                HStack {
                                    Text("明场对比")
                                        .font(.caption)
                                        .frame(width: 58, alignment: .leading)
                                    Slider(value: $state.settings.bfContrast, in: 0.5...2.5)
                                }
                            }
                            .padding(.vertical, 4)
                        }

                    } else {
                        WorkspaceCard("裁切与标尺样式") {
                            VStack(alignment: .leading, spacing: 8) {
                                HStack {
                                    Button("居中裁黑边") { state.applyCenterCropPreset() }
                                    Button("重置裁切") { state.resetCrop() }
                                    Spacer()
                                }
                                .buttonStyle(CompactAction())

                                HStack {
                                    Text("左/右").font(.caption).frame(width: 36, alignment: .leading)
                                    Slider(value: $state.settings.cropLeft, in: 0...0.40)
                                    Slider(value: $state.settings.cropRight, in: 0...0.40)
                                }
                                HStack {
                                    Text("上/下").font(.caption).frame(width: 36, alignment: .leading)
                                    Slider(value: $state.settings.cropTop, in: 0...0.40)
                                    Slider(value: $state.settings.cropBottom, in: 0...0.40)
                                }

                                Divider()

                                Picker("标尺底色", selection: $state.settings.colorbarTheme) {
                                    ForEach(ColorbarTheme.allCases) { t in
                                        Text(t.rawValue).tag(t)
                                    }
                                }
                                .font(.caption)

                                HStack {
                                    Text("单位标签").font(.caption)
                                    TextField("Counts", text: $state.settings.colorbarUnit)
                                        .textFieldStyle(.roundedBorder)
                                        .font(.caption)
                                }.help("仅修改标注，不改变原始计数或换算单位。")

                                Toggle("科学计数法刻度 (1.5×10⁴)", isOn: $state.settings.scientificNotation)
                                    .font(.caption)

                                Toggle("右侧预览标尺", isOn: $state.settings.showColorbarInPreview)
                                    .font(.caption)

                                Toggle("拼图显示样本名", isOn: $state.settings.showSampleTitleInGrid)
                                    .font(.caption)
                                Stepper(
                                    "拼图列数 \(state.settings.gridColumns) 列", value: $state.settings.gridColumns,
                                    in: 1...10
                                )
                                .font(.caption)
                            }
                            .padding(.vertical, 4)
                        }

                        WorkspaceCard("导出 · 300 DPI") {
                            VStack(spacing: 8) {
                                Button {
                                    state.showBatchOptions()
                                } label: {
                                    Label(
                                        "批量导出已选 (\(state.selectedSamples.count) 只)...",
                                        systemImage: "square.and.arrow.up.on.square.fill"
                                    )
                                    .frame(maxWidth: .infinity)
                                }
                                .buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
                                .disabled(state.selectedSamples.isEmpty)

                                HStack(spacing: 6) {
                                    Button("导出当前图") {
                                        state.exportCurrentImage(includeColorbar: false)
                                    }
                                    .frame(maxWidth: .infinity)
                                    Button("当前图+标尺") {
                                        state.exportCurrentImage(includeColorbar: true)
                                    }.disabled(state.settings.displayMode == .brightfield)
                                        .frame(maxWidth: .infinity)
                                }
                                .buttonStyle(CompactAction())
                                .disabled(state.activeSample == nil)

                                HStack(spacing: 6) {
                                    Button("独立标尺 PNG") {
                                        state.exportStandaloneColorbar()
                                    }.disabled(state.settings.displayMode == .brightfield)
                                        .frame(maxWidth: .infinity)
                                    Button("16-bit 原始 TIFF") {
                                        state.exportCurrentRaw16TIFF()
                                    }
                                    .frame(maxWidth: .infinity)
                                }
                                .buttonStyle(CompactAction())
                                .disabled(state.activeSample == nil)

                                Button("直接导出多鼠拼图 PNG (\(state.selectedSamples.count) 只)") {
                                    state.exportFigureGridNow()
                                }
                                .buttonStyle(CompactAction())
                                .frame(maxWidth: .infinity)
                                .disabled(state.selectedSamples.isEmpty || !state.settings.useUnifiedScale)
                            }
                            .padding(.vertical, 4)
                        }
                    }
                }
                .padding(14)
            }.id(tab)
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

struct BatchExportSheet: View {
    @ObservedObject var state: AppState

    var body: some View {
        let count = state.selectedSamples.count
        VStack(alignment: .leading, spacing: 14) {
            Text("批量导出 \(count) 只小鼠")
                .font(.title3.weight(.semibold))

            Toggle(
                "全组统一标尺导出（\(Int(state.settings.scaleMin))–\(Int(state.settings.scaleMax))）",
                isOn: $state.batchOptions.forceUnifiedScale
            )
            .font(.callout.weight(.medium))
            .onChange(of: state.batchOptions.forceUnifiedScale) { _, unified in
                if !unified {
                    state.batchOptions.exportGrid = false
                    state.batchOptions.exportColorbar = false
                    state.batchOptions.exportOverlayWithScale = true
                } else {
                    state.batchOptions.exportGrid = true
                    state.batchOptions.exportColorbar = true
                }
            }

            if !state.batchOptions.forceUnifiedScale {
                Text("当前按各样本独立标尺导出，已自动关闭「多鼠拼图」和「共用标尺」，避免不同标尺混用。")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            VStack(alignment: .leading, spacing: 8) {
                Toggle("每只小鼠明场叠加图 (*_overlay.png)", isOn: $state.batchOptions.exportOverlay)
                Toggle("每只小鼠带独立标尺叠图 (*_with_scale.png)", isOn: $state.batchOptions.exportOverlayWithScale)
                Toggle("透明发光层 (*_cutout.png)", isOn: $state.batchOptions.exportCutout)
                Toggle("统一标尺明场叠加拼图 (00_Figure_Grid.png)", isOn: $state.batchOptions.exportGrid)
                    .disabled(!state.batchOptions.forceUnifiedScale)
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
                Button("选择目录并开始导出...") {
                    state.runBatchExport()
                }
                .buttonStyle(.borderedProminent)
                .disabled(count == 0 || !state.batchOptions.hasOutput)
            }
        }
        .padding(20)
        .frame(width: 470)
    }
}

struct CheckerboardBackground: View {
    var body: some View {
        Canvas { ctx, size in
            let sq: CGFloat = 12
            let cols = Int(ceil(size.width / sq))
            let rows = Int(ceil(size.height / sq))
            for r in 0..<rows {
                for c in 0..<cols {
                    let isLight = (r + c).isMultiple(of: 2)
                    ctx.fill(
                        Path(CGRect(x: CGFloat(c) * sq, y: CGFloat(r) * sq, width: sq, height: sq)),
                        with: .color(isLight ? Color(white: 0.92) : Color(white: 0.80))
                    )
                }
            }
        }
    }
}
