import CoreGraphics
import Foundation
import ImageIO

enum TestFailure: Error, CustomStringConvertible {
    case checkFailed(String)
    var description: String {
        switch self {
        case .checkFailed(let m): return "TEST FAILED: \(m)"
        }
    }
}

func require(_ cond: Bool, _ msg: String) throws {
    if !cond { throw TestFailure.checkFailed(msg) }
}

@main
struct VerifyCore {
    static func main() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("OpenBLT2-\(UUID())")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        // A synthetic fixture verifies orientation independently of companion TIFFs.
        let w = 320
        let h = 320
        var data = Data(count: 1012)
        data[0] = 1
        func word(_ n: Int) -> Data { withUnsafeBytes(of: UInt32(n).littleEndian) { Data($0) } }
        func frame(_ type: Int) -> Data {
            var bytes = Data(count: 376)
            for (offset, n) in [(0, w), (4, h), (12, 600), (16, 9600), (36, type)] {
                bytes.replaceSubrange(offset..<(offset + 4), with: word(n))
            }
            var pix = [UInt16]()
            for y in (0..<h).reversed() {
                for x in 0..<w { pix.append(UInt16((y * 13 + x + type) % 65536).littleEndian) }
            }
            pix.withUnsafeBytes { bytes.append(contentsOf: $0) }
            return bytes
        }
        data.append(frame(1))
        data.append(frame(12))
        let url = tmpDir.appendingPathComponent("Fixture.blt2")
        try data.write(to: url)
        let s0 = try BLT2Parser.parseBLT2(url: url)
        try require(
            s0.luminescence[0] == 12 && s0.brightfield?[0] == 1 && s0.luminescence[w] == 25
                && s0.luminescence.last == 4478, "Channel order / orientation")
        for ch in [1, 13] {
            var modified = data
            let offset = 1012 + 376 + w * h * 2 + 36
            modified.replaceSubrange(offset..<(offset + 4), with: word(ch))
            let bad = tmpDir.appendingPathComponent("bad.blt2")
            try modified.write(to: bad)
            try require((try? BLT2Parser.parseBLT2(url: bad)) == nil, "Invalid channel accepted")
        }
        print("1) Synthetic frame orientation and channel rejection passed")
        let raw = tmpDir.appendingPathComponent("Fixture-In vivo luminescence[1]-raw[600,9600].tif")
        try Exporter.writeRaw16TIFF(pixels: s0.luminescence, width: w, height: h, to: raw)
        let wrong = tmpDir.appendingPathComponent("Fixture-In vivo brightfield[10].tif")
        try FileManager.default.copyItem(at: raw, to: wrong)
        let single = try BLT2Parser.parseTIFFPair(rawURL: raw)
        try require(single.luminescence == s0.luminescence && single.brightfield == nil, "Incorrect TIFF pair")
        let right = tmpDir.appendingPathComponent("Fixture-In vivo brightfield[1].tif")
        try FileManager.default.copyItem(at: raw, to: right)
        let (pair, pairErrors) = BLT2Parser.discoverAndLoad(urls: [raw, right])
        try require(pair.count == 1 && pair[0].brightfield == s0.luminescence && pairErrors.isEmpty, "Pair not loaded")
        print("2) Exact TIFF pairing passed")
        let rgb = tmpDir.appendingPathComponent("RGB.tif")
        let dst = CGImageDestinationCreateWithURL(rgb as CFURL, "public.tiff" as CFString, 1, nil)!
        CGImageDestinationAddImage(dst, ImageRenderer.renderSample(s0, settings: RenderSettings())!, nil)
        try require(CGImageDestinationFinalize(dst), "RGB fixture")
        try require((try? BLT2Parser.parseTIFFPair(rawURL: rgb)) == nil, "RGB accepted")
        print("3) RGB TIFF rejected")

        // 4) Verify truncated BLT2 is strictly REJECTED (never mistakes frame 1 brightfield for lum!)
        let origData = try Data(contentsOf: s0.url)
        let truncURL = tmpDir.appendingPathComponent("truncated.blt2")
        try origData.prefix(origData.count - 500).write(to: truncURL)
        var rejectedTrunc = false
        do { _ = try BLT2Parser.parseBLT2(url: truncURL) } catch { rejectedTrunc = true }
        try require(rejectedTrunc, "Truncated BLT2 must be rejected!")
        print("4) Verified: Truncated BLT2 rejected safely")

        // 5) Verify exact pixel-center ROI counting: 100x100 rect must have EXACTLY 10,000 pixels!
        var settings = RenderSettings()
        settings.scaleMin = 700
        settings.scaleMax = 15000
        let rectROI = ROIRegion(shape: .rectangle, pixelRect: CGRect(x: 100, y: 200, width: 100, height: 100))
        guard let rStats = ImageRenderer.computeROIStats(sample: s0, roi: rectROI, settings: settings) else {
            throw TestFailure.checkFailed("Rect ROI returned nil")
        }
        try require(rStats.pixelCount == 10000, "Expected 10000 pixels for 100x100 rect, got \(rStats.pixelCount)")
        // Also verify ROI pixel count is invariant when crop changes!
        var croppedSettings = settings
        croppedSettings.cropLeft = 0.14
        croppedSettings.cropRight = 0.14
        let rStats2 = ImageRenderer.computeROIStats(sample: s0, roi: rectROI, settings: croppedSettings)!
        try require(
            rStats2.pixelCount == rStats.pixelCount && rStats2.totalCounts == rStats.totalCounts,
            "ROI must be invariant under crop!")
        print("5) Verified: Exact pixel-center ROI (100x100 == 10,000 px) & crop-invariant")

        // 6) Verify Colorbar gradient RGB EXACTLY matches LUT256 in sRGB (zero color drift!)
        settings.colormap = .bltRainbow
        settings.colorbarTheme = .white
        guard let barImg = ImageRenderer.renderColorbar(lo: 700, hi: 15000, settings: settings, width: 260, height: 900)
        else {
            throw TestFailure.checkFailed("Colorbar render failed")
        }
        // Sample center of colorbar at bottom (row 900-54-1), middle, and top (row 90)
        guard let barData = barImg.dataProvider?.data else {
            throw TestFailure.checkFailed("No colorbar pixel data")
        }
        let barPtr = CFDataGetBytePtr(barData)!
        let bpr = barImg.bytesPerRow
        let padTopPx = Int((900.0 * 0.10).rounded())
        let padBottomPx = Int((900.0 * 0.06).rounded())
        let barHeightPx = 900 - padTopPx - padBottomPx
        let barLeftPx = Int((260.0 * 0.14).rounded())
        let barWidthPx = Int((260.0 * 0.24).rounded())
        let midX = barLeftPx + barWidthPx / 2
        let lut = settings.colormap.lut256
        // Verify exact bit-for-bit match with lut256 across 7 interior rows (avoiding 2px stroke border)
        for sampleRow in [4, 60, 150, 350, 550, 680, barHeightPx - 5] {
            let yImg = padTopPx + sampleRow
            let t = 1.0 - (Double(sampleRow) / Double(barHeightPx - 1))
            let lutIdx = Int((t * 255.0).rounded()) * 3
            let off = yImg * bpr + midX * 4
            let r = barPtr[off]
            let g = barPtr[off + 1]
            let b = barPtr[off + 2]
            try require(
                r == lut[lutIdx] && g == lut[lutIdx + 1] && b == lut[lutIdx + 2],
                "Colorbar mismatch at row \(sampleRow): got (\(r),\(g),\(b)) expected (\(lut[lutIdx]),\(lut[lutIdx+1]),\(lut[lutIdx+2]))"
            )
        }
        print("6) Verified: sRGB Colorbar EXACT bit-for-bit LUT256 match across all 7 sampled levels (0 RGB error!)")

        // 7) Verify Batch Export: duplicate filename disambiguation, non-unified scale guard, 16-bit TIFF round-trip, CSV escaping
        var badOpts = Exporter.BatchExportOptions()
        badOpts.forceUnifiedScale = false
        badOpts.exportGrid = true
        var nonUnifiedSettings = settings
        nonUnifiedSettings.useUnifiedScale = false
        var caughtScaleMismatch = false
        do {
            _ = try Exporter.batchExport(
                samples: [s0], settings: nonUnifiedSettings, roisBySample: [:], sharedROI: nil, options: badOpts,
                to: tmpDir)
        } catch { caughtScaleMismatch = true }
        try require(caughtScaleMismatch, "Non-unified grid export must throw!")

        // Duplicate name test: two samples with same displayName!
        let dupSample = BLT2Sample(
            id: UUID(), url: tmpDir.appendingPathComponent("folderB/Fixture.blt2"),
            sourceFormat: s0.sourceFormat, displayName: s0.displayName,
            modelName: s0.modelName, serialNumber: s0.serialNumber, softwareVersion: s0.softwareVersion,
            width: s0.width, height: s0.height, brightfield: s0.brightfield,
            bfNativeMin: s0.bfNativeMin, bfNativeMax: s0.bfNativeMax,
            luminescence: s0.luminescence, lumNativeMin: s0.lumNativeMin, lumNativeMax: s0.lumNativeMax,
            lumActualMin: s0.lumActualMin, lumActualMax: s0.lumActualMax,
            exposureMs: s0.exposureMs, bfExposureMs: s0.bfExposureMs
        )
        let batchDir = tmpDir.appendingPathComponent("batch_out")
        try FileManager.default.createDirectory(at: batchDir, withIntermediateDirectories: true)
        var okOpts = Exporter.BatchExportOptions()
        okOpts.exportRaw16TIFF = true
        let written = try Exporter.batchExport(
            samples: [s0, dupSample], settings: settings, roisBySample: [s0.id: rectROI], sharedROI: nil,
            options: okOpts, to: batchDir)
        // Expected: 2*(overlay+cutout+lum16+bf16) + grid + colorbar + csv = 8 + 3 = 11 files (zero overwrite!)
        try require(written == 11, "Expected 11 non-colliding files, got \(written)")
        let filesInBatch = try FileManager.default.contentsOfDirectory(atPath: batchDir.path)
        try require(
            filesInBatch.count == 11, "Expected 11 distinct files on disk, got \(filesInBatch.count): \(filesInBatch)")

        // Verify 16-bit TIFF round-trip bit-for-bit
        let tifOut = batchDir.appendingPathComponent(
            filesInBatch.first(where: { $0.hasSuffix("_luminescence_raw16.tif") })!)
        let rt = try BLT2Parser.parseTIFFPair(rawURL: tifOut)
        try require(rt.luminescence == s0.luminescence, "16-bit TIFF round-trip mismatch!")

        // Verify CSV formula injection neutralization
        try require(Exporter.escapeCSV("=SUM(A1)") == "\"'=SUM(A1)\"", "CSV formula neutralization failed")
        print(
            "7) Verified: Duplicate disambiguation (11/11 files), non-unified guard, 16-bit TIFF round-trip, CSV safety"
        )

        let (again, reErrors) = BLT2Parser.discoverAndLoad(urls: [batchDir])
        try require(
            again.count == 2 && reErrors.isEmpty && again.allSatisfy { $0.brightfield == s0.brightfield },
            "Re-import batch")
        var opts = Exporter.BatchExportOptions()
        opts.forceUnifiedScale = false
        opts.exportGrid = false
        opts.exportColorbar = false
        opts.exportOverlay = false
        settings.transparentBelowMin = false
        let separate = tmpDir.appendingPathComponent("individual")
        try FileManager.default.createDirectory(at: separate, withIntermediateDirectories: false)
        _ = try Exporter.batchExport(
            samples: [s0], settings: settings, roisBySample: [:], sharedROI: nil, options: opts, to: separate)
        let csv = try String(contentsOf: separate.appendingPathComponent("00_Scale_Metadata.csv"), encoding: .utf8)
        try require(csv.contains(",false,600,9600,") && !csv.contains(tmpDir.path), "Independent scale / CSV privacy")
        let cutout = CGImageSourceCreateWithURL(separate.appendingPathComponent("Fixture_cutout.png") as CFURL, nil)!
        let props = CGImageSourceCopyPropertiesAtIndex(cutout, 0, nil) as! [CFString: Any]
        try require(props[kCGImagePropertyHasAlpha] as? Bool == true, "Cutout alpha missing")
        try require(abs((props[kCGImagePropertyDPIWidth] as? Double ?? 0) - 300) < 0.1, "PNG resolution")
        try require(ImageRenderer.formatTickValue(9962.5, scientific: true) == "1.0×10⁴", "Scientific carry")
        print("8) Independent scale, re-import, CSV privacy, alpha, DPI and scientific notation passed")
        if CommandLine.arguments.count == 2 {
            let root = URL(fileURLWithPath: CommandLine.arguments[1])
            let (samples, errors) = BLT2Parser.discoverAndLoad(urls: [root])
            try require(!samples.isEmpty && errors.isEmpty, "Import failure \(errors)")
            var pixels = 0
            for sample in samples {
                let dir = sample.url.deletingLastPathComponent()
                let urls = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
                let rawFiles = urls.filter { $0.lastPathComponent.contains("-raw[") && $0.pathExtension == "tif" }
                try require(
                    rawFiles.count == 1 && sample.sourceFormat == "BLT2", "Expected one matched pair per folder")
                let tif = try BLT2Parser.parseTIFFPair(rawURL: rawFiles[0])
                try require(
                    tif.width == sample.width && tif.height == sample.height && tif.luminescence == sample.luminescence,
                    "Pixel mismatch")
                try require(tif.brightfield != nil && sample.brightfield != nil, "Missing brightfield")
                pixels += sample.luminescence.count
            }
            print(
                "Verified \(samples.count) instrument pairs, \(pixels) raw pixels, \(Set(samples.compactMap(\.exposureMs)).count) exposure values"
            )
            try require(ImageRenderer.renderFigureGrid(samples: samples, settings: settings) != nil, "Full grid")
            print("Full grid rendered")
        }
        print("PASS")
    }
}
