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
        croppedSettings.crop = ImageCrop(left: 0.14, right: 0.14)
        let rStats2 = ImageRenderer.computeROIStats(sample: s0, roi: rectROI, settings: croppedSettings)!
        try require(
            rStats2.pixelCount == rStats.pixelCount && rStats2.totalCounts == rStats.totalCounts,
            "ROI must be invariant under crop!")
        print("5) Verified: Exact pixel-center ROI (100x100 == 10,000 px) & crop-invariant")
        try verifyCrop(sample: s0, in: tmpDir)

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
        try verifyTIFFAndStatistics(in: tmpDir)
        try verifyTransparentGrid(sample: s0)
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

    static func verifyCrop(sample: BLT2Sample, in root: URL) throws {
        var settings = RenderSettings()
        let full = ImageRenderer.renderSample(sample, settings: settings)!
        // An asymmetric selection entirely to one side of center on the 320 x 320 fixture.
        settings.crop = ImageCrop(left: 177.0 / 320, right: 6.0 / 320, top: 11.0 / 320, bottom: 64.0 / 320)
        settings.sanitize()
        let cropped = ImageRenderer.renderSample(sample, settings: settings)!
        try require(cropped.width == 137 && cropped.height == 245, "Crop dimensions")
        let before = full.dataProvider!.data! as Data
        let after = cropped.dataProvider!.data! as Data
        for row in 0..<cropped.height {
            let src = (row + 11) * full.bytesPerRow + 177 * 4
            let dst = row * cropped.bytesPerRow
            try require(before[src..<(src + 137 * 4)] == after[dst..<(dst + 137 * 4)], "Crop row \(row)")
        }
        let scaled = settings.cropPixelRect(width: 640, height: 960)
        try require(scaled == (354, 33, 274, 735), "Proportional crop across sample sizes")
        let grid = ImageRenderer.renderFigureGrid(samples: [sample], settings: settings)
        try require(grid?.width == 419 && grid?.height == 335, "Cropped grid size")
        let dir = root.appendingPathComponent("crop")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        var options = Exporter.BatchExportOptions()
        options.exportRaw16TIFF = true
        _ = try Exporter.batchExport(samples: [sample], settings: settings, roisBySample: [:], sharedROI: nil,
                                     options: options, to: dir)
        let png = CGImageSourceCreateWithURL(dir.appendingPathComponent("Fixture_overlay.png") as CFURL, nil)!
        let saved = CGImageSourceCreateImageAtIndex(png, 0, nil)!
        try require(saved.width == 137 && saved.height == 245, "Exported crop size")
        let raw = try BLT2Parser.parseTIFFPair(rawURL: dir.appendingPathComponent("Fixture_luminescence_raw16.tif"))
        try require(raw.luminescence == sample.luminescence && raw.brightfield == sample.brightfield,
                    "Cropping altered raw export")
        // Verify small 16px-height crop with colorbar expands canvas for legible ticks while preserving 1:1 sample width.
        var tiny = settings
        tiny.crop = ImageCrop(left: 0, right: 0, top: 0, bottom: Double(sample.height - 16) / Double(sample.height))
        let tinyWithBar = ImageRenderer.renderSampleWithColorbar(sample, settings: tiny)
        try require(tinyWithBar != nil && tinyWithBar!.height >= 260 && tinyWithBar!.width > sample.width,
                    "Small-height crop with colorbar clipped")
        // Verify luminescence batch export, luminescence/cutout grid, and mid-batch cancellation.
        let lumDir = root.appendingPathComponent("lum-batch")
        try FileManager.default.createDirectory(at: lumDir, withIntermediateDirectories: false)
        var lumOpts = Exporter.BatchExportOptions()
        lumOpts.exportOverlay = false
        lumOpts.exportCutout = false
        lumOpts.exportLuminescence = true
        lumOpts.exportGrid = true
        lumOpts.gridDisplayMode = .luminescence
        lumOpts.exportColorbar = true
        lumOpts.exportMetadataCSV = true
        let lumRes = try Exporter.batchExportWithProgress(
            samples: [sample], settings: settings, roisBySample: [:], sharedROI: nil,
            options: lumOpts, to: lumDir, isCancelled: { false }, onProgress: nil)
        try require(!lumRes.cancelled && lumRes.written == 4, "Luminescence batch export count")
        try require(FileManager.default.fileExists(atPath: lumDir.appendingPathComponent("Fixture_luminescence.png").path),
                    "Missing luminescence PNG")
        let cancelDir = root.appendingPathComponent("cancel-batch")
        try FileManager.default.createDirectory(at: cancelDir, withIntermediateDirectories: false)
        var steps = 0
        let cancelRes = try Exporter.batchExportWithProgress(
            samples: [sample, sample], settings: settings, roisBySample: [:], sharedROI: nil,
            options: lumOpts, to: cancelDir, isCancelled: { steps >= 1 }, onProgress: { done, _ in steps = done })
        try require(cancelRes.cancelled && cancelRes.written == 1, "Batch export cancellation semantics")

        // Verify 300 DPI TIFF export across all 4 rendered modes (overlay, luminescence, cutout with alpha, brightfield), grid & colorbar.
        let tiffDir = root.appendingPathComponent("tiff-rendered-batch")
        try FileManager.default.createDirectory(at: tiffDir, withIntermediateDirectories: false)
        var tiffOpts = Exporter.BatchExportOptions()
        tiffOpts.imageFormat = .tiff
        tiffOpts.exportOverlay = true
        tiffOpts.exportOverlayWithScale = true
        tiffOpts.exportLuminescence = true
        tiffOpts.exportCutout = true
        tiffOpts.exportBrightfield = true
        tiffOpts.exportGrid = true
        tiffOpts.gridDisplayMode = .overlay
        tiffOpts.exportColorbar = true
        tiffOpts.exportMetadataCSV = true
        let tiffWritten = try Exporter.batchExport(
            samples: [sample], settings: settings, roisBySample: [:], sharedROI: nil,
            options: tiffOpts, to: tiffDir)
        try require(tiffWritten == 8, "Expected 8 files for full TIFF batch export, got \(tiffWritten)")
        for fname in [
            "Fixture_overlay.tif", "Fixture_with_scale.tif", "Fixture_luminescence.tif",
            "Fixture_cutout.tif", "Fixture_brightfield.tif", "00_Figure_Grid.tif", "00_Colorbar.tif",
        ] {
            let fURL = tiffDir.appendingPathComponent(fname)
            try require(FileManager.default.fileExists(atPath: fURL.path), "Missing exported TIFF: \(fname)")
            let src = CGImageSourceCreateWithURL(fURL as CFURL, nil)!
            let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as! [CFString: Any]
            try require(abs((props[kCGImagePropertyDPIWidth] as? Double ?? 0) - 300) < 0.1, "TIFF 300 DPI missing for \(fname)")
            if fname == "Fixture_cutout.tif" {
                try require(props[kCGImagePropertyHasAlpha] as? Bool == true, "Cutout TIFF alpha missing")
            }
        }
        // Verify rendered TIFF files are NOT mistaken for raw 16-bit luminescence data on folder scan.
        let (reloadedFromTiff, reloadErrors) = BLT2Parser.discoverAndLoad(urls: [tiffDir])
        try require(reloadedFromTiff.isEmpty && reloadErrors.isEmpty, "Rendered TIFFs must be ignored by raw folder scan")

        // Verify luminescence-only sample can batch-export *_with_scale composite in TIFF without brightfield.
        let noBFDir = root.appendingPathComponent("nobf-composite")
        try FileManager.default.createDirectory(at: noBFDir, withIntermediateDirectories: false)
        let rawLumURL = noBFDir.appendingPathComponent("LumOnly_luminescence_raw16.tif")
        try Exporter.writeRaw16TIFF(pixels: sample.luminescence, width: sample.width, height: sample.height, to: rawLumURL)
        let lumOnly = try BLT2Parser.parseTIFFPair(rawURL: rawLumURL)
        try require(lumOnly.brightfield == nil, "Expected luminescence-only fixture")
        var noBFOpts = Exporter.BatchExportOptions()
        noBFOpts.imageFormat = .tiff
        noBFOpts.exportOverlay = false
        noBFOpts.exportOverlayWithScale = true
        noBFOpts.exportCutout = false
        noBFOpts.exportGrid = false
        noBFOpts.exportColorbar = false
        noBFOpts.exportMetadataCSV = false
        try require(!noBFOpts.requiresBrightfield, "Composite with scale must not require brightfield")
        let noBFWritten = try Exporter.batchExport(
            samples: [lumOnly], settings: settings, roisBySample: [:], sharedROI: nil,
            options: noBFOpts, to: noBFDir)
        try require(noBFWritten == 1 && FileManager.default.fileExists(atPath: noBFDir.appendingPathComponent("\(lumOnly.displayName)_with_scale.tif").path),
                    "Missing luminescence-only composite TIFF")
        print("PASS: asymmetric pixel crop, proportional grid, PNG/TIFF all modes, no-BF composite, small colorbar, cancel and raw TIFF")
    }

    static func verifyTIFFAndStatistics(in root: URL) throws {
        let dir = root.appendingPathComponent("tiff-tests", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        // Same stored bits, different SampleFormat. The signed version includes -1.
        func fixture(_ format: UInt16, big: Bool = false) -> Data {
            var bytes = Data()
            func short(_ n: UInt16) {
                withUnsafeBytes(of: big ? n.bigEndian : n.littleEndian) { bytes.append(contentsOf: $0) }
            }
            func long(_ n: UInt32) {
                withUnsafeBytes(of: big ? n.bigEndian : n.littleEndian) { bytes.append(contentsOf: $0) }
            }
            short(big ? 0x4d4d : 0x4949)
            short(42)
            long(8)
            let tags: [(UInt16, UInt16)] = [
                (256, 2), (257, 2), (258, 16), (259, 1), (262, 1), (273, 146),
                (277, 1), (278, 2), (279, 8), (284, 1), (339, format),
            ]
            short(UInt16(tags.count))
            for (tag, value) in tags {
                short(tag)
                short(3)
                long(1)
                short(value)
                short(0)
            }
            long(0)
            for n: UInt16 in [1, 256, 32768, 65535] { short(n) }
            return bytes
        }
        let a = dir.appendingPathComponent("A-RAW[600,9600].tif")
        let b = dir.appendingPathComponent("B_luminescence_raw16.tiff")
        let bad = dir.appendingPathComponent("signed.tif")
        for big in [false, true] {
            try fixture(2, big: big).write(to: bad)
            try require((try? BLT2Parser.parseTIFFPair(rawURL: bad)) == nil, "Signed TIFF accepted")
        }
        try fixture(1).write(to: a)
        try fixture(1, big: true).write(to: b)
        let before = try BLT2Parser.parseTIFFPair(rawURL: a)
        try require(before.lumNativeMin == 600 && before.lumNativeMax == 9600, "Uppercase RAW range")
        let (pair, errors) = BLT2Parser.discoverAndLoad(
            urls: [dir, a], availableBytes: 8, replacing: [a.standardizedFileURL.path: before])
        try require(errors.isEmpty && pair.count == 2 && pair.first?.id == before.id &&
            pair.allSatisfy { $0.luminescence == [1, 256, 32768, 65535] }, "Byte order, .tiff scan or duplicate budget")
        var missing = RenderSettings()
        missing.displayMode = .brightfield
        try require(ImageRenderer.renderSample(before, settings: missing) == nil, "Black brightfield produced")
        do {
            _ = try Exporter.batchExport(samples: pair, settings: missing, roisBySample: [:], sharedROI: nil,
                                         options: .init(), to: dir)
            throw TestFailure.checkFailed("Missing brightfield accepted for overlay export")
        } catch ExportError.missingBrightfield {}
        let n = 3072
        let url = dir.appendingPathComponent("low-variance.tif")
        var pixels = [UInt16](repeating: 60000, count: n * n)
        for i in stride(from: 1, to: pixels.count, by: 2) { pixels[i] = 60001 }
        try Exporter.writeRaw16TIFF(pixels: pixels, width: n, height: n, to: url)
        let image = try BLT2Parser.parseTIFFPair(rawURL: url)
        let roi = ROIRegion(shape: .rectangle, pixelRect: CGRect(x: 0, y: 0, width: n, height: n))
        let stats = ImageRenderer.computeROIStats(sample: image, roi: roi, settings: .init())
        try require(stats?.stdDev == 0.5 && stats?.mean == 60000.5, "High-count population SD")
        print("9) Signed TIFF rejection, both byte orders, file discovery, reload budget, brightfield and SD passed")
    }

    static func verifyTransparentGrid(sample: BLT2Sample) throws {
        var settings = RenderSettings()
        settings.displayMode = .cutout
        settings.showSampleTitleInGrid = false
        for theme in ColorbarTheme.allCases {
            settings.colorbarTheme = theme
            guard let grid = ImageRenderer.renderFigureGrid(samples: [sample, sample], settings: settings),
                  let data = grid.dataProvider?.data else { throw TestFailure.checkFailed("Cutout grid") }
            let bytes = CFDataGetBytePtr(data)!
            func alpha(_ x: Int, _ y: Int) -> UInt8 { bytes[(28 + y) * grid.bytesPerRow + (28 + x) * 4 + 3] }
            try require(alpha(5, 5) == 0 && alpha(5, 200) == 255, "Cutout flattened on \(theme)")
        }
        print("10) Transparent mosaic tiles preserved for all scale backgrounds")
    }
}
