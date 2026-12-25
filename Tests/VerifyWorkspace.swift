import AppKit
import SwiftUI

@main
struct VerifyWorkspace {
    @MainActor static func main() async throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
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
        state.clearAllSamples()
        print("PASS: reload, pairing, ROI invalidation, errors, batch options, copy scopes and visible feedback")
    }
}
