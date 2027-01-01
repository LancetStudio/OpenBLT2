import AppKit
import Foundation
import SwiftUI
import UniformTypeIdentifiers

enum WorkspaceViewMode: String, CaseIterable, Identifiable {
    case single
    case grid
    var id: String { rawValue }

    var localizedTitle: String {
        switch self {
        case .single: return L10n.tr("单图")
        case .grid: return L10n.tr("拼图")
        }
    }
}

enum InspectorTab: String, CaseIterable, Identifiable {
    case scale
    case roi
    case export
    var id: String { rawValue }

    var localizedTitle: String {
        switch self {
        case .scale: return L10n.tr("标尺配色")
        case .roi: return L10n.tr("定量")
        case .export: return L10n.tr("裁切导出")
        }
    }
}

struct HoverReadout: Equatable, Sendable {
    let x: Int
    let y: Int
    let raw: UInt16
}

/// Isolated high-frequency hover model so pointer motion does not invalidate the whole workspace.
@MainActor
final class HoverState: ObservableObject {
    @Published private(set) var readout: HoverReadout?

    func update(_ next: HoverReadout?) {
        guard readout != next else { return }
        readout = next
    }
}

struct RenderedFrame {
    let sampleID: UUID
    let crop: ImageCrop
    let cropRect: (x0: Int, y0: Int, w: Int, h: Int)
    let image: CGImage
}

@MainActor
final class AppState: ObservableObject {
    enum UndoAction: Equatable {
        case reorderSamples
        case sortByName
        case sortByPeak
        case reverseOrder
        case clearROI
        case adjustROI
        case enableSharedROI
        case disableSharedROI
        case replaceSharedROI
        case crop

        var localizedTitle: String {
            switch self {
            case .reorderSamples: return L10n.tr("调整样本顺序")
            case .sortByName: return L10n.tr("按名称排序")
            case .sortByPeak: return L10n.tr("按峰值排序")
            case .reverseOrder: return L10n.tr("反转样本顺序")
            case .clearROI: return L10n.tr("清除 ROI")
            case .adjustROI: return L10n.tr("调整 ROI")
            case .enableSharedROI: return L10n.tr("启用共用 ROI")
            case .disableSharedROI: return L10n.tr("关闭共用 ROI")
            case .replaceSharedROI: return L10n.tr("替换共用 ROI")
            case .crop: return L10n.tr("裁切")
            }
        }
    }

    enum ROIAxis {
        case x, y, width, height
    }

    private struct WorkspaceSnapshot: Equatable {
        let sampleOrder: [UUID]
        let crop: ImageCrop
        let roisBySample: [UUID: ROIRegion]
        let sharedROI: ROIRegion?
        let shareROIAcrossSamples: Bool
    }

    private struct UndoEntry {
        let action: UndoAction
        let snapshot: WorkspaceSnapshot
    }

    @Published var samples: [BLT2Sample] = []
    @Published var selectedSampleIDs: Set<UUID> = []
    @Published var activeSampleID: UUID? = nil {
        didSet {
            if activeSampleID != oldValue {
                activeRenderedFrame = nil
                hover.update(nil)
                singleRenderTask?.cancel()
            }
        }
    }
    @Published var viewMode: WorkspaceViewMode = .single {
        didSet {
            hover.update(nil)
        }
    }
    @Published var settings: RenderSettings = RenderSettings()
    @Published var cropDraft: ImageCrop?
    @Published var isEditingCropField: Bool = false
    var isCropping: Bool { cropDraft != nil }
    @Published var activeTool: ROIShape = .none
    @Published var roisBySample: [UUID: ROIRegion] = [:]
    @Published var shareROIAcrossSamples: Bool = false
    @Published var sharedROI: ROIRegion? = nil
    @Published var zoomScale: CGFloat = 1.0
    @Published var sidebarVisible: Bool = true
    @Published var inspectorVisible: Bool = true {
        didSet {
            if !inspectorVisible && !isCropping && activeTool != .none {
                activeTool = .none
            }
        }
    }
    @Published var inspectorTab: InspectorTab = .scale {
        didSet {
            if oldValue == .roi && inspectorTab != .roi && !isCropping && activeTool != .none {
                activeTool = .none
            }
        }
    }
    private var tabBeforeCrop: InspectorTab? = nil
    @Published var appLanguage: AppLanguage = L10n.currentLanguage
    @Published var statusBanner: String? = nil
    @Published var alertTitle: String = L10n.tr("提示")
    @Published var errorMessage: String? = nil

    var effectiveLocale: Locale {
        L10n.effectiveLocale(for: appLanguage)
    }

    func setAppLanguage(_ language: AppLanguage) {
        L10n.setLanguage(language)
        appLanguage = language
        statusBanner = nil
        scheduleColorbarRender(debounceMs: 0)
    }

    let hover = HoverState()

    @Published private var undoStack: [UndoEntry] = []
    @Published private var redoStack: [UndoEntry] = []
    private let maxUndoDepth = 50
    private var pendingURLs: [URL] = []
    private var isPresentingFilePanel = false

    #if OPENBLT2_APPSTORE
    let store = StorePurchases()
    @Published var showingStoreOffer: Bool = false {
        didSet {
            if !showingStoreOffer && !isModalSheetPresented && !isBusy && !isCropping && !isPresentingFilePanel && !pendingURLs.isEmpty {
                flushPendingURLs()
            }
        }
    }
    private var launchURLs: [URL] = []

    func accessChanged(_ access: StoreAccess) {
        if access.allowsWork(at: Date()) {
            let urls = launchURLs
            launchURLs.removeAll()
            if !urls.isEmpty { openURLs(urls) }
        } else {
            batchExportTask?.cancel()
            canCancelBusy = false
            pendingURLs.removeAll()
            showBatchExportSheet = false
            showingStoreOffer = false
            if access == .revoked || access == .expired { launchURLs.removeAll() }
        }
    }

    func presentStoreOffer() {
        guard canWork,
              store.access.canPresentOffer(
                  isBusy: isBusy,
                  isCropping: isCropping,
                  isPresentingFilePanel: isPresentingFilePanel,
                  isModalSheetPresented: isModalSheetPresented,
                  at: Date()
              )
        else { return }
        showingStoreOffer = true
    }
    #endif

    private var canWork: Bool {
        #if OPENBLT2_APPSTORE
        store.allowsWork()
        #else
        true
        #endif
    }

    var isModalSheetPresented: Bool {
        #if OPENBLT2_APPSTORE
        showBatchExportSheet || showingStoreOffer
        #else
        showBatchExportSheet
        #endif
    }

    var acceptsFileDrop: Bool {
        !isCropping && !isBusy && !isModalSheetPresented
    }

    var zoomPercent: Int {
        Int((zoomScale * 100).rounded())
    }

    @Published var isBusy: Bool = false {
        didSet {
            if !isBusy && !isCropping && !isPresentingFilePanel && !isModalSheetPresented && !pendingURLs.isEmpty {
                flushPendingURLs()
            }
        }
    }
    @Published var busyLabel: String = ""
    @Published var busyProgress: Double? = nil
    @Published var canCancelBusy: Bool = false
    @Published var exportImageFormat: ExportImageFormat = .png
    @Published var showBatchExportSheet: Bool = false {
        didSet {
            if !showBatchExportSheet && !isModalSheetPresented && !isBusy && !isCropping && !isPresentingFilePanel && !pendingURLs.isEmpty {
                flushPendingURLs()
            }
        }
    }
    @Published var batchOptions: Exporter.BatchExportOptions = Exporter.BatchExportOptions()

    @Published var activeRenderedFrame: RenderedFrame? = nil
    var activeCGImage: CGImage? { activeRenderedFrame?.image }
    @Published var colorbarCGImage: CGImage? = nil
    @Published var gridImages: [UUID: CGImage] = [:]

    private var singleRenderTask: Task<Void, Never>? = nil
    private var colorbarRenderTask: Task<Void, Never>? = nil
    private var gridRenderTask: Task<Void, Never>? = nil
    private var batchExportTask: Task<Void, Never>? = nil

    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }
    var undoActionName: String? { undoStack.last?.action.localizedTitle }
    var redoActionName: String? { redoStack.last?.action.localizedTitle }

    var minimumWindowWidth: CGFloat {
        if samples.isEmpty { return 520 }
        return 500 + (sidebarVisible ? 224 : 0) + (inspectorVisible ? 290 : 0)
    }

    var activeSample: BLT2Sample? {
        if let id = activeSampleID, let found = samples.first(where: { $0.id == id }) {
            return found
        }
        return samples.first
    }

    var selectedSamples: [BLT2Sample] {
        samples.filter { selectedSampleIDs.contains($0.id) }
    }

    var selectionHasBrightfield: Bool {
        !selectedSampleIDs.isEmpty && selectedSamples.allSatisfy { $0.brightfield != nil }
    }

    var selectionHasMixedBrightfield: Bool {
        !selectedSampleIDs.isEmpty
            && !selectionHasBrightfield
            && selectedSamples.contains { $0.brightfield != nil }
    }

    var selectionHasAnyValidROI: Bool {
        let targets = selectedSamples
        guard !targets.isEmpty else { return false }
        return targets.contains { s in
            let roi = shareROIAcrossSamples ? sharedROI : roisBySample[s.id]
            return roi.map { ImageRenderer.roiHasAnySampledPixel(width: s.width, height: s.height, roi: $0) } ?? false
        }
    }

    var canDisplayBrightfield: Bool {
        viewMode == .grid ? selectionHasBrightfield : activeSample?.brightfield != nil
    }

    /// Grid mode always uses a unified scale without overwriting the user's single-view preference.
    var effectiveUseUnifiedScale: Bool {
        viewMode == .grid || settings.useUnifiedScale
    }

    // Retain the preferred mode when switching temporarily to a luminescence-only sample.
    var displayMode: DisplayMode {
        get { settings.displayMode.requiresBrightfield && !canDisplayBrightfield ? .luminescence : settings.displayMode }
        set {
            guard !newValue.requiresBrightfield || canDisplayBrightfield else { return }
            settings.displayMode = newValue
        }
    }

    /// Guarded grid display mode for batch export so brightfield-dependent modes are rejected
    /// whenever the current selection lacks brightfield (matching `displayMode`).
    var batchGridDisplayMode: DisplayMode {
        get {
            batchOptions.gridDisplayMode.requiresBrightfield && !selectionHasBrightfield
                ? .luminescence
                : batchOptions.gridDisplayMode
        }
        set {
            guard !newValue.requiresBrightfield || selectionHasBrightfield else { return }
            batchOptions.gridDisplayMode = newValue
        }
    }

    var displaySettings: RenderSettings {
        var snapshot = settings
        snapshot.displayMode = displayMode
        snapshot.useUnifiedScale = effectiveUseUnifiedScale
        return snapshot
    }

    // The active sidebar row is independent of which samples are checked for the grid.
    var currentImageSettings: RenderSettings {
        var snapshot = settings
        if snapshot.displayMode.requiresBrightfield && activeSample?.brightfield == nil {
            snapshot.displayMode = .luminescence
        }
        snapshot.useUnifiedScale = effectiveUseUnifiedScale
        return snapshot
    }

    // Keep the image still while the frame moves. Exports always use the committed settings.
    var previewSettings: RenderSettings {
        var snapshot = currentImageSettings
        if isCropping { snapshot.crop = .full }
        return snapshot
    }

    var activeROI: ROIRegion? {
        if shareROIAcrossSamples {
            return sharedROI
        }
        guard let id = activeSample?.id else { return nil }
        return roisBySample[id]
    }

    var activeSamplePerSampleROI: ROIRegion? {
        guard let id = activeSample?.id else { return nil }
        return roisBySample[id]
    }

    var canReplaceSharedROI: Bool {
        guard let local = activeSamplePerSampleROI else { return false }
        return sharedROI != local
    }

    private func currentSnapshot() -> WorkspaceSnapshot {
        WorkspaceSnapshot(
            sampleOrder: samples.map(\.id),
            crop: settings.crop,
            roisBySample: roisBySample,
            sharedROI: sharedROI,
            shareROIAcrossSamples: shareROIAcrossSamples
        )
    }

    private func recordUndo(action: UndoAction) {
        let snap = currentSnapshot()
        if undoStack.last?.snapshot == snap { return }
        undoStack.append(UndoEntry(action: action, snapshot: snap))
        if undoStack.count > maxUndoDepth {
            undoStack.removeFirst(undoStack.count - maxUndoDepth)
        }
        redoStack.removeAll()
    }

    private func pruneUndoHistory(removingROIFor sampleID: UUID, removeFromOrder: Bool) {
        let liveIDs = samples.map(\.id)
        let liveSet = Set(liveIDs)

        func normalizedOrder(_ stored: [UUID]) -> [UUID] {
            var reordered = stored.filter { id in
                liveSet.contains(id) && (!removeFromOrder || id != sampleID)
            }
            let seen = Set(reordered)
            reordered.append(contentsOf: liveIDs.filter { !seen.contains($0) })
            return reordered
        }

        func transform(_ entries: [UndoEntry]) -> [UndoEntry] {
            var out: [UndoEntry] = []
            for entry in entries {
                var rois = entry.snapshot.roisBySample
                rois.removeValue(forKey: sampleID)
                let cleaned = WorkspaceSnapshot(
                    sampleOrder: normalizedOrder(entry.snapshot.sampleOrder),
                    crop: entry.snapshot.crop,
                    roisBySample: rois,
                    sharedROI: entry.snapshot.sharedROI,
                    shareROIAcrossSamples: entry.snapshot.shareROIAcrossSamples
                )
                if out.last?.snapshot == cleaned {
                    // Keep the later entry's action label since it represents the actual transition out of this state.
                    out[out.count - 1] = UndoEntry(action: entry.action, snapshot: cleaned)
                } else {
                    out.append(UndoEntry(action: entry.action, snapshot: cleaned))
                }
            }
            return out
        }

        let live = currentSnapshot()
        var nextUndo = transform(undoStack)
        while nextUndo.last?.snapshot == live {
            nextUndo.removeLast()
        }
        undoStack = nextUndo

        var nextRedo = transform(redoStack)
        while nextRedo.last?.snapshot == live {
            nextRedo.removeLast()
        }
        redoStack = nextRedo
    }

    private func applySnapshot(_ snap: WorkspaceSnapshot) {
        cropDraft = nil
        if !snap.sampleOrder.isEmpty {
            let byID = Dictionary(uniqueKeysWithValues: samples.map { ($0.id, $0) })
            var reordered = snap.sampleOrder.compactMap { byID[$0] }
            let seen = Set(reordered.map(\.id))
            reordered.append(contentsOf: samples.filter { !seen.contains($0.id) })
            if reordered.map(\.id) != samples.map(\.id) {
                samples = reordered
            }
        }
        settings.crop = snap.crop
        roisBySample = snap.roisBySample
        sharedROI = snap.sharedROI
        shareROIAcrossSamples = snap.shareROIAcrossSamples
        roiCache = nil
    }

    func moveSamples(fromOffsets source: IndexSet, toOffset destination: Int) {
        guard canWork, !isBusy, !isCropping, !source.isEmpty else { return }
        var next = samples
        next.move(fromOffsets: source, toOffset: destination)
        guard next.map(\.id) != samples.map(\.id) else { return }
        recordUndo(action: .reorderSamples)
        samples = next
    }

    func canMoveSample(_ id: UUID, delta: Int) -> Bool {
        guard let idx = samples.firstIndex(where: { $0.id == id }) else { return false }
        let target = idx + delta
        return target >= 0 && target < samples.count && target != idx
    }

    func moveSample(_ id: UUID, delta: Int) {
        guard canWork, !isBusy, !isCropping,
              let idx = samples.firstIndex(where: { $0.id == id })
        else { return }
        let target = idx + delta
        guard target >= 0, target < samples.count, target != idx else { return }
        recordUndo(action: .reorderSamples)
        let item = samples.remove(at: idx)
        samples.insert(item, at: target)
    }

    func moveSampleToEdge(_ id: UUID, top: Bool) {
        guard canWork, !isBusy, !isCropping,
              let idx = samples.firstIndex(where: { $0.id == id })
        else { return }
        let target = top ? 0 : samples.count - 1
        guard target != idx else { return }
        recordUndo(action: .reorderSamples)
        let item = samples.remove(at: idx)
        samples.insert(item, at: target)
    }

    func sortSamplesByName() {
        guard canWork, !isBusy, !isCropping, samples.count > 1 else { return }
        let sorted = samples.sorted {
            $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending
        }
        guard sorted.map(\.id) != samples.map(\.id) else { return }
        recordUndo(action: .sortByName)
        samples = sorted
        statusBanner = L10n.tr("已按名称排序样本")
    }

    func sortSamplesByPeak() {
        guard canWork, !isBusy, !isCropping, samples.count > 1 else { return }
        let sorted = samples.sorted {
            if $0.lumActualMax != $1.lumActualMax { return $0.lumActualMax > $1.lumActualMax }
            return $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending
        }
        guard sorted.map(\.id) != samples.map(\.id) else { return }
        recordUndo(action: .sortByPeak)
        samples = sorted
        statusBanner = L10n.tr("已按发光峰值从高到低排序")
    }

    func reverseSamplesOrder() {
        guard canWork, !isBusy, !isCropping, samples.count > 1 else { return }
        recordUndo(action: .reverseOrder)
        samples.reverse()
        statusBanner = L10n.tr("已反转样本顺序")
    }

    func undo() {
        guard canWork, !isBusy, !isCropping, let entry = undoStack.popLast() else { return }
        redoStack.append(UndoEntry(action: entry.action, snapshot: currentSnapshot()))
        applySnapshot(entry.snapshot)
        statusBanner = L10n.fmt("已撤销：%@", entry.action.localizedTitle)
    }

    func redo() {
        guard canWork, !isBusy, !isCropping, let entry = redoStack.popLast() else { return }
        undoStack.append(UndoEntry(action: entry.action, snapshot: currentSnapshot()))
        applySnapshot(entry.snapshot)
        statusBanner = L10n.fmt("已重做：%@", entry.action.localizedTitle)
    }

    func setActiveROI(_ roi: ROIRegion?, recordUndo undo: Bool = true) {
        guard canWork, roi != activeROI else { return }
        if undo {
            recordUndo(action: roi == nil ? .clearROI : .adjustROI)
        }
        if shareROIAcrossSamples {
            sharedROI = roi
        } else if let id = activeSample?.id {
            if let roi = roi {
                roisBySample[id] = roi
            } else {
                roisBySample.removeValue(forKey: id)
            }
        }
        roiCache = nil
    }

    /// Preserve an existing shared ROI when re-enabling sharing; only seed it when none exists yet.
    func setShareROIAcrossSamples(_ shared: Bool) {
        guard canWork, shared != shareROIAcrossSamples else { return }
        recordUndo(action: shared ? .enableSharedROI : .disableSharedROI)
        if shared, sharedROI == nil {
            sharedROI = activeSamplePerSampleROI
        }
        shareROIAcrossSamples = shared
        roiCache = nil
    }

    func replaceSharedROIWithActive() {
        guard canWork, let local = activeSamplePerSampleROI else { return }
        recordUndo(action: .replaceSharedROI)
        sharedROI = local
        shareROIAcrossSamples = true
        roiCache = nil
        statusBanner = L10n.tr("已用当前样本的 ROI 替换共用 ROI")
    }

    static func translateROI(_ roi: ROIRegion, dx: Int, dy: Int, width: Int, height: Int) -> ROIRegion {
        let rect = roi.pixelRect.standardized
        let w = Double(width)
        let h = Double(height)
        let minDX = Int(ceil(-rect.minX))
        let maxDX = Int(floor(w - rect.maxX))
        let minDY = Int(ceil(-rect.minY))
        let maxDY = Int(floor(h - rect.maxY))
        func clampDelta(_ delta: Int, minBound: Int, maxBound: Int) -> Int {
            guard delta != 0, minBound <= maxBound else { return 0 }
            // Preserve out-of-bounds mixed-resolution shared ROIs instead of jumping on zero/unrelated axis motion.
            let lo = min(0, minBound)
            let hi = max(0, maxBound)
            return min(max(delta, lo), hi)
        }
        let clampedDX = clampDelta(dx, minBound: minDX, maxBound: maxDX)
        let clampedDY = clampDelta(dy, minBound: minDY, maxBound: maxDY)
        let shifted = CGRect(
            x: rect.minX + CGFloat(clampedDX),
            y: rect.minY + CGFloat(clampedDY),
            width: rect.width,
            height: rect.height
        )
        return ROIRegion(shape: roi.shape, pixelRect: shifted)
    }

    func createDefaultROI(_ shape: ROIShape) {
        guard canWork, !isBusy, !isCropping, shape != .none, let sample = activeSample else { return }
        let crop = settings.cropPixelRect(width: sample.width, height: sample.height)
        let rw = min(crop.w, max(min(4, crop.w), Int((Double(crop.w) * 0.30).rounded())))
        let rh = min(crop.h, max(min(4, crop.h), Int((Double(crop.h) * 0.30).rounded())))
        let rx = crop.x0 + max(0, (crop.w - rw) / 2)
        let ry = crop.y0 + max(0, (crop.h - rh) / 2)
        activeTool = shape
        setActiveROI(ROIRegion(shape: shape, pixelRect: CGRect(x: rx, y: ry, width: rw, height: rh)))
    }

    func nudgeActiveROI(dx: Int, dy: Int) {
        guard canWork, !isBusy, !isCropping, let sample = activeSample, let roi = activeROI else { return }
        let moved = Self.translateROI(roi, dx: dx, dy: dy, width: sample.width, height: sample.height)
        setActiveROI(moved)
    }

    /// Updates only the edited ROI axis while preserving untouched components and their fractional precision
    /// (preventing mixed-resolution shared ROIs from jumping on the unedited axis).
    func updateActiveROICoordinate(_ axis: ROIAxis, to value: Int) {
        guard canWork, !isBusy, !isCropping, let sample = activeSample, let roi = activeROI else { return }
        let r = roi.pixelRect.standardized
        var nextX = r.minX
        var nextY = r.minY
        var nextW = r.width
        var nextH = r.height
        let sharedMaxW = shareROIAcrossSamples ? max(sample.width, samples.map(\.width).max() ?? sample.width) : sample.width
        let sharedMaxH = shareROIAcrossSamples ? max(sample.height, samples.map(\.height).max() ?? sample.height) : sample.height
        let maxW = max(1, shareROIAcrossSamples ? max(sharedMaxW, Int(ceil(r.width))) : sample.width)
        let maxH = max(1, shareROIAcrossSamples ? max(sharedMaxH, Int(ceil(r.height))) : sample.height)
        switch axis {
        case .x:
            let limit = max(0, sharedMaxW - max(1, Int(r.width.rounded())))
            nextX = CGFloat(min(max(value, 0), shareROIAcrossSamples ? max(limit, Int(r.minX.rounded())) : limit))
        case .y:
            let limit = max(0, sharedMaxH - max(1, Int(r.height.rounded())))
            nextY = CGFloat(min(max(value, 0), shareROIAcrossSamples ? max(limit, Int(r.minY.rounded())) : limit))
        case .width:
            let clampedW = CGFloat(min(max(value, 1), maxW))
            nextW = clampedW
            if !shareROIAcrossSamples && nextX + nextW > CGFloat(sample.width) {
                nextX = max(0, CGFloat(sample.width) - nextW)
            }
        case .height:
            let clampedH = CGFloat(min(max(value, 1), maxH))
            nextH = clampedH
            if !shareROIAcrossSamples && nextY + nextH > CGFloat(sample.height) {
                nextY = max(0, CGFloat(sample.height) - nextH)
            }
        }
        let next = ROIRegion(
            shape: roi.shape,
            pixelRect: CGRect(x: nextX, y: nextY, width: nextW, height: nextH)
        )
        if !shareROIAcrossSamples {
            guard ImageRenderer.roiHasAnySampledPixel(width: sample.width, height: sample.height, roi: next) else {
                return
            }
        }
        setActiveROI(next)
    }

    func updateActiveROIRect(x: Int, y: Int, width: Int, height: Int) {
        guard canWork, !isBusy, !isCropping, let sample = activeSample, let roi = activeROI else { return }
        let clampedW = min(max(width, 1), sample.width)
        let clampedH = min(max(height, 1), sample.height)
        let clampedX = min(max(x, 0), max(0, sample.width - clampedW))
        let clampedY = min(max(y, 0), max(0, sample.height - clampedH))
        let next = ROIRegion(
            shape: roi.shape,
            pixelRect: CGRect(x: clampedX, y: clampedY, width: clampedW, height: clampedH)
        )
        guard ImageRenderer.roiHasAnySampledPixel(width: sample.width, height: sample.height, roi: next) else {
            return
        }
        setActiveROI(next)
    }

    private var roiCache: (UUID, ROIRegion, Double, ROIStats?)?
    var activeROIStats: ROIStats? {
        guard let sample = activeSample, let roi = activeROI else { return nil }
        let snap = currentImageSettings
        let lower = snap.effectiveRange(for: sample).0
        if let cached = roiCache, cached.0 == sample.id, cached.1 == roi, cached.2 == lower { return cached.3 }
        let stats = ImageRenderer.computeROIStats(sample: sample, roi: roi, settings: snap)
        roiCache = (sample.id, roi, lower, stats)
        return stats
    }

    var activeROIVisibilityNotes: [String] {
        guard let sample = activeSample, let roi = activeROI else { return [] }
        let rect = roi.pixelRect.standardized
        var notes: [String] = []
        let crop = settings.cropPixelRect(width: sample.width, height: sample.height)
        let cropRect = CGRect(x: crop.x0, y: crop.y0, width: crop.w, height: crop.h)
        if !rect.intersects(cropRect) {
            notes.append(L10n.tr("在裁切范围外"))
        } else if !cropRect.contains(rect) {
            notes.append(L10n.tr("部分在裁切范围外"))
        }
        let imgRect = CGRect(x: 0, y: 0, width: sample.width, height: sample.height)
        if !imgRect.contains(rect) && imgRect.intersects(rect) {
            notes.append(L10n.tr("超出当前图像边界，仅统计图内像素"))
        }
        return notes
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
        guard effectiveUseUnifiedScale else { return false }
        if viewMode == .grid {
            guard displayMode != .brightfield else { return false }
            return selectedSamples.contains { Double($0.lumActualMax) > settings.scaleMax }
        }
        guard currentImageSettings.displayMode != .brightfield else { return false }
        return activeSample.map { Double($0.lumActualMax) > settings.scaleMax } ?? false
    }

    func presentAlert(title: String, message: String) {
        alertTitle = title
        errorMessage = message
    }

    private func flushPendingURLs() {
        Task { @MainActor in
            guard canWork, !isBusy, !isCropping, !isPresentingFilePanel, !isModalSheetPresented, !pendingURLs.isEmpty else { return }
            let next = pendingURLs
            pendingURLs.removeAll()
            openURLs(next)
        }
    }

    private func runModalFilePanel(_ panel: NSSavePanel) -> NSApplication.ModalResponse {
        isPresentingFilePanel = true
        defer {
            isPresentingFilePanel = false
            if !isBusy && !isCropping && !isModalSheetPresented && !pendingURLs.isEmpty {
                flushPendingURLs()
            }
        }
        return panel.runModal()
    }

    func openURLs(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        #if OPENBLT2_APPSTORE
        guard canWork else {
            if store.access == .checking || store.access == .locked { launchURLs.append(contentsOf: urls) }
            return
        }
        #endif
        if isBusy || isCropping || isPresentingFilePanel || isModalSheetPresented {
            pendingURLs.append(contentsOf: urls)
            if isCropping && !isBusy && !isPresentingFilePanel && !isModalSheetPresented {
                statusBanner = L10n.tr("完成或取消裁切后将自动导入新文件")
            }
            return
        }
        let availableBytes = 1_073_741_824 - samples.reduce(0) { $0 + $1.pixelBytes }
        isBusy = true
        busyProgress = nil
        canCancelBusy = false
        busyLabel = L10n.tr("正在解析文件…")

        let existing = Dictionary(uniqueKeysWithValues: samples.map { ($0.url.standardizedFileURL.path, $0) })
        Task.detached(priority: .userInitiated) {
            let (loaded, errors) = BLT2Parser.discoverAndLoad(
                urls: urls, availableBytes: availableBytes, replacing: existing)
            await MainActor.run {
                self.isBusy = false
                self.busyLabel = ""
                guard self.canWork else { return }
                self.applyImport(loaded, errors: errors)
            }
        }
    }

    private func applyImport(_ loaded: [BLT2Sample], errors: [String]) {
        // A refreshed file keeps its position, selection and compatible ROI, never its old pixel cache.
        var messages = errors
        defer {
            if !messages.isEmpty {
                var body = messages.prefix(5).joined(separator: "\n")
                if messages.count > 5 {
                    body += "\n" + L10n.fmt("…另有 %lld 条未显示", messages.count - 5)
                }
                presentAlert(
                    title: loaded.isEmpty ? L10n.tr("无法导入文件") : L10n.tr("部分样本未能导入"),
                    message: L10n.fmt("共 %lld 条提示：\n%@", messages.count, body)
                )
            }
        }
        guard let first = loaded.first else {
            statusBanner = errors.isEmpty ? L10n.tr("未找到 .blt2 或 16 位原始 TIFF 文件") : nil
            return
        }
        let indices = Dictionary(uniqueKeysWithValues: samples.indices.map { (samples[$0].id, $0) })
        let autoRange = samples.isEmpty ||
            (settings.scaleMin == samples.map(\.lumNativeMin).min().map(Double.init) &&
             settings.scaleMax == samples.map(\.lumNativeMax).max().map(Double.init))
        var updated = samples
        var selected = selectedSampleIDs
        var fresh: [BLT2Sample] = []
        var grid = gridImages
        var resizedIDs: [UUID] = []
        for sample in loaded {
            if let index = indices[sample.id] {
                let old = updated[index]
                if old.width != sample.width || old.height != sample.height {
                    resizedIDs.append(sample.id)
                    if roisBySample.removeValue(forKey: sample.id) != nil {
                        messages.append(L10n.fmt("%@：图像尺寸已改变，已清除原有单图 ROI。", sample.displayName))
                    }
                }
                updated[index] = sample
                grid.removeValue(forKey: sample.id)
            } else {
                fresh.append(sample)
                selected.insert(sample.id)
            }
        }
        roiCache = nil
        cropDraft = nil
        hover.update(nil)
        activeRenderedFrame = nil
        gridImages = grid
        samples = updated + fresh
        selectedSampleIDs = selected
        activeSampleID = fresh.first?.id ?? first.id
        for resizedID in resizedIDs {
            pruneUndoHistory(removingROIFor: resizedID, removeFromOrder: false)
        }
        if autoRange {
            settings.scaleMin = Double(samples.map(\.lumNativeMin).min() ?? 0)
            settings.scaleMax = Double(samples.map(\.lumNativeMax).max() ?? 65535)
            settings.sanitize()
        }
        let refreshed = loaded.count - fresh.count
        var summary: String
        if fresh.count > 0 && refreshed > 0 {
            summary = L10n.fmt("新增 %lld 个，重新读取 %lld 个，共 %lld 个样本", fresh.count, refreshed, samples.count)
        } else if fresh.count > 0 {
            summary = L10n.fmt("已导入 %lld 个样本，共 %lld 个", fresh.count, samples.count)
        } else {
            summary = L10n.fmt("已重新读取 %lld 个样本，共 %lld 个", refreshed, samples.count)
        }
        if loaded.contains(where: { $0.brightfield == nil }) {
            summary += L10n.tr("。部分样本无明场，请同时选择配对 TIFF 或打开所在文件夹。")
        }
        if loaded.contains(where: \.retainedBrightfield) {
            summary += L10n.tr("。无法读取配对目录，发光数据未变的样本沿用已载入的明场。")
        }
        statusBanner = summary
        scheduleSingleRender(debounceMs: 0)
        scheduleColorbarRender(debounceMs: 0)
        scheduleGridRender(debounceMs: 0)
    }

    func presentOpenPanel(foldersOnly: Bool = false) {
        guard canWork, !isBusy, !isCropping, !isPresentingFilePanel, !isModalSheetPresented else { return }
        let panel = NSOpenPanel()
        panel.title = foldersOnly
            ? L10n.tr("选择实验文件夹")
            : L10n.tr("选择 .blt2 文件、16 位原始 TIFF 或实验文件夹")
        panel.canChooseFiles = !foldersOnly
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        if !foldersOnly { panel.allowedContentTypes = [UTType(filenameExtension: "blt2") ?? .data, .tiff] }
        if runModalFilePanel(panel) == .OK, canWork, !isBusy, !isCropping, !isModalSheetPresented {
            openURLs(panel.urls)
        }
    }

    func removeSample(_ id: UUID) {
        guard canWork, !isBusy, !isCropping else { return }
        if samples.count == 1 && samples.first?.id == id {
            clearAllSamples()
            return
        }
        samples.removeAll { $0.id == id }
        selectedSampleIDs.remove(id)
        roisBySample.removeValue(forKey: id)
        gridImages.removeValue(forKey: id)
        roiCache = nil
        if activeSampleID == id {
            activeSampleID = samples.first?.id
        }
        pruneUndoHistory(removingROIFor: id, removeFromOrder: true)
        scheduleSingleRender(debounceMs: 0)
        scheduleColorbarRender(debounceMs: 0)
        scheduleGridRender(debounceMs: 0)
    }

    func clearAllSamples() {
        guard canWork, !isBusy, !isCropping else { return }
        singleRenderTask?.cancel()
        colorbarRenderTask?.cancel()
        gridRenderTask?.cancel()
        batchExportTask?.cancel()
        samples.removeAll()
        selectedSampleIDs.removeAll()
        roisBySample.removeAll()
        sharedROI = nil
        shareROIAcrossSamples = false
        activeTool = .none
        cropDraft = nil
        tabBeforeCrop = nil
        settings.crop = .full
        undoStack.removeAll()
        redoStack.removeAll()
        pendingURLs.removeAll()
        viewMode = .single
        zoomScale = 1
        activeSampleID = nil
        activeRenderedFrame = nil
        colorbarCGImage = nil
        gridImages.removeAll()
        hover.update(nil)
        statusBanner = nil
        roiCache = nil
    }

    func toggleSelectAll() {
        if selectedSampleIDs.count == samples.count {
            selectedSampleIDs.removeAll()
        } else {
            selectedSampleIDs = Set(samples.map { $0.id })
        }
        scheduleColorbarRender(debounceMs: 0)
        scheduleGridRender(debounceMs: 0)
    }

    func applyPreset(minVal: Double, maxVal: Double) {
        var s = settings
        if viewMode == .single { s.useUnifiedScale = true }
        s.scaleMin = minVal
        s.scaleMax = max(maxVal, minVal + 10)
        s.sanitize()
        settings = s
    }

    func applyAutoGroupRange() {
        let pool = selectedSamples.isEmpty ? samples : selectedSamples
        guard !pool.isEmpty else { return }
        var s = settings
        if viewMode == .single { s.useUnifiedScale = true }
        let lo = Double(pool.map(\.lumNativeMin).min() ?? 0)
        let hi = Double(pool.map(\.lumNativeMax).max() ?? 65535)
        s.scaleMin = lo
        s.scaleMax = max(hi, lo + 1)
        s.sanitize()
        settings = s
    }

    func resetBrightfield() {
        var s = settings
        s.bfAutoLevel = true
        s.bfBrightness = 0
        s.bfContrast = 1
        settings = s
    }

    func zoomIn() {
        zoomScale = min(4, ((zoomScale + 0.25) * 4).rounded() / 4)
    }

    func zoomOut() {
        zoomScale = max(0.5, ((zoomScale - 0.25) * 4).rounded() / 4)
    }

    func resetZoom() {
        zoomScale = 1
    }

    func beginCrop() {
        guard canWork, !isBusy, !isModalSheetPresented, !isPresentingFilePanel, activeSample != nil, !isCropping else { return }
        hover.update(nil)
        tabBeforeCrop = inspectorTab
        cropDraft = settings.crop
        inspectorVisible = true
        inspectorTab = .export
        // Ensure CropCanvas renders the fresh full uncropped image even when entering from Grid view with crop == .full.
        scheduleSingleRender(debounceMs: 0)
    }

    func openROIMeasurement() {
        guard canWork, !isBusy, !isModalSheetPresented, !isPresentingFilePanel, activeSample != nil, !isCropping else { return }
        viewMode = .single
        inspectorVisible = true
        inspectorTab = .roi
    }

    func setCrop(_ crop: ImageCrop) {
        guard canWork, !isBusy, !isModalSheetPresented, !isPresentingFilePanel else { return }
        if isCropping {
            cropDraft = crop
        } else {
            guard crop != settings.crop else { return }
            recordUndo(action: .crop)
            settings.crop = crop
        }
    }

    func finishCrop(apply: Bool) {
        guard canWork, let cropDraft else { return }
        if apply, cropDraft != settings.crop {
            recordUndo(action: .crop)
            settings.crop = cropDraft
        }
        let previousTab = tabBeforeCrop
        tabBeforeCrop = nil
        self.cropDraft = nil
        if let previousTab, previousTab != inspectorTab {
            inspectorTab = previousTab
        }
        if !pendingURLs.isEmpty && !isBusy && !isPresentingFilePanel && !isModalSheetPresented {
            flushPendingURLs()
        }
    }

    func scheduleColorbarRender(debounceMs: UInt64 = 12) {
        colorbarRenderTask?.cancel()
        var snap = displaySettings
        snap.sanitize()
        guard snap.displayMode != .brightfield else {
            colorbarCGImage = nil
            return
        }
        let ref: BLT2Sample?
        if viewMode == .grid {
            ref = selectedSamples.first
        } else {
            ref = activeSample
        }
        guard let ref else {
            colorbarCGImage = nil
            return
        }
        let (lo, hi) = snap.effectiveRange(for: ref)
        colorbarRenderTask = Task.detached(priority: .userInitiated) {
            if debounceMs > 0 {
                try? await Task.sleep(nanoseconds: debounceMs * 1_000_000)
            }
            if Task.isCancelled { return }
            let rendered = ImageRenderer.renderColorbar(lo: lo, hi: hi, settings: snap, width: 220, height: 760)
            if Task.isCancelled { return }
            await MainActor.run {
                guard !Task.isCancelled else { return }
                self.colorbarCGImage = rendered
            }
        }
    }

    func scheduleSingleRender(debounceMs: UInt64 = 16) {
        singleRenderTask?.cancel()
        guard viewMode == .single || isCropping else { return }
        guard let sample = activeSample else {
            activeRenderedFrame = nil
            return
        }
        var snap = previewSettings
        snap.sanitize()
        let cropRect = snap.cropPixelRect(width: sample.width, height: sample.height)
        let targetID = sample.id
        singleRenderTask = Task.detached(priority: .userInitiated) {
            if debounceMs > 0 {
                try? await Task.sleep(nanoseconds: debounceMs * 1_000_000)
            }
            if Task.isCancelled { return }
            let rendered = ImageRenderer.renderSample(sample, settings: snap)
            if Task.isCancelled { return }
            await MainActor.run {
                guard !Task.isCancelled, self.activeSample?.id == targetID else { return }
                if let rendered {
                    self.activeRenderedFrame = RenderedFrame(
                        sampleID: targetID,
                        crop: snap.crop,
                        cropRect: cropRect,
                        image: rendered
                    )
                } else {
                    self.activeRenderedFrame = nil
                }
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
        var snap = displaySettings
        snap.sanitize()
        snap.useUnifiedScale = true

        // Downsampled preview tiles keep 50-sample grid fast & low-memory (< 30 MiB)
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

    var loadedSourceURLs: [URL] {
        samples.flatMap { sample in
            var urls = [sample.url]
            if let bfURL = sample.brightfieldURL { urls.append(bfURL) }
            return urls
        }
    }

    func canExportSingleFile(to url: URL) -> Bool {
        if Exporter.wouldOverwriteLoadedSource(url, loadedSourceURLs: loadedSourceURLs) {
            presentAlert(
                title: L10n.tr("无法导出"),
                message: ExportError.refusesOverwritingLoadedSource(url).localizedDescription
            )
            return false
        }
        return true
    }

    func exportCompositeWithScale(format: ExportImageFormat? = nil) {
        guard canWork, !isBusy, !isCropping, !isPresentingFilePanel, !isModalSheetPresented else { return }
        guard let sample = activeSample else { return }
        var snap = settings
        snap.displayMode = sample.brightfield != nil ? .overlay : .luminescence
        snap.useUnifiedScale = effectiveUseUnifiedScale
        snap.sanitize()
        let fmt = format ?? exportImageFormat
        let panel = NSSavePanel()
        panel.title = sample.brightfield != nil
            ? L10n.fmt("导出组合图（明场 + 发光 + 标尺，300 DPI %@）", fmt.rawValue)
            : L10n.fmt("导出组合图（发光 + 标尺，300 DPI %@）", fmt.rawValue)
        let suffix = sample.brightfield != nil ? "_overlay_with_scale" : "_luminescence_with_scale"
        panel.nameFieldStringValue = "\(Exporter.sanitizeFilenameComponent(sample.displayName))\(suffix).\(fmt.fileExtension)"
        panel.allowedContentTypes = [fmt.contentType]
        guard runModalFilePanel(panel) == .OK, canWork, !isBusy, !isCropping, let url = panel.url else { return }
        guard canExportSingleFile(to: url) else { return }
        let protectedSources = loadedSourceURLs

        isBusy = true
        busyProgress = nil
        canCancelBusy = false
        busyLabel = L10n.fmt("正在导出组合图（%@）…", fmt.rawValue)
        Task.detached(priority: .userInitiated) {
            do {
                try Exporter.assertDestinationNotLoadedSource(url, loadedSourceURLs: protectedSources)
                guard let finalImg = ImageRenderer.renderSampleWithColorbar(sample, settings: snap) else {
                    throw ExportError.imageRenderFailed(sample.displayName)
                }
                try Exporter.writeImage(finalImg, format: fmt, to: url)
                await MainActor.run {
                    self.isBusy = false
                    self.busyLabel = ""
                    self.statusBanner = L10n.fmt("已导出组合图：%@", url.lastPathComponent)
                }
            } catch {
                await MainActor.run {
                    self.isBusy = false
                    self.busyLabel = ""
                    self.presentAlert(title: L10n.tr("导出失败"), message: error.localizedDescription)
                }
            }
        }
    }

    func exportSampleLayer(_ mode: DisplayMode, format: ExportImageFormat? = nil) {
        guard canWork, !isBusy, !isCropping, !isPresentingFilePanel, !isModalSheetPresented else { return }
        guard let sample = activeSample else { return }
        guard !mode.requiresBrightfield || sample.brightfield != nil else {
            presentAlert(title: L10n.tr("无法导出"), message: ExportError.missingBrightfield.localizedDescription)
            return
        }
        var snap = settings
        snap.displayMode = mode
        if mode == .cutout { snap.transparentBelowMin = true }
        snap.useUnifiedScale = effectiveUseUnifiedScale
        snap.sanitize()
        let fmt = format ?? exportImageFormat
        let suffix: String
        let titleName: String
        switch mode {
        case .brightfield:
            suffix = "_brightfield"
            titleName = L10n.tr("明场图")
        case .luminescence:
            suffix = "_luminescence"
            titleName = L10n.tr("发光图")
        case .cutout:
            suffix = "_cutout"
            titleName = L10n.tr("透明发光层")
        case .overlay:
            suffix = "_overlay"
            titleName = L10n.tr("叠图")
        }
        let panel = NSSavePanel()
        panel.title = L10n.fmt("导出%@（300 DPI %@）", titleName, fmt.rawValue)
        panel.nameFieldStringValue = "\(Exporter.sanitizeFilenameComponent(sample.displayName))\(suffix).\(fmt.fileExtension)"
        panel.allowedContentTypes = [fmt.contentType]
        guard runModalFilePanel(panel) == .OK, canWork, !isBusy, !isCropping, let url = panel.url else { return }
        guard canExportSingleFile(to: url) else { return }
        let protectedSources = loadedSourceURLs

        isBusy = true
        busyProgress = nil
        canCancelBusy = false
        busyLabel = L10n.fmt("正在导出%@（%@）…", titleName, fmt.rawValue)
        Task.detached(priority: .userInitiated) {
            do {
                try Exporter.assertDestinationNotLoadedSource(url, loadedSourceURLs: protectedSources)
                guard let finalImg = ImageRenderer.renderSample(sample, settings: snap) else {
                    throw ExportError.imageRenderFailed(sample.displayName)
                }
                try Exporter.writeImage(finalImg, format: fmt, to: url)
                await MainActor.run {
                    self.isBusy = false
                    self.busyLabel = ""
                    self.statusBanner = L10n.fmt("已导出%@：%@", titleName, url.lastPathComponent)
                }
            } catch {
                await MainActor.run {
                    self.isBusy = false
                    self.busyLabel = ""
                    self.presentAlert(title: L10n.tr("导出失败"), message: error.localizedDescription)
                }
            }
        }
    }

    func exportStandaloneColorbar(format: ExportImageFormat? = nil) {
        guard canWork, !isBusy, !isCropping, !isPresentingFilePanel, !isModalSheetPresented else { return }
        guard let sample = activeSample ?? selectedSamples.first else { return }
        var snap = displaySettings
        snap.sanitize()
        let fmt = format ?? exportImageFormat
        let (lo, hi) = snap.effectiveRange(for: sample)
        let panel = NSSavePanel()
        panel.title = L10n.fmt("导出独立高清标尺（300 DPI %@）", fmt.rawValue)
        panel.nameFieldStringValue = "Colorbar_\(Int(lo))-\(Int(hi))_\(snap.colormap.csvIdentifier).\(fmt.fileExtension)"
        panel.allowedContentTypes = [fmt.contentType]
        guard runModalFilePanel(panel) == .OK, canWork, !isBusy, !isCropping, let url = panel.url else { return }
        guard canExportSingleFile(to: url) else { return }
        let protectedSources = loadedSourceURLs

        isBusy = true
        busyProgress = nil
        canCancelBusy = false
        busyLabel = L10n.fmt("正在导出高清标尺（%@）…", fmt.rawValue)
        Task.detached(priority: .userInitiated) {
            do {
                try Exporter.assertDestinationNotLoadedSource(url, loadedSourceURLs: protectedSources)
                guard let img = ImageRenderer.renderColorbar(lo: lo, hi: hi, settings: snap, width: 320, height: 1100)
                else {
                    throw ExportError.imageRenderFailed(L10n.tr("独立标尺"))
                }
                try Exporter.writeImage(img, format: fmt, to: url)
                await MainActor.run {
                    self.isBusy = false
                    self.busyLabel = ""
                    self.statusBanner = L10n.fmt("已导出高清标尺：%@", url.lastPathComponent)
                }
            } catch {
                await MainActor.run {
                    self.isBusy = false
                    self.busyLabel = ""
                    self.presentAlert(title: L10n.tr("导出失败"), message: error.localizedDescription)
                }
            }
        }
    }

    func exportCurrentRaw16TIFF() {
        guard canWork, !isBusy, !isCropping, !isPresentingFilePanel, !isModalSheetPresented else { return }
        guard let sample = activeSample else { return }
        let panel = NSSavePanel()
        panel.title = L10n.tr("导出无损 16 位原始发光 TIFF")
        panel.nameFieldStringValue = "\(Exporter.sanitizeFilenameComponent(sample.displayName))_luminescence_raw16.tif"
        panel.allowedContentTypes = [.tiff]
        guard runModalFilePanel(panel) == .OK, canWork, !isBusy, !isCropping, let url = panel.url else { return }
        guard canExportSingleFile(to: url) else { return }
        let protectedSources = loadedSourceURLs

        isBusy = true
        busyProgress = nil
        canCancelBusy = false
        busyLabel = L10n.tr("正在导出 16 位原始 TIFF…")
        Task.detached(priority: .userInitiated) {
            do {
                try Exporter.assertDestinationNotLoadedSource(url, loadedSourceURLs: protectedSources)
                if Exporter.hasConflictingBrightfieldSibling(forLuminescenceURL: url) {
                    throw ExportError.imageRenderFailed(
                        L10n.tr("目标文件夹中已存在可自动配对的明场 TIFF（如 _brightfield_raw16 或仪器命名的明场文件），直接写入可能在下一次打开时误配对。请更换文件名或导出目录。")
                    )
                }
                try Exporter.writeRaw16TIFF(
                    pixels: sample.luminescence, width: sample.width, height: sample.height, to: url)
                await MainActor.run {
                    self.isBusy = false
                    self.busyLabel = ""
                    self.statusBanner = L10n.fmt("已导出 16 位原始 TIFF：%@", url.lastPathComponent)
                }
            } catch {
                await MainActor.run {
                    self.isBusy = false
                    self.busyLabel = ""
                    self.presentAlert(title: L10n.tr("导出失败"), message: error.localizedDescription)
                }
            }
        }
    }

    func exportFigureGridNow(format: ExportImageFormat? = nil) {
        guard canWork, !isBusy, !isCropping, !isPresentingFilePanel, !isModalSheetPresented else { return }
        let targets = selectedSamples
        guard !targets.isEmpty else {
            presentAlert(title: L10n.tr("无法导出拼图"), message: ExportError.noSamplesSelected.localizedDescription)
            return
        }
        var snap = displaySettings
        snap.sanitize()
        snap.useUnifiedScale = true
        guard !snap.displayMode.requiresBrightfield || selectionHasBrightfield else {
            presentAlert(title: L10n.tr("无法导出拼图"), message: ExportError.missingBrightfield.localizedDescription)
            return
        }
        let fmt = format ?? exportImageFormat
        let panel = NSSavePanel()
        panel.title = L10n.fmt("导出多样本统一标尺拼图（300 DPI %@）", fmt.rawValue)
        panel.nameFieldStringValue = "Figure_Grid_\(targets.count)samples_\(Int(snap.scaleMin))-\(Int(snap.scaleMax)).\(fmt.fileExtension)"
        panel.allowedContentTypes = [fmt.contentType]
        guard runModalFilePanel(panel) == .OK, canWork, !isBusy, !isCropping, let url = panel.url else { return }
        guard canExportSingleFile(to: url) else { return }
        let protectedSources = loadedSourceURLs

        isBusy = true
        busyProgress = nil
        canCancelBusy = false
        busyLabel = L10n.fmt("正在渲染 %lld 个样本拼图…", targets.count)
        Task.detached(priority: .userInitiated) {
            do {
                try Exporter.assertDestinationNotLoadedSource(url, loadedSourceURLs: protectedSources)
                guard let gridImg = ImageRenderer.renderFigureGrid(samples: targets, settings: snap) else {
                    throw ExportError.imageRenderFailed(L10n.tr("拼图"))
                }
                try Exporter.writeImage(gridImg, format: fmt, to: url)
                await MainActor.run {
                    self.isBusy = false
                    self.busyLabel = ""
                    self.statusBanner = L10n.fmt("已导出拼图：%@", url.lastPathComponent)
                }
            } catch {
                await MainActor.run {
                    self.isBusy = false
                    self.busyLabel = ""
                    self.presentAlert(title: L10n.tr("导出失败"), message: error.localizedDescription)
                }
            }
        }
    }

    private var lastBatchOptions: [Bool: Exporter.BatchExportOptions] = [:]

    func showBatchOptions() {
        guard canWork, !isBusy, !isCropping, !isPresentingFilePanel, !isModalSheetPresented else { return }
        configureBatch(unified: effectiveUseUnifiedScale)
        showBatchExportSheet = true
    }

    func configureBatch(unified: Bool) {
        let hadSaved = lastBatchOptions[unified] != nil
        var options = lastBatchOptions[unified] ?? Exporter.BatchExportOptions(
            imageFormat: exportImageFormat,
            forceUnifiedScale: unified,
            exportOverlay: selectionHasBrightfield,
            exportOverlayWithScale: !unified,
            exportLuminescence: !selectionHasBrightfield,
            exportCutout: true,
            exportBrightfield: false,
            exportRaw16TIFF: false,
            exportGrid: unified,
            gridDisplayMode: selectionHasBrightfield ? .overlay : (displayMode == .cutout ? .cutout : .luminescence),
            exportColorbar: unified,
            exportMetadataCSV: true
        )
        if showBatchExportSheet {
            // Changing scale inside the sheet should not change unrelated output choices.
            options.imageFormat = batchOptions.imageFormat
            options.exportOverlay = batchOptions.exportOverlay
            options.exportOverlayWithScale = batchOptions.exportOverlayWithScale
            options.exportLuminescence = batchOptions.exportLuminescence
            options.exportCutout = batchOptions.exportCutout
            options.exportBrightfield = batchOptions.exportBrightfield
            options.exportMetadataCSV = batchOptions.exportMetadataCSV
            options.exportRaw16TIFF = batchOptions.exportRaw16TIFF
            options.gridDisplayMode = batchOptions.gridDisplayMode
        } else {
            options.imageFormat = exportImageFormat
        }
        if !selectionHasBrightfield {
            options.exportOverlay = false
            options.exportBrightfield = false
            if options.gridDisplayMode.requiresBrightfield {
                options.gridDisplayMode = displayMode == .cutout ? .cutout : .luminescence
            }
            if !showBatchExportSheet && (!hadSaved || !options.hasOutput) {
                options.exportLuminescence = true
            }
        }
        if !unified {
            options.exportGrid = false
            options.exportColorbar = false
        }
        if !showBatchExportSheet && !options.hasOutput {
            options.exportLuminescence = true
        }
        batchOptions = options
    }

    func cancelBusyOperation() {
        guard canCancelBusy else { return }
        batchExportTask?.cancel()
        canCancelBusy = false
        busyLabel = L10n.tr("正在取消批量导出…")
    }

    func runBatchExport() {
        #if OPENBLT2_APPSTORE
        guard canWork, !isBusy, !isCropping, !isPresentingFilePanel, !showingStoreOffer else { return }
        #else
        guard canWork, !isBusy, !isCropping, !isPresentingFilePanel else { return }
        #endif
        let targets = selectedSamples
        guard !targets.isEmpty else {
            presentAlert(title: L10n.tr("无法批量导出"), message: ExportError.noSamplesSelected.localizedDescription)
            return
        }
        let panel = NSOpenPanel()
        panel.title = L10n.tr("选择批量导出目标文件夹")
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = L10n.tr("导出到此文件夹")
        guard runModalFilePanel(panel) == .OK, canWork, !isBusy, !isCropping, let dir = panel.url else { return }

        var snap = settings
        snap.sanitize()
        let opts = batchOptions
        if selectionHasBrightfield { lastBatchOptions[opts.forceUnifiedScale] = opts }
        let rois = shareROIAcrossSamples ? [:] : roisBySample
        let sROI = shareROIAcrossSamples ? sharedROI : nil

        isBusy = true
        busyProgress = 0
        canCancelBusy = true
        busyLabel = L10n.fmt("正在批量导出 %lld 个样本…", targets.count)
        showBatchExportSheet = false

        batchExportTask = Task.detached(priority: .userInitiated) {
            do {
                let scoped = dir.startAccessingSecurityScopedResource()
                defer { if scoped { dir.stopAccessingSecurityScopedResource() } }
                let result = try Exporter.batchExportWithProgress(
                    samples: targets,
                    settings: snap,
                    roisBySample: rois,
                    sharedROI: sROI,
                    options: opts,
                    to: dir,
                    isCancelled: { Task.isCancelled },
                    onProgress: { done, total in
                        Task { @MainActor in
                            guard self.isBusy else { return }
                            self.busyProgress = Double(done) / Double(max(total, 1))
                            if self.canCancelBusy {
                                self.busyLabel = L10n.fmt("正在批量导出（%lld / %lld）…", done, total)
                            }
                        }
                    }
                )
                await MainActor.run {
                    self.batchExportTask = nil
                    self.isBusy = false
                    self.busyProgress = nil
                    self.canCancelBusy = false
                    self.busyLabel = ""
                    if result.cancelled {
                        let msg = L10n.fmt(
                            "已取消批量导出：保留已生成的 %lld 个文件 → %@", result.written, dir.lastPathComponent)
                        self.statusBanner = msg
                        if !self.canWork && result.written > 0 {
                            self.presentAlert(title: L10n.tr("批量导出已中止"), message: msg)
                        }
                    } else {
                        self.statusBanner = L10n.fmt(
                            "批量导出完成：共生成 %lld 个文件 → %@", result.written, dir.lastPathComponent)
                    }
                }
            } catch {
                await MainActor.run {
                    self.batchExportTask = nil
                    self.isBusy = false
                    self.busyProgress = nil
                    self.canCancelBusy = false
                    self.busyLabel = ""
                    self.presentAlert(title: L10n.tr("批量导出失败"), message: error.localizedDescription)
                }
            }
        }
    }

    func copyROICSVToClipboard(selected: Bool = false, to pasteboard: NSPasteboard = .general) {
        guard canWork else { return }
        let targets = selected ? selectedSamples : (activeSample.map { [$0] } ?? [])
        guard !targets.isEmpty else { return }
        var snap = currentImageSettings
        snap.sanitize()
        var lines = ["Sample\tExposure_ms\tPixels\tTotalCounts\tNetAboveMin\tMean\tMax\tPopulationSD"]
        let labels = ImageRenderer.disambiguatedDisplayLabels(for: targets)
        var exportedCount = 0
        for s in targets {
            let roi = shareROIAcrossSamples ? sharedROI : roisBySample[s.id]
            if let r = roi, let st = ImageRenderer.computeROIStats(sample: s, roi: r, settings: snap) {
                let expStr = s.exposureMs.map(String.init) ?? ""
                let sampleLabel = labels[s.id] ?? s.displayName
                lines.append(
                    "\(Exporter.escapeTSV(sampleLabel))\t\(expStr)\t\(st.pixelCount)\t\(String(format: "%.1f", st.totalCounts))\t\(String(format: "%.1f", st.netTotalAboveMin))\t\(String(format: "%.2f", st.mean))\t\(st.maxVal)\t\(String(format: "%.2f", st.stdDev))"
                )
                exportedCount += 1
            }
        }
        guard exportedCount > 0 else {
            presentAlert(
                title: L10n.tr("无法复制 ROI"),
                message: selected ? L10n.tr("勾选的样本中没有有效 ROI。") : L10n.tr("当前样本没有有效 ROI。")
            )
            return
        }
        guard canWork else { return }
        pasteboard.clearContents()
        guard pasteboard.setString(lines.joined(separator: "\n"), forType: .string) else {
            presentAlert(title: L10n.tr("无法复制 ROI"), message: L10n.tr("未能写入剪贴板，请重试。"))
            return
        }
        statusBanner = selected
            ? L10n.fmt("已复制勾选样本的 ROI 表格（%lld/%lld 个样本有有效 ROI）", exportedCount, targets.count)
            : L10n.fmt("已复制当前样本的 ROI 表格：%@", targets[0].displayName)
    }
}
