import AppKit
import Foundation
import SwiftUI
import UniformTypeIdentifiers

enum WorkspaceViewMode: String, CaseIterable, Identifiable {
    case single = "单图"
    case grid = "拼图"
    var id: String { rawValue }
}

@MainActor
final class AppState: ObservableObject {
    @Published var samples: [BLT2Sample] = []
    @Published var selectedSampleIDs: Set<UUID> = []
    @Published var activeSampleID: UUID? = nil {
        didSet {
            if activeSampleID != oldValue {
                activeCGImage = nil
                hoverCoord = nil
                singleRenderTask?.cancel()
            }
        }
    }
    @Published var viewMode: WorkspaceViewMode = .single {
        didSet {
            hoverCoord = nil
            if viewMode == .grid { settings.useUnifiedScale = true }
        }
    }
    @Published var settings: RenderSettings = RenderSettings()
    @Published var activeTool: ROIShape = .none
    @Published var roisBySample: [UUID: ROIRegion] = [:]
    @Published var shareROIAcrossSamples: Bool = false
    @Published var sharedROI: ROIRegion? = nil
    @Published var zoomScale: CGFloat = 1.0
    @Published var hoverCoord: (x: Int, y: Int, raw: UInt16)? = nil
    @Published var statusBanner: String? = nil
    @Published var errorMessage: String? = nil
    private var pendingURLs: [URL] = []

    #if OPENBLT2_APPSTORE
    let store = StorePurchases()
    private var launchURLs: [URL] = []

    func accessChanged(_ access: StoreAccess) {
        if access.allowsWork(at: Date()) {
            let urls = launchURLs
            launchURLs.removeAll()
            if !urls.isEmpty { openURLs(urls) }
        } else {
            showBatchExportSheet = false
            pendingURLs.removeAll()
            if access == .revoked || access == .expired { launchURLs.removeAll() }
        }
    }
    #endif

    private var canWork: Bool {
        #if OPENBLT2_APPSTORE
        store.allowsWork()
        #else
        true
        #endif
    }
    @Published var isBusy: Bool = false {
        didSet {
            if !isBusy && !pendingURLs.isEmpty {
                Task { @MainActor in
                    guard !isBusy, !pendingURLs.isEmpty else { return }
                    let next = pendingURLs
                    pendingURLs.removeAll()
                    openURLs(next)
                }
            }
        }
    }
    @Published var busyLabel: String = ""
    @Published var showBatchExportSheet: Bool = false
    @Published var batchOptions: Exporter.BatchExportOptions = Exporter.BatchExportOptions()

    @Published var activeCGImage: CGImage? = nil
    @Published var colorbarCGImage: CGImage? = nil
    @Published var gridImages: [UUID: CGImage] = [:]

    private var singleRenderTask: Task<Void, Never>? = nil
    private var gridRenderTask: Task<Void, Never>? = nil

    var activeSample: BLT2Sample? {
        if let id = activeSampleID, let found = samples.first(where: { $0.id == id }) {
            return found
        }
        return samples.first
    }

    var selectedSamples: [BLT2Sample] {
        samples.filter { selectedSampleIDs.contains($0.id) }
    }

    var activeROI: ROIRegion? {
        if shareROIAcrossSamples {
            return sharedROI
        }
        guard let id = activeSample?.id else { return nil }
        return roisBySample[id]
    }

    func setActiveROI(_ roi: ROIRegion?) {
        if shareROIAcrossSamples {
            sharedROI = roi
        } else if let id = activeSample?.id {
            if let roi = roi {
                roisBySample[id] = roi
            } else {
                roisBySample.removeValue(forKey: id)
            }
        }
    }

    private var roiCache: (UUID, ROIRegion, Double, ROIStats?)?
    var activeROIStats: ROIStats? {
        guard let sample = activeSample, let roi = activeROI else { return nil }
        let lower = settings.effectiveRange(for: sample).0
        if let cached = roiCache, cached.0 == sample.id, cached.1 == roi, cached.2 == lower { return cached.3 }
        let stats = ImageRenderer.computeROIStats(sample: sample, roi: roi, settings: settings)
        roiCache = (sample.id, roi, lower, stats)
        return stats
    }

    var selectedGroupMaxRaw: Double {
        let pool = selectedSamples.isEmpty ? samples : selectedSamples
        let maxVal = pool.map { Double($0.lumActualMax) }.max() ?? 15000.0
        return max(maxVal, 800.0)
    }

    var hasMixedExposuresInSelection: Bool {
        let exps = Set(selectedSamples.compactMap { $0.exposureMs })
        return exps.count > 1 || selectedSamples.contains { $0.exposureMs == nil }
    }

    var isClipped: Bool {
        if viewMode == .grid { return selectedSamples.contains { Double($0.lumActualMax) > settings.scaleMax } }
        return activeSample.map { Double($0.lumActualMax) > settings.scaleMax } ?? false
    }

    func openURLs(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        #if OPENBLT2_APPSTORE
        guard canWork else {
            if store.access == .checking || store.access == .locked { launchURLs.append(contentsOf: urls) }
            return
        }
        #endif
        if isBusy {
            pendingURLs.append(contentsOf: urls)
            return
        }
        let availableBytes = 1_073_741_824 - samples.reduce(0) { $0 + $1.pixelBytes }
        isBusy = true
        busyLabel = "正在解析文件..."

        let existingPaths = Set(samples.map { $0.url.standardizedFileURL.path })
        Task.detached(priority: .userInitiated) {
            let (loaded, errors) = BLT2Parser.discoverAndLoad(urls: urls, availableBytes: availableBytes)
            await MainActor.run {
                self.isBusy = false
                self.busyLabel = ""
                guard self.canWork else { return }
                let fresh = loaded.filter { !existingPaths.contains($0.url.standardizedFileURL.path) }
                if !fresh.isEmpty {
                    let wasEmpty = self.samples.isEmpty
                    let previousMax = self.samples.map { Double($0.lumNativeMax) }.max()
                    let previousMin = self.samples.map { Double($0.lumNativeMin) }.min()
                    self.samples.append(contentsOf: fresh)
                    for s in fresh {
                        self.selectedSampleIDs.insert(s.id)
                    }
                    if wasEmpty, let first = self.samples.first {
                        self.activeSampleID = first.id
                        let natMax = self.samples.map { Double($0.lumNativeMax) }.max() ?? 15000.0
                        self.settings.scaleMin = Double(min(self.samples.map(\.lumNativeMin).min() ?? 0, 65534))
                        self.settings.scaleMax = min(max(natMax, self.settings.scaleMin + 1), 65535)
                        self.settings.sanitize()
                    } else if let firstNew = fresh.first {
                        self.activeSampleID = firstNew.id
                        if self.settings.scaleMin == previousMin, self.settings.scaleMax == previousMax {
                            self.settings.scaleMin = self.samples.map { Double($0.lumNativeMin) }.min() ?? 0
                            self.settings.scaleMax = self.samples.map { Double($0.lumNativeMax) }.max() ?? 65535
                            self.settings.sanitize()
                        }
                    }
                    if errors.isEmpty {
                        self.statusBanner = "已导入 \(fresh.count) 个样本（共 \(self.samples.count) 个）"
                    } else {
                        self.statusBanner = "已导入 \(fresh.count) 个样本，另有 \(errors.count) 个文件跳过/失败"
                        self.errorMessage = "部分文件未导入（共 \(errors.count) 个）：\n" + errors.prefix(5).joined(separator: "\n")
                    }
                    if fresh.contains(where: { $0.sourceFormat == "TIFF" && $0.brightfield == nil }) {
                        self.statusBanner = "未匹配到明场。如需叠图，请同时选择两张 TIFF 或打开所在文件夹。"
                    }
                    self.scheduleSingleRender(debounceMs: 0)
                    self.scheduleColorbarRender()
                    self.scheduleGridRender(debounceMs: 0)
                } else if let existing = loaded.first,
                    let match = self.samples.first(where: {
                        $0.url.standardizedFileURL == existing.url.standardizedFileURL
                    })
                {
                    self.activeSampleID = match.id
                    self.statusBanner = "已定位到列表中的样本"
                } else if !errors.isEmpty {
                    self.errorMessage = errors.prefix(5).joined(separator: "\n")
                } else {
                    self.statusBanner = "未找到新的 .blt2 或 16-bit -raw.tif 文件"
                }
            }
        }
    }

    func presentOpenPanel(foldersOnly: Bool = false) {
        guard canWork else { return }
        let panel = NSOpenPanel()
        panel.title = "选择 .blt2 文件、16-bit -raw.tif 或实验文件夹"
        panel.canChooseFiles = !foldersOnly
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        if !foldersOnly { panel.allowedContentTypes = [UTType(filenameExtension: "blt2") ?? .data, .tiff] }
        if panel.runModal() == .OK {
            openURLs(panel.urls)
        }
    }

    func removeSample(_ id: UUID) {
        if samples.count == 1 && samples.first?.id == id {
            clearAllSamples()
            return
        }
        samples.removeAll { $0.id == id }
        selectedSampleIDs.remove(id)
        roisBySample.removeValue(forKey: id)
        gridImages.removeValue(forKey: id)
        if activeSampleID == id {
            activeSampleID = samples.first?.id
        }
        scheduleSingleRender(debounceMs: 0)
        scheduleColorbarRender()
        scheduleGridRender(debounceMs: 0)
    }

    func clearAllSamples() {
        singleRenderTask?.cancel()
        gridRenderTask?.cancel()
        samples.removeAll()
        selectedSampleIDs.removeAll()
        roisBySample.removeAll()
        sharedROI = nil
        shareROIAcrossSamples = false
        activeTool = .none
        viewMode = .single
        zoomScale = 1
        activeSampleID = nil
        activeCGImage = nil
        colorbarCGImage = nil
        gridImages.removeAll()
        hoverCoord = nil
        statusBanner = nil
    }

    func toggleSelectAll() {
        if selectedSampleIDs.count == samples.count {
            selectedSampleIDs.removeAll()
        } else {
            selectedSampleIDs = Set(samples.map { $0.id })
        }
        scheduleGridRender(debounceMs: 0)
    }

    func applyPreset(minVal: Double, maxVal: Double) {
        var s = settings
        s.useUnifiedScale = true
        s.scaleMin = minVal
        s.scaleMax = max(maxVal, minVal + 10)
        s.sanitize()
        settings = s
    }

    func applyCenterCropPreset() {
        var s = settings
        s.cropLeft = 0.14
        s.cropRight = 0.14
        s.cropTop = 0.06
        s.cropBottom = 0.06
        s.sanitize()
        settings = s
    }

    func resetCrop() {
        var s = settings
        s.cropLeft = 0
        s.cropRight = 0
        s.cropTop = 0
        s.cropBottom = 0
        settings = s
    }

    func scheduleColorbarRender() {
        var snap = settings
        snap.sanitize()
        guard settings.displayMode != .brightfield else {
            colorbarCGImage = nil
            return
        }
        if viewMode == .grid {
            snap.useUnifiedScale = true
        }
        guard let ref = (viewMode == .grid ? (selectedSamples.first ?? activeSample) : activeSample) else {
            colorbarCGImage = nil
            return
        }
        let (lo, hi) = snap.effectiveRange(for: ref)
        colorbarCGImage = ImageRenderer.renderColorbar(lo: lo, hi: hi, settings: snap, width: 220, height: 760)
    }

    func scheduleSingleRender(debounceMs: UInt64 = 16) {
        singleRenderTask?.cancel()
        guard let sample = activeSample else {
            activeCGImage = nil
            return
        }
        var snap = settings
        snap.sanitize()
        singleRenderTask = Task.detached(priority: .userInitiated) {
            if debounceMs > 0 {
                try? await Task.sleep(nanoseconds: debounceMs * 1_000_000)
            }
            if Task.isCancelled { return }
            let rendered = ImageRenderer.renderSample(sample, settings: snap)
            if Task.isCancelled { return }
            await MainActor.run {
                guard !Task.isCancelled, self.activeSampleID == sample.id else { return }
                self.activeCGImage = rendered
            }
        }
    }

    func scheduleGridRender(debounceMs: UInt64 = 40) {
        gridRenderTask?.cancel()
        guard viewMode == .grid else { return }
        let targets = selectedSamples
        if targets.isEmpty {
            gridImages = [:]
            return
        }
        var snap = settings
        snap.sanitize()
        snap.useUnifiedScale = true

        // Downsampled preview tiles keep 50-mouse grid fast & low-memory (< 30 MiB)
        let previewMaxDim = targets.count <= 6 ? 560 : (targets.count <= 16 ? 420 : 320)

        gridRenderTask = Task.detached(priority: .userInitiated) {
            if debounceMs > 0 {
                try? await Task.sleep(nanoseconds: debounceMs * 1_000_000)
            }
            if Task.isCancelled { return }
            var out: [UUID: CGImage] = [:]
            out.reserveCapacity(targets.count)
            for s in targets {
                if Task.isCancelled { return }
                if let img = ImageRenderer.renderSample(s, settings: snap, maxDimension: previewMaxDim) {
                    out[s.id] = img
                }
            }
            if Task.isCancelled { return }
            let snapshot = out
            await MainActor.run {
                guard !Task.isCancelled else { return }
                self.gridImages = snapshot
            }
        }
    }

    func exportCurrentImage(includeColorbar: Bool) {
        guard canWork else { return }
        guard let sample = activeSample else { return }
        var snap = settings
        snap.sanitize()
        let panel = NSSavePanel()
        panel.title = includeColorbar ? "导出当前图像 + 标尺 (300 DPI PNG)" : "导出当前图像 (300 DPI PNG)"
        let base: String
        switch snap.displayMode {
        case .cutout: base = "_cutout"
        case .overlay: base = "_overlay"
        case .brightfield: base = "_brightfield"
        case .luminescence: base = "_luminescence"
        }
        let suffix = base + (includeColorbar && snap.displayMode != .brightfield ? "_with_scale" : "")
        panel.nameFieldStringValue = "\(Exporter.sanitizeFilenameComponent(sample.displayName))\(suffix).png"
        panel.allowedContentTypes = [.png]
        guard panel.runModal() == .OK, canWork, let url = panel.url else { return }

        isBusy = true
        busyLabel = "正在导出 PNG..."
        Task.detached(priority: .userInitiated) {
            do {
                let img =
                    includeColorbar
                    ? ImageRenderer.renderSampleWithColorbar(sample, settings: snap)
                    : ImageRenderer.renderSample(sample, settings: snap)
                guard let finalImg = img else { throw ExportError.imageRenderFailed(sample.displayName) }
                try Exporter.writePNG(finalImg, to: url)
                await MainActor.run {
                    self.isBusy = false
                    self.busyLabel = ""
                    self.statusBanner = "已导出：\(url.lastPathComponent)"
                }
            } catch {
                await MainActor.run {
                    self.isBusy = false
                    self.busyLabel = ""
                    self.errorMessage = error.localizedDescription
                }
            }
        }
    }

    func exportStandaloneColorbar() {
        guard canWork else { return }
        guard let sample = activeSample ?? selectedSamples.first else { return }
        var snap = settings
        snap.sanitize()
        if viewMode == .grid { snap.useUnifiedScale = true }
        let (lo, hi) = snap.effectiveRange(for: sample)
        let panel = NSSavePanel()
        panel.title = "导出独立高清标尺 (300 DPI PNG)"
        panel.nameFieldStringValue = "Colorbar_\(Int(lo))-\(Int(hi))_\(snap.colormap.shortName).png"
        panel.allowedContentTypes = [.png]
        guard panel.runModal() == .OK, canWork, let url = panel.url else { return }

        do {
            guard let img = ImageRenderer.renderColorbar(lo: lo, hi: hi, settings: snap, width: 320, height: 1100)
            else {
                throw ExportError.imageRenderFailed("独立标尺")
            }
            try Exporter.writePNG(img, to: url)
            statusBanner = "已导出高清标尺：\(url.lastPathComponent)"
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func exportCurrentRaw16TIFF() {
        guard canWork else { return }
        guard let sample = activeSample else { return }
        let panel = NSSavePanel()
        panel.title = "导出无损 16-bit 原始发光 TIFF"
        panel.nameFieldStringValue = "\(Exporter.sanitizeFilenameComponent(sample.displayName))_luminescence_raw16.tif"
        panel.allowedContentTypes = [.tiff]
        guard panel.runModal() == .OK, canWork, let url = panel.url else { return }

        isBusy = true
        busyLabel = "正在导出 16-bit TIFF..."
        Task.detached(priority: .userInitiated) {
            do {
                try Exporter.writeRaw16TIFF(
                    pixels: sample.luminescence, width: sample.width, height: sample.height, to: url)
                await MainActor.run {
                    self.isBusy = false
                    self.busyLabel = ""
                    self.statusBanner = "已导出 16-bit 无损 TIFF：\(url.lastPathComponent)"
                }
            } catch {
                await MainActor.run {
                    self.isBusy = false
                    self.busyLabel = ""
                    self.errorMessage = error.localizedDescription
                }
            }
        }
    }

    func exportFigureGridNow() {
        guard canWork else { return }
        let targets = selectedSamples
        guard !targets.isEmpty else {
            errorMessage = ExportError.noSamplesSelected.localizedDescription
            return
        }
        var snap = settings
        snap.sanitize()
        snap.useUnifiedScale = true
        let panel = NSSavePanel()
        panel.title = "导出多鼠统一标尺拼图 (300 DPI PNG)"
        panel.nameFieldStringValue = "Figure_Grid_\(targets.count)mice_\(Int(snap.scaleMin))-\(Int(snap.scaleMax)).png"
        panel.allowedContentTypes = [.png]
        guard panel.runModal() == .OK, canWork, let url = panel.url else { return }

        isBusy = true
        busyLabel = "正在渲染 \(targets.count) 只小鼠拼图..."
        Task.detached(priority: .userInitiated) {
            do {
                guard let gridImg = ImageRenderer.renderFigureGrid(samples: targets, settings: snap) else {
                    throw ExportError.imageRenderFailed("拼图")
                }
                try Exporter.writePNG(gridImg, to: url)
                await MainActor.run {
                    self.isBusy = false
                    self.busyLabel = ""
                    self.statusBanner = "已导出拼图：\(url.lastPathComponent)"
                }
            } catch {
                await MainActor.run {
                    self.isBusy = false
                    self.busyLabel = ""
                    self.errorMessage = error.localizedDescription
                }
            }
        }
    }

    func showBatchOptions() {
        guard canWork else { return }
        batchOptions.forceUnifiedScale = settings.useUnifiedScale
        if !settings.useUnifiedScale {
            batchOptions.exportGrid = false
            batchOptions.exportColorbar = false
            batchOptions.exportOverlayWithScale = true
        }
        showBatchExportSheet = true
    }

    func runBatchExport() {
        guard canWork else { return }
        let targets = selectedSamples
        guard !targets.isEmpty else {
            errorMessage = ExportError.noSamplesSelected.localizedDescription
            return
        }
        let panel = NSOpenPanel()
        panel.title = "选择批量导出目标文件夹"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "导出到此文件夹"
        guard panel.runModal() == .OK, canWork, let dir = panel.url else { return }

        var snap = settings
        snap.sanitize()
        let opts = batchOptions
        let rois = shareROIAcrossSamples ? [:] : roisBySample
        let sROI = shareROIAcrossSamples ? sharedROI : nil

        showBatchExportSheet = false
        isBusy = true
        busyLabel = "正在后台批量导出 \(targets.count) 只小鼠..."

        Task.detached(priority: .userInitiated) {
            do {
                let scoped = dir.startAccessingSecurityScopedResource()
                defer { if scoped { dir.stopAccessingSecurityScopedResource() } }
                let written = try Exporter.batchExport(
                    samples: targets,
                    settings: snap,
                    roisBySample: rois,
                    sharedROI: sROI,
                    options: opts,
                    to: dir
                )
                await MainActor.run {
                    self.isBusy = false
                    self.busyLabel = ""
                    self.statusBanner = "批量导出完成：共生成 \(written) 个文件 → \(dir.lastPathComponent)"
                }
            } catch {
                await MainActor.run {
                    self.isBusy = false
                    self.busyLabel = ""
                    self.errorMessage = error.localizedDescription
                }
            }
        }
    }

    func copyROICSVToClipboard() {
        guard canWork else { return }
        let targets = selectedSamples.isEmpty ? (activeSample.map { [$0] } ?? []) : selectedSamples
        guard !targets.isEmpty else { return }
        var snap = settings
        snap.sanitize()
        var lines = ["Sample\tExposure_ms\tPixels\tTotalCounts\tNetAboveMin\tMean\tMax\tPopulationSD"]
        var exportedCount = 0
        for s in targets {
            let roi = shareROIAcrossSamples ? sharedROI : roisBySample[s.id]
            if let r = roi, let st = ImageRenderer.computeROIStats(sample: s, roi: r, settings: snap) {
                let expStr = s.exposureMs.map(String.init) ?? ""
                lines.append(
                    "\(Exporter.escapeTSV(s.displayName))\t\(expStr)\t\(st.pixelCount)\t\(String(format: "%.1f", st.totalCounts))\t\(String(format: "%.1f", st.netTotalAboveMin))\t\(String(format: "%.2f", st.mean))\t\(st.maxVal)\t\(String(format: "%.2f", st.stdDev))"
                )
                exportedCount += 1
            }
        }
        guard exportedCount > 0 else {
            errorMessage = "勾选的样本中没有 ROI。请勾选已绘制 ROI 的样本。"
            return
        }
        guard canWork else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(lines.joined(separator: "\n"), forType: .string)
        statusBanner = "已复制 \(exportedCount) 只小鼠的 ROI 定量表格（可直接粘贴进 Excel / GraphPad）"
    }
}
