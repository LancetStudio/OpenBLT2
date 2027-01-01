import AppKit
import SwiftUI

@main
struct VerifyWorkspace {
    static func verifyCropGeometry() {
        // The image fills only part of the canvas and is drawn at half size.
        let image = CGRect(x: 35, y: 82, width: 400, height: 300)
        let initial = ImageCrop(left: 0.1, right: 0.2, top: 0.1, bottom: 0.2)
        let start = CropSelection(width: 800, height: 600, crop: initial)
        let box = start.rect(in: image)
        precondition(box == CGRect(x: 75, y: 112, width: 280, height: 210))
        precondition(CropDrag(start, image: image, point: .zero) == nil)
        for x in [box.minX, box.midX, box.maxX] {
            for y in [box.minY, box.midY, box.maxY] {
                let drag = CropDrag(start, image: image, point: CGPoint(x: x, y: y))!
                let move = x == box.midX && y == box.midY
                let crop = drag.translated(by: CGSize(width: 13, height: -9))
                let result = CropSelection(width: 800, height: 600, crop: crop)
                precondition(result[.left] == (move || x == box.minX ? 106 : 80))
                precondition(result[.right] == (move || x == box.maxX ? 134 : 160))
                precondition(result[.top] == (move || y == box.minY ? 42 : 60))
                precondition(result[.bottom] == (move || y == box.maxY ? 138 : 120))
                precondition(drag.translated(by: .zero) == initial)
            }
        }
        let move = CropDrag(start, image: image, point: CGPoint(x: box.midX, y: box.midY))!
        let moved = move.translated(by: CGSize(width: 900, height: -900))
        precondition(moved.pixelRect(width: 800, height: 600) == (240, 0, 560, 420))
        let left = start.changing(.left, to: .max)
        precondition(left.pixelRect(width: 800, height: 600) == (624, 60, 16, 420))
        precondition(start.changing(.bottom, to: -10).bottom == 0)
        precondition(start.changing(.right, to: 97).pixelRect(width: 800, height: 600) == (80, 60, 623, 420))
        precondition(start.changing(.top, to: 61).pixelRect(width: 800, height: 600) == (80, 61, 560, 419))
        precondition(ImageCrop.centered.pixelRect(width: 1344, height: 1100) == (188, 66, 968, 968))
        precondition(left.pixelRect(width: 8, height: 12) == (0, 0, 8, 12))
        let smaller = CropSelection(width: 80, height: 60, crop: left)
        let expanded = smaller.changing(.left, to: 1)
        precondition(expanded.pixelRect(width: 80, height: 60) == (1, 6, 77, 42))
        print("PASS: eight crop handles, move, limits, pixel inputs and centered preset")
    }

    @MainActor static func main() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        verifyCropGeometry()
        let files = FileManager.default
        let dir = files.temporaryDirectory.appendingPathComponent("OpenBLT2-\(UUID())", isDirectory: true)
        try files.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: dir) }
        let state = AppState()
        func load(_ urls: [URL]) async throws {
            state.openURLs(urls)
            for _ in 0..<500 {
                if !state.isBusy && state.activeCGImage != nil { return }
                try await Task.sleep(for: .milliseconds(10))
            }
            preconditionFailure("Workspace did not finish loading")
        }
        func write(_ url: URL, _ value: UInt16, size: Int = 128) throws {
            var data = [UInt16](repeating: value, count: size * size)
            data[0] = 20
            try Exporter.writeRaw16TIFF(pixels: data, width: size, height: size, to: url)
        }
        let raw = dir.appendingPathComponent("A_luminescence_raw16.tiff")
        let bright = dir.appendingPathComponent("A_brightfield_raw16.tiff")
        let b = dir.appendingPathComponent("B_luminescence_raw16.tif")
        let bad = dir.appendingPathComponent("Broken.blt2")
        let roi = ROIRegion(shape: .rectangle, pixelRect: CGRect(x: 10, y: 10, width: 40, height: 40))
        state.openURLs([dir])
        for _ in 0..<500 {
            if !state.isBusy { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        precondition(state.samples.isEmpty && state.statusBanner?.contains("未找到") == true)
        try write(raw, 1000)
        try await load([raw])
        let first = state.samples[0].id
        state.setActiveROI(roi)
        precondition(state.activeROIStats?.mean == 1000 && state.displayMode == .luminescence)
        state.setCrop(.centered)
        let baseline = state.settings
        state.activeTool = .ellipse
        state.zoomScale = 2
        state.beginCrop()
        state.setCrop(.full)
        precondition(state.previewSettings.crop == .full && state.settings == baseline)
        state.finishCrop(apply: false)
        precondition(!state.isCropping && state.settings == baseline && state.previewSettings.crop == .centered)
        state.beginCrop()
        state.setCrop(ImageCrop(left: 0.5, right: 0.125, top: 0.25, bottom: 0.125))
        precondition(state.currentImageSettings.crop == .centered && state.previewSettings.crop == .full)
        state.finishCrop(apply: true)
        precondition(state.currentImageSettings.cropPixelRect(width: 128, height: 128) == (64, 32, 48, 80))
        precondition(state.activeROI == roi && state.activeROIStats?.mean == 1000)
        precondition(state.activeTool == .ellipse && state.zoomScale == 2 && !state.isCropping)
        state.setCrop(.full)
        state.activeTool = .none
        state.zoomScale = 1
        state.showBatchOptions()
        precondition(!state.batchOptions.requiresBrightfield && state.batchOptions.hasOutput)
        state.showBatchExportSheet = false
        try write(bright, 500)
        try await load([dir])
        precondition(state.samples.count == 1 && state.activeSampleID == first && state.activeROI == roi)
        precondition(state.activeSample?.brightfield?.last == 500 && state.displayMode == .overlay)
        // This temporary directory can be traversed but not listed, as with a file-only grant.
        do {
            try files.setAttributes([.posixPermissions: 0o300], ofItemAtPath: dir.path)
            defer { try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path) }
            try await load([raw])
            precondition(state.activeSample?.retainedBrightfield == true && state.activeSample?.brightfield?.last == 500)
            try write(raw, 2000)
            try await load([raw])
            precondition(state.activeSample?.brightfield == nil && state.activeROIStats?.mean == 2000)
        }
        try await load([raw, bright])
        precondition(state.activeSample?.brightfield != nil && state.activeSample?.retainedBrightfield == false)
        try files.removeItem(at: bright)
        try await load([raw])
        precondition(state.activeSample?.brightfield == nil)
        try write(bright, 500)
        try write(raw, 3000)
        try Data([0]).write(to: bad)
        try await load([raw, bright, bad])
        precondition(state.activeROIStats?.mean == 3000 && state.errorMessage?.contains("Broken.blt2") == true)
        state.errorMessage = nil
        state.settings.useUnifiedScale = false
        state.showBatchOptions()
        precondition(!state.batchOptions.exportGrid && !state.batchOptions.exportColorbar)
        state.showBatchExportSheet = false
        state.settings.useUnifiedScale = true
        state.showBatchOptions()
        precondition(state.batchOptions.exportGrid && state.batchOptions.exportColorbar)
        state.batchOptions.exportRaw16TIFF = true
        state.configureBatch(unified: false)
        state.configureBatch(unified: true)
        precondition(state.batchOptions.exportGrid && state.batchOptions.exportRaw16TIFF)
        state.showBatchExportSheet = false
        try write(b, 2000)
        try await load([b])
        let second = state.activeSampleID!
        state.displayMode = .cutout
        state.displayMode = .brightfield
        precondition(state.displayMode == .cutout && state.settings.displayMode == .cutout)
        state.settings.displayMode = .overlay
        state.selectedSampleIDs = [first]
        state.viewMode = .grid
        state.beginCrop()
        state.setCrop(.centered)
        state.finishCrop(apply: true)
        precondition(state.viewMode == .grid && state.displaySettings.crop == .centered)
        state.setCrop(.full)
        precondition(state.displayMode == .overlay && state.currentImageSettings.displayMode == .luminescence)
        precondition(ImageRenderer.renderSample(state.activeSample!, settings: state.currentImageSettings) != nil)
        state.selectedSampleIDs = Set(state.samples.map(\.id))
        precondition(state.displayMode == .luminescence && state.currentImageSettings.displayMode == .luminescence)
        state.activeSampleID = first
        state.selectedSampleIDs = []
        precondition(state.displayMode == .luminescence && state.currentImageSettings.displayMode == .overlay)
        precondition(ImageRenderer.renderSample(state.activeSample!, settings: state.currentImageSettings) != nil)
        state.activeSampleID = second
        state.viewMode = .single
        state.selectedSampleIDs = [first]
        state.setActiveROI(roi)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        state.copyROICSVToClipboard(to: board)
        let current = board.string(forType: .string)!
        precondition(current.contains("\nB_") && !current.contains("\nA_"))
        state.copyROICSVToClipboard(selected: true, to: board)
        let selected = board.string(forType: .string)!
        precondition(selected.contains("\nA_") && !selected.contains("\nB_"))
        func footer(_ text: String) -> Data {
            state.statusBanner = text
            let view = StatusFooterView(state: state).frame(width: 720, height: 140)
            return SwiftUI.ImageRenderer(content: view).cgImage!.dataProvider!.data! as Data
        }
        precondition(footer("已复制当前样本") != footer("已导出图像"))
        try write(raw, 5000, size: 64)
        try await load([raw])
        precondition(state.activeROI == nil && state.errorMessage?.contains("尺寸") == true)

        // Verify grid mode does not overwrite single-view unified scale preference.
        state.errorMessage = nil
        state.viewMode = .single
        state.settings.useUnifiedScale = false
        state.viewMode = .grid
        precondition(state.effectiveUseUnifiedScale == true && state.settings.useUnifiedScale == false)
        state.applyPreset(minVal: 700, maxVal: 12000)
        precondition(state.settings.useUnifiedScale == false && state.settings.scaleMax == 12000)
        state.viewMode = .single
        precondition(state.effectiveUseUnifiedScale == false && state.settings.useUnifiedScale == false)

        // Verify integer ROI translation preserves exact fractional bounds and sampled pixel count.
        let sample64 = state.activeSample!
        let fracROI = ROIRegion(shape: .ellipse, pixelRect: CGRect(x: 10.25, y: 12.75, width: 16.5, height: 14.5))
        let movedROI = AppState.translateROI(fracROI, dx: 5, dy: -3, width: sample64.width, height: sample64.height)
        precondition(movedROI.pixelRect.minX == 15.25 && movedROI.pixelRect.minY == 9.75)
        precondition(movedROI.pixelRect.width == 16.5 && movedROI.pixelRect.height == 14.5)
        let sBefore = ImageRenderer.computeROIStats(sample: sample64, roi: fracROI, settings: state.currentImageSettings)!
        let sAfter = ImageRenderer.computeROIStats(sample: sample64, roi: movedROI, settings: state.currentImageSettings)!
        precondition(sBefore.pixelCount == sAfter.pixelCount)

        // Verify shared ROI is preserved when re-enabling sharing, and explicit replace works.
        let localROI = ROIRegion(shape: .rectangle, pixelRect: CGRect(x: 2, y: 2, width: 10, height: 10))
        state.setActiveROI(localROI)
        state.setShareROIAcrossSamples(true)
        precondition(state.sharedROI == localROI)
        let otherShared = ROIRegion(shape: .rectangle, pixelRect: CGRect(x: 20, y: 20, width: 12, height: 12))
        state.setActiveROI(otherShared)
        state.setShareROIAcrossSamples(false)
        precondition(state.activeROI == localROI)
        state.setShareROIAcrossSamples(true)
        precondition(state.activeROI == otherShared && state.sharedROI == otherShared)
        state.replaceSharedROIWithActive()
        precondition(state.sharedROI == localROI)

        // Verify manual sample reordering, sorting, and undo/redo of sample order.
        let initialOrder = state.samples.map(\.id)
        precondition(initialOrder.count == 2)
        state.moveSamples(fromOffsets: IndexSet(integer: 1), toOffset: 0)
        precondition(state.samples.map(\.id) == Array(initialOrder.reversed()))
        precondition(state.selectedSamples.map(\.id) == state.samples.filter { state.selectedSampleIDs.contains($0.id) }.map(\.id))
        state.undo()
        precondition(state.samples.map(\.id) == initialOrder)
        state.redo()
        precondition(state.samples.map(\.id) == Array(initialOrder.reversed()))
        state.moveSample(state.samples[0].id, delta: 1)
        precondition(state.samples.map(\.id) == initialOrder)
        state.sortSamplesByName()
        precondition(state.samples.map(\.displayName) == state.samples.map(\.displayName).sorted {
            $0.localizedStandardCompare($1) == .orderedAscending
        })

        // Verify leaving ROI tab or hiding inspector resets activeTool without losing activeROI.
        state.openROIMeasurement()
        precondition(state.inspectorTab == .roi && state.inspectorVisible)
        state.activeTool = .ellipse
        let savedROI = state.activeROI
        precondition(savedROI != nil)
        state.inspectorTab = .scale
        precondition(state.activeTool == .none && state.activeROI == savedROI)
        state.openROIMeasurement()
        state.activeTool = .rectangle
        state.inspectorVisible = false
        precondition(state.activeTool == .none && state.activeROI == savedROI)
        state.inspectorVisible = true

        // Verify undo/redo for ROI and crop, and that clearAllSamples resets crop.
        state.setCrop(.centered)
        precondition(state.settings.crop == .centered && state.canUndo)
        state.undo()
        precondition(state.settings.crop == .full && state.canRedo)
        state.redo()
        precondition(state.settings.crop == .centered)

        // Verify resized re-import prunes invalidated per-sample ROI from undo history AND preserves later crop action name.
        state.clearAllSamples()
        try write(raw, 1000, size: 128)
        try await load([raw])
        let bigROI = ROIRegion(shape: .rectangle, pixelRect: CGRect(x: 80, y: 80, width: 40, height: 40))
        state.setActiveROI(bigROI)
        state.setCrop(.centered)
        try write(raw, 2000, size: 64)
        try await load([raw])
        precondition(state.activeROI == nil)
        precondition(state.undoActionName == L10n.tr("裁切"), "Undo actionName corrupted after resize: \(state.undoActionName ?? "nil")")
        state.undo()
        precondition(state.settings.crop == .full && state.activeROI == nil, "Undo resurrected invalidated ROI after resize!")

        // Verify resized re-import after importing a second sample leaves no no-op undo entries.
        state.clearAllSamples()
        try write(raw, 1000, size: 128)
        try await load([raw])
        state.setActiveROI(ROIRegion(shape: .rectangle, pixelRect: CGRect(x: 10, y: 10, width: 30, height: 30)))
        try write(b, 1500, size: 64)
        try await load([b])
        try write(raw, 2000, size: 64)
        try await load([raw])
        precondition(!state.canUndo, "No-op undo entry survived after multi-sample resize reload!")

        // Verify entering beginCrop() from Grid view with crop == .full renders full frame instead of spinning forever.
        state.viewMode = .grid
        state.activeSampleID = state.samples.last!.id
        precondition(state.activeRenderedFrame == nil)
        state.beginCrop()
        for _ in 0..<200 {
            if state.activeRenderedFrame != nil { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        precondition(state.activeRenderedFrame != nil, "beginCrop() from Grid with crop == .full never rendered!")
        state.finishCrop(apply: false)
        state.viewMode = .single

        // Verify removeSample prunes deleted sample's ROI from undo history (no zombie ROI).
        let remID = state.activeSampleID!
        state.setActiveROI(ROIRegion(shape: .rectangle, pixelRect: CGRect(x: 4, y: 4, width: 20, height: 20)))
        state.setActiveROI(ROIRegion(shape: .rectangle, pixelRect: CGRect(x: 10, y: 10, width: 20, height: 20)))
        state.removeSample(remID)
        state.undo()
        precondition(state.roisBySample[remID] == nil, "Undo resurrected zombie ROI after removeSample!")

        // Verify mixed-resolution shared ROI does not jump on unrelated axis nudge OR single-axis numeric edit.
        let outOfBoundsROI = ROIRegion(shape: .rectangle, pixelRect: CGRect(x: 450.25, y: 10, width: 100.5, height: 20))
        let nudgedMixed = AppState.translateROI(outOfBoundsROI, dx: 0, dy: 1, width: 512, height: 512)
        precondition(nudgedMixed.pixelRect.minX == 450.25 && nudgedMixed.pixelRect.minY == 11, "Unexpected jump on mixed-res ROI")
        state.setShareROIAcrossSamples(true)
        state.setActiveROI(outOfBoundsROI)
        state.updateActiveROICoordinate(.y, to: 15)
        precondition(state.sharedROI?.pixelRect.minX == 450.25 && state.sharedROI?.pixelRect.minY == 15
            && state.sharedROI?.pixelRect.width == 100.5, "Single-axis numeric edit altered untouched shared ROI X/W!")
        state.setShareROIAcrossSamples(false)

        // Verify keyboard/numeric ROI creation, nudge, and resize helpers.
        state.createDefaultROI(.ellipse)
        precondition(state.activeROI?.shape == .ellipse && state.activeROIStats != nil)
        let beforeNudge = state.activeROI!.pixelRect
        state.nudgeActiveROI(dx: 2, dy: -1)
        precondition(state.activeROI!.pixelRect.minX == beforeNudge.minX + 2 && state.activeROI!.pixelRect.minY == beforeNudge.minY - 1)
        state.updateActiveROIRect(x: 5, y: 6, width: 20, height: 18)
        precondition(state.activeROI!.pixelRect == CGRect(x: 5, y: 6, width: 20, height: 18))

        // Verify batch sheet preserves exportOverlayWithScale across unified toggles.
        state.showBatchOptions()
        state.batchOptions.exportOverlayWithScale = true
        state.configureBatch(unified: false)
        state.configureBatch(unified: true)
        precondition(state.batchOptions.exportOverlayWithScale == true, "Toggling unified dropped composite selection")
        state.showBatchExportSheet = false

        // Verify 1x1 tiny image default ROI stays in bounds and yields 1 sampled pixel for both rectangle and ellipse.
        let tinyURL = dir.appendingPathComponent("Tiny1x1_luminescence_raw16.tif")
        try Exporter.writeRaw16TIFF(pixels: [4200], width: 1, height: 1, to: tinyURL)
        try await load([tinyURL])
        for shape: ROIShape in [.ellipse, .rectangle] {
            state.createDefaultROI(shape)
            precondition(state.activeROI?.pixelRect == CGRect(x: 0, y: 0, width: 1, height: 1), "1x1 default ROI out of bounds: \(String(describing: state.activeROI))")
            precondition(state.activeROIStats?.pixelCount == 1 && state.activeROIStats?.mean == 4200, "1x1 default ROI had zero sampled pixels!")
            // BLT-02: numeric ROI edits must allow 1x1 dimensions on tiny images instead of forcing minimum 2.
            state.updateActiveROICoordinate(.width, to: 1)
            state.updateActiveROICoordinate(.height, to: 1)
            state.updateActiveROIRect(x: 0, y: 0, width: 1, height: 1)
            precondition(state.activeROI?.pixelRect == CGRect(x: 0, y: 0, width: 1, height: 1), "BLT-02: 1x1 numeric edit failed")
        }

        // Verify bilingual language switching API, cached bundle override invalidation, and cached DateFormatter.
        precondition(L10n.resolvedLocalization(for: .english) == "en")
        precondition(L10n.resolvedLocalization(for: .zhHans) == "zh-Hans")
        precondition(L10n.resolvedLocalization(for: .system, systemLanguages: ["en-US"]) == "en")
        precondition(L10n.resolvedLocalization(for: .system, systemLanguages: ["zh-Hans-CN"]) == "zh-Hans")
        do {
            let l10nBundleA = dir.appendingPathComponent("L10nCacheA.bundle", isDirectory: true)
            let l10nBundleB = dir.appendingPathComponent("L10nCacheB.bundle", isDirectory: true)
            for (bundleRoot, enLabel, zhLabel) in [
                (l10nBundleA, "ROI Width A", "ROI 宽度 A"),
                (l10nBundleB, "ROI Width B", "ROI 宽度 B"),
            ] {
                let enDir = bundleRoot.appendingPathComponent("en.lproj", isDirectory: true)
                let zhDir = bundleRoot.appendingPathComponent("zh-Hans.lproj", isDirectory: true)
                try files.createDirectory(at: enDir, withIntermediateDirectories: true)
                try files.createDirectory(at: zhDir, withIntermediateDirectories: true)
                try "\"ROI 宽度\" = \"\(enLabel)\";\n".write(
                    to: enDir.appendingPathComponent("Localizable.strings"), atomically: true, encoding: .utf8)
                try "\"ROI 宽度\" = \"\(zhLabel)\";\n".write(
                    to: zhDir.appendingPathComponent("Localizable.strings"), atomically: true, encoding: .utf8)
            }
            defer { L10n.setBundleOverride(nil) }
            L10n.setBundleOverride(Bundle(url: l10nBundleA))
            precondition(L10n.tr("ROI 宽度", language: .english) == "ROI Width A")
            precondition(L10n.tr("ROI 宽度", language: .zhHans) == "ROI 宽度 A")
            precondition(L10n.activeBundle(for: .english) === L10n.activeBundle(for: .english))
            L10n.setBundleOverride(Bundle(url: l10nBundleB))
            precondition(L10n.tr("ROI 宽度", language: .english) == "ROI Width B",
                         "L10n bundle cache did not invalidate on setBundleOverride")
            precondition(L10n.tr("ROI 宽度", language: .zhHans) == "ROI 宽度 B")
        }
        let sampleDate = Date(timeIntervalSince1970: 1_800_000_000)
        let enDate = L10n.formatDate(sampleDate, language: .english)
        let zhDate = L10n.formatDate(sampleDate, language: .zhHans)
        precondition(!enDate.isEmpty && !zhDate.isEmpty && enDate == L10n.formatDate(sampleDate, language: .english))

        // BLT-11: Repeated oversized width edits on shared ROI do not creep past image dimensions,
        // and single-file export guard rejects overwriting currently loaded source files.
        state.clearAllSamples()
        let tiny2x2 = dir.appendingPathComponent("Tiny2x2_luminescence_raw16.tif")
        try Exporter.writeRaw16TIFF(pixels: [100, 200, 300, 400], width: 2, height: 2, to: tiny2x2)
        try await load([tiny2x2])
        state.setShareROIAcrossSamples(true)
        state.setActiveROI(ROIRegion(shape: .rectangle, pixelRect: CGRect(x: 1, y: 0, width: 1, height: 1)))
        for _ in 0..<4 {
            state.updateActiveROICoordinate(.width, to: 20)
        }
        precondition(state.sharedROI?.pixelRect.width == 2,
                     "BLT-11: shared ROI width crept to \(state.sharedROI?.pixelRect.width ?? -1)")
        precondition(!state.canExportSingleFile(to: tiny2x2),
                     "BLT-11: single-file export allowed overwriting loaded source TIFF")
        precondition(state.canExportSingleFile(to: dir.appendingPathComponent("Tiny2x2_overlay.tif")),
                     "BLT-11: single-file export falsely rejected distinct destination")
        state.setShareROIAcrossSamples(false)

        // P1-1 & P2-1: Modal sheet guards (beginCrop/setCrop/openROIMeasurement blocked during BatchExportSheet)
        // and batchGridDisplayMode rejects brightfield-requiring modes when !selectionHasBrightfield.
        precondition(!state.selectionHasBrightfield)
        state.showBatchOptions()
        precondition(state.showBatchExportSheet && state.isModalSheetPresented)
        state.beginCrop()
        precondition(!state.isCropping, "P1-1: beginCrop() entered crop mode while BatchExportSheet was presented")
        let cropBeforeModal = state.settings.crop
        state.setCrop(.centered)
        precondition(state.settings.crop == cropBeforeModal, "P1-1: setCrop() mutated crop while BatchExportSheet was presented")
        state.inspectorTab = .scale
        state.openROIMeasurement()
        precondition(state.inspectorTab == .scale, "P1-1: openROIMeasurement() ran while BatchExportSheet was presented")

        state.configureBatch(unified: true)
        precondition(state.batchOptions.exportGrid)
        state.batchGridDisplayMode = .cutout
        precondition(state.batchOptions.gridDisplayMode == .cutout && state.batchGridDisplayMode == .cutout)
        state.batchGridDisplayMode = .overlay
        precondition(state.batchOptions.gridDisplayMode == .cutout && !state.batchOptions.requiresBrightfield,
                     "P2-1: batchGridDisplayMode accepted .overlay without brightfield")
        state.batchGridDisplayMode = .brightfield
        precondition(state.batchOptions.gridDisplayMode == .cutout && !state.batchOptions.requiresBrightfield,
                     "P2-1: batchGridDisplayMode accepted .brightfield without brightfield")
        state.batchGridDisplayMode = .luminescence
        precondition(state.batchOptions.gridDisplayMode == .luminescence)
        state.batchOptions.gridDisplayMode = .overlay
        precondition(state.batchGridDisplayMode == .luminescence,
                     "P2-1: batchGridDisplayMode getter did not fall back when brightfield is missing")
        state.batchGridDisplayMode = .luminescence
        state.showBatchExportSheet = false
        state.isBusy = true
        state.beginCrop()
        precondition(!state.isCropping, "P1-1: beginCrop() entered crop mode while busy")
        state.isBusy = false

        // P3-3: All-65535 saturated TIFF keeps autoRange intact when importing subsequent samples.
        state.clearAllSamples()
        let sat2x2 = dir.appendingPathComponent("Sat2x2_luminescence_raw16.tif")
        try Exporter.writeRaw16TIFF(pixels: [65535, 65535, 65535, 65535], width: 2, height: 2, to: sat2x2)
        try await load([sat2x2])
        precondition(state.settings.scaleMin == 65534 && state.settings.scaleMax == 65535,
                     "P3-3: saturated TIFF scale mismatch (\(state.settings.scaleMin)-\(state.settings.scaleMax))")
        try await load([tiny2x2])
        precondition(state.settings.scaleMin == 100 && state.settings.scaleMax == 65535,
                     "P3-3: saturated TIFF broke autoRange on subsequent import (\(state.settings.scaleMin)-\(state.settings.scaleMax))")

        // Codex #7 (P2): openURLs queues while BatchExportSheet is open and only flushes once dismissed.
        state.clearAllSamples()
        let batchA = dir.appendingPathComponent("BatchA_luminescence_raw16.tif")
        let batchB = dir.appendingPathComponent("BatchB_luminescence_raw16.tif")
        try write(batchA, 1000, size: 64)
        try write(batchB, 2000, size: 64)
        try await load([batchA])
        let initialSelection = state.selectedSampleIDs
        precondition(state.samples.count == 1 && initialSelection.count == 1)

        state.showBatchOptions()
        precondition(state.showBatchExportSheet && state.isModalSheetPresented)
        state.openURLs([batchB])
        try await Task.sleep(for: .milliseconds(80))
        precondition(!state.isBusy, "Codex #7: openURLs imported immediately while BatchExportSheet was presented")
        precondition(state.samples.count == 1 && state.selectedSampleIDs == initialSelection,
                     "Codex #7: BatchExportSheet sample set was mutated while modal sheet was open")

        // Even if another busy flag settles while the sheet stays open, pending URLs must stay queued.
        state.isBusy = true
        state.isBusy = false
        try await Task.sleep(for: .milliseconds(80))
        precondition(!state.isBusy && state.samples.count == 1 && state.selectedSampleIDs == initialSelection,
                     "Codex #7: flushPendingURLs flushed while BatchExportSheet was still presented")

        // Dismissing BatchExportSheet flushes the queued URLs automatically.
        state.showBatchExportSheet = false
        for _ in 0..<500 {
            if !state.isBusy && state.samples.count == 2 && state.activeCGImage != nil { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        precondition(!state.isBusy && state.samples.count == 2,
                     "Codex #7: queued openURLs did not flush after BatchExportSheet dismissed")
        precondition(state.selectedSampleIDs.count == 2,
                     "Codex #7: flushed sample was not selected after BatchExportSheet dismissed")

        // P2-2: CropCard edge input must not mutate cropDraft when beginCrop() is rejected (modal sheet or busy).
        let cropSample = state.activeSample!
        let cropSel = CropSelection(width: cropSample.width, height: cropSample.height, crop: state.settings.crop)
        state.showBatchOptions()
        precondition(!state.acceptsFileDrop, "Drop guard must reject while modal sheet is presented")
        let appliedDuringModal = CropCard.applyEdgeChange(side: .left, pixels: 8, selection: cropSel, to: state)
        precondition(!appliedDuringModal && !state.isCropping && state.cropDraft == nil,
                     "P2-2: CropCard edge input mutated cropDraft while modal sheet blocked beginCrop()")
        state.showBatchExportSheet = false
        state.isBusy = true
        precondition(!state.acceptsFileDrop, "Drop guard must reject while busy")
        let appliedWhileBusy = CropCard.applyEdgeChange(side: .left, pixels: 8, selection: cropSel, to: state)
        precondition(!appliedWhileBusy && !state.isCropping && state.cropDraft == nil,
                     "P2-2: CropCard edge input mutated cropDraft while busy blocked beginCrop()")
        state.isBusy = false
        precondition(state.acceptsFileDrop, "Drop guard should allow drop when idle")
        let appliedIdle = CropCard.applyEdgeChange(side: .left, pixels: 8, selection: cropSel, to: state)
        precondition(appliedIdle && state.isCropping && state.cropDraft != nil,
                     "P2-2: CropCard edge input failed to start crop when idle")
        precondition(CropSelection(width: cropSample.width, height: cropSample.height, crop: state.cropDraft!)[.left] == 8,
                     "P2-2: CropCard edge input did not apply requested left inset")
        precondition(!state.acceptsFileDrop, "Drop guard must reject while cropping")
        state.finishCrop(apply: false)
        precondition(!state.isCropping && state.cropDraft == nil && state.acceptsFileDrop)

        // Zoom percentage rounding (avoid IEEE-754 truncation like 1.15 * 100 = 114.99999999999999 -> 114%).
        state.zoomScale = 1.15
        precondition(state.zoomPercent == 115, "Zoom percentage truncated: got \(state.zoomPercent)")
        state.zoomScale = 0.996
        precondition(state.zoomPercent == 100, "Zoom percentage did not round: got \(state.zoomPercent)")
        state.resetZoom()
        precondition(state.zoomPercent == 100)

        // Sidebar minimum width accommodates English "Deselect All" + "Clear" without truncation.
        state.sidebarVisible = true
        state.inspectorVisible = true
        precondition(state.minimumWindowWidth == 1014, "Unexpected minimumWindowWidth: \(state.minimumWindowWidth)")
        state.sidebarVisible = false
        precondition(state.minimumWindowWidth == 790)
        state.sidebarVisible = true

        // Extreme wide/thin colorbar width cap in renderSampleWithColorbar.
        let wideThin = BLT2Sample(
            id: UUID(), url: dir.appendingPathComponent("WideThin.tif"), sourceFormat: "TIFF",
            displayName: "WideThin", modelName: "TIFF", serialNumber: "", softwareVersion: "",
            width: 4000, height: 64, brightfield: nil, bfNativeMin: 0, bfNativeMax: 65535,
            luminescence: [UInt16](repeating: 3000, count: 4000 * 64),
            lumNativeMin: 0, lumNativeMax: 10000, lumActualMin: 3000, lumActualMax: 3000,
            exposureMs: nil, bfExposureMs: nil
        )
        var wideBarSettings = RenderSettings()
        wideBarSettings.displayMode = .luminescence
        let wideThinImg = ImageRenderer.renderSampleWithColorbar(wideThin, settings: wideBarSettings)
        precondition(wideThinImg != nil && wideThinImg!.height == 260 && wideThinImg!.width == 4000 + 260,
                     "Wide/thin colorbar width not capped: \(wideThinImg?.width ?? -1)x\(wideThinImg?.height ?? -1)")
        let wideMedium = BLT2Sample(
            id: UUID(), url: dir.appendingPathComponent("WideMed.tif"), sourceFormat: "TIFF",
            displayName: "WideMed", modelName: "TIFF", serialNumber: "", softwareVersion: "",
            width: 4000, height: 800, brightfield: nil, bfNativeMin: 0, bfNativeMax: 65535,
            luminescence: [UInt16](repeating: 3000, count: 4000 * 800),
            lumNativeMin: 0, lumNativeMax: 10000, lumActualMin: 3000, lumActualMax: 3000,
            exposureMs: nil, bfExposureMs: nil
        )
        let wideMedImg = ImageRenderer.renderSampleWithColorbar(wideMedium, settings: wideBarSettings)
        precondition(wideMedImg != nil && wideMedImg!.height == 800 && wideMedImg!.width == 4000 + 360,
                     "Wide 4000x800 colorbar cap mismatch: \(wideMedImg?.width ?? -1)x\(wideMedImg?.height ?? -1)")
        let standardBLT = BLT2Sample(
            id: UUID(), url: dir.appendingPathComponent("StdBLT.tif"), sourceFormat: "TIFF",
            displayName: "StdBLT", modelName: "TIFF", serialNumber: "", softwareVersion: "",
            width: 1344, height: 1100, brightfield: nil, bfNativeMin: 0, bfNativeMax: 65535,
            luminescence: [UInt16](repeating: 3000, count: 1344 * 1100),
            lumNativeMin: 0, lumNativeMax: 10000, lumActualMin: 3000, lumActualMax: 3000,
            exposureMs: nil, bfExposureMs: nil
        )
        let stdImg = ImageRenderer.renderSampleWithColorbar(standardBLT, settings: wideBarSettings)
        precondition(stdImg != nil && stdImg!.height == 1100 && stdImg!.width == 1344 + 295,
                     "Standard 1344x1100 colorbar width altered: \(stdImg?.width ?? -1)x\(stdImg?.height ?? -1)")

        // Lock-cached NumberFormatter in formatTickValue stays consistent across concurrent detached tasks.
        let expected15000 = ImageRenderer.formatTickValue(15000, scientific: false)
        precondition(!expected15000.isEmpty && ImageRenderer.formatTickValue(15000, scientific: true) == "1.5×10⁴")
        await withTaskGroup(of: Bool.self) { group in
            for i in 0..<16 {
                group.addTask {
                    let s = ImageRenderer.formatTickValue(Double(15000 + (i % 2) * 0), scientific: false)
                    return s == expected15000
                }
            }
            for await ok in group {
                precondition(ok, "Concurrent formatTickValue mismatch")
            }
        }

        // DisplayMode.luminescence.segmentTitle uses the concise segment key ("发光段标签").
        precondition(DisplayMode.luminescence.segmentTitle == L10n.tr("发光段标签", defaultValue: "发光"))

        // Root window alert state persists until cleared.
        state.presentAlert(title: L10n.tr("批量导出已中止"), message: "partial")
        precondition(state.alertTitle == L10n.tr("批量导出已中止") && state.errorMessage == "partial")
        state.errorMessage = nil

        state.clearAllSamples()
        precondition(state.settings.crop == .full && !state.canUndo && !state.canRedo)
        print("PASS: reload, pairing, ROI invalidation, undo pruning, grid crop, keyboard/single-axis ROI, errors, batch options, copy scopes, shared ROI, scale isolation, modal guards, deferred sheet URLs, saturated autoRange, CropCard guard, colorbar cap, cached tick formatter, zoom rounding and bilingual API")
    }
}
