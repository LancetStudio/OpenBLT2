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

        // Verify bilingual language switching API & dynamic undoActionName localization.
        precondition(L10n.resolvedLocalization(for: .english) == "en")
        precondition(L10n.resolvedLocalization(for: .zhHans) == "zh-Hans")
        precondition(L10n.resolvedLocalization(for: .system, systemLanguages: ["en-US"]) == "en")
        precondition(L10n.resolvedLocalization(for: .system, systemLanguages: ["zh-Hans-CN"]) == "zh-Hans")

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

        state.clearAllSamples()
        precondition(state.settings.crop == .full && !state.canUndo && !state.canRedo)
        print("PASS: reload, pairing, ROI invalidation, undo pruning, grid crop, keyboard/single-axis ROI, errors, batch options, copy scopes, shared ROI, scale isolation and bilingual API")
    }
}
