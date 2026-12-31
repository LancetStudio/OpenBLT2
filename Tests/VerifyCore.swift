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
        try verifyHardenedTIFFAndExports(sample: s0, in: tmpDir)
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

    static func verifyHardenedTIFFAndExports(sample: BLT2Sample, in root: URL) throws {
        let dir = root.appendingPathComponent("hardened-audit", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)

        func makeTIFF(
            width: UInt16 = 2, height: UInt16 = 2, bits: UInt16 = 16,
            photometric: UInt16 = 1, sampleFormat: UInt16 = 1, big: Bool = false
        ) -> Data {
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
            let pixelBytes = UInt16((Int(width) * Int(height) * Int(bits) + 7) / 8)
            let tags: [(UInt16, UInt16)] = [
                (256, width), (257, height), (258, bits), (259, 1), (262, photometric),
                (273, 146), (277, 1), (278, height), (279, pixelBytes), (284, 1), (339, sampleFormat),
            ]
            short(UInt16(tags.count))
            for (tag, value) in tags {
                short(tag); short(3); long(1); short(value); short(0)
            }
            long(0)
            if bits == 16 {
                for n: UInt16 in [1, 256, 32768, 65535] { short(n) }
            } else {
                // Packed 12-bit or 10-bit data of length pixelBytes
                bytes.append(Data(repeating: 0xAA, count: Int(pixelBytes)))
            }
            return bytes
        }

        // 1) Truncated uncompressed 16-bit TIFF MUST be rejected (1, 2, 4 missing bytes)
        let fullTIFF = makeTIFF()
        for drop in [1, 2, 4] {
            let url = dir.appendingPathComponent("trunc_\(drop)-raw[0,65535].tif")
            try fullTIFF.dropLast(drop).write(to: url)
            try require((try? BLT2Parser.parseTIFFPair(rawURL: url)) == nil, "Truncated TIFF (-\(drop)B) accepted")
        }

        // 2) 10-bit, 12-bit, 14-bit TIFF MUST be rejected (no silent 16x bit-depth scaling)
        for badBits: UInt16 in [10, 12, 14] {
            let url = dir.appendingPathComponent("bits_\(badBits)-raw[0,4095].tif")
            try makeTIFF(bits: badBits).write(to: url)
            try require((try? BLT2Parser.parseTIFFPair(rawURL: url)) == nil, "\(badBits)-bit TIFF accepted")
        }

        // 3) WhiteIsZero (photometric = 0) inverted 16-bit TIFF MUST be rejected
        let invertedURL = dir.appendingPathComponent("inverted-raw[0,65535].tif")
        try makeTIFF(photometric: 0).write(to: invertedURL)
        try require((try? BLT2Parser.parseTIFFPair(rawURL: invertedURL)) == nil, "WhiteIsZero TIFF accepted")

        // 4) Legitimate luminescence filename starting with "BrightfieldControl" MUST be accepted
        let bfNamedLum = dir.appendingPathComponent("BrightfieldControl_luminescence_raw16.tif")
        try fullTIFF.write(to: bfNamedLum)
        let parsedBFNamed = try BLT2Parser.parseTIFFPair(rawURL: bfNamedLum)
        try require(parsedBFNamed.luminescence == [1, 256, 32768, 65535], "BrightfieldControl luminescence rejected")
        try require(!parsedBFNamed.metadataSummary.contains("16-bit TIFF"), "Redundant 16-bit in TIFF metadataSummary")

        // 5) Rendered TIFFs exported from a "-raw[600,9600]" source name MUST be ignored by folder scan
        let rawSourceDir = dir.appendingPathComponent("raw-named-exports", isDirectory: true)
        try FileManager.default.createDirectory(at: rawSourceDir, withIntermediateDirectories: false)
        let rawNamedSample = BLT2Sample(
            id: UUID(),
            url: dir.appendingPathComponent("Mouse1-In vivo luminescence[1]-raw[600,9600].tif"),
            sourceFormat: "TIFF",
            displayName: "Mouse1[1]-raw[600,9600]",
            modelName: "TIFF",
            serialNumber: "",
            softwareVersion: "",
            width: sample.width,
            height: sample.height,
            brightfield: sample.brightfield,
            bfNativeMin: sample.bfNativeMin,
            bfNativeMax: sample.bfNativeMax,
            luminescence: sample.luminescence,
            lumNativeMin: sample.lumNativeMin,
            lumNativeMax: sample.lumNativeMax,
            lumActualMin: sample.lumActualMin,
            lumActualMax: sample.lumActualMax,
            exposureMs: sample.exposureMs,
            bfExposureMs: sample.bfExposureMs
        )
        var tiffBatch = Exporter.BatchExportOptions()
        tiffBatch.imageFormat = .tiff
        tiffBatch.exportOverlay = true
        tiffBatch.exportOverlayWithScale = true
        tiffBatch.exportLuminescence = true
        tiffBatch.exportCutout = true
        tiffBatch.exportBrightfield = true
        tiffBatch.exportGrid = true
        tiffBatch.exportColorbar = true
        tiffBatch.exportMetadataCSV = true
        _ = try Exporter.batchExport(
            samples: [rawNamedSample], settings: RenderSettings(), roisBySample: [:], sharedROI: nil,
            options: tiffBatch, to: rawSourceDir)
        let (reloaded, reloadErrs) = BLT2Parser.discoverAndLoad(urls: [rawSourceDir])
        try require(reloaded.isEmpty && reloadErrs.isEmpty, "Rendered -raw TIFFs mistaken for raw input: \(reloadErrs)")

        // 6) CSV UTF-8 BOM + ASCII Colormap identifier
        let csvBytes = try Data(contentsOf: rawSourceDir.appendingPathComponent("00_Scale_Metadata.csv"))
        try require(csvBytes.starts(with: [0xEF, 0xBB, 0xBF]), "CSV missing UTF-8 BOM")
        let csvStr = String(decoding: csvBytes, as: UTF8.self)
        try require(csvStr.contains(",\"BLT_Rainbow\","), "CSV colormap must use stable ASCII identifier")

        // 7) Short-height figure grid colorbar height protection & symmetric brightfield grid width
        let wideSample = BLT2Sample(
            id: UUID(), url: dir.appendingPathComponent("Wide.blt2"), sourceFormat: "BLT2",
            displayName: "Wide", modelName: "GV6000 Plus", serialNumber: "", softwareVersion: "",
            width: 1000, height: 64, brightfield: [UInt16](repeating: 30000, count: 64000),
            bfNativeMin: 10000, bfNativeMax: 50000, luminescence: [UInt16](repeating: 5000, count: 64000),
            lumNativeMin: 700, lumNativeMax: 15000, lumActualMin: 5000, lumActualMax: 5000,
            exposureMs: 5000, bfExposureMs: 50
        )
        var wideSettings = RenderSettings()
        wideSettings.showSampleTitleInGrid = false
        let wideGrid = ImageRenderer.renderFigureGrid(samples: [wideSample], settings: wideSettings)
        try require(wideGrid != nil && wideGrid!.height >= 260 + 56, "Short-height grid did not protect colorbar height")

        var bfOnlySettings = RenderSettings()
        bfOnlySettings.displayMode = .brightfield
        bfOnlySettings.showSampleTitleInGrid = false
        let bfGrid = ImageRenderer.renderFigureGrid(samples: [sample], settings: bfOnlySettings)
        try require(bfGrid != nil && bfGrid!.width == sample.width + 56, "Brightfield grid right margin asymmetric")

        // 8) Narrow scientific ticks & sub-unit scientific notation
        try require(ImageRenderer.formatTickValue(0.5, scientific: true) == "5.0×10⁻¹", "Sub-unit scientific format")
        var narrowSettings = RenderSettings()
        narrowSettings.scientificNotation = true
        try require(ImageRenderer.renderColorbar(lo: 12000, hi: 12001, settings: narrowSettings) != nil, "Narrow sci colorbar")
        narrowSettings.scientificNotation = false
        try require(ImageRenderer.renderColorbar(lo: 0, hi: 1, settings: narrowSettings) != nil, "Narrow linear colorbar")

        // 9) Per-output cancellation on single sample & concurrent non-clobbering batch write
        let singleCancelDir = dir.appendingPathComponent("single-cancel", isDirectory: true)
        try FileManager.default.createDirectory(at: singleCancelDir, withIntermediateDirectories: false)
        var multiLayerOpts = Exporter.BatchExportOptions()
        multiLayerOpts.exportOverlay = true
        multiLayerOpts.exportLuminescence = true
        multiLayerOpts.exportCutout = true
        multiLayerOpts.exportBrightfield = true
        multiLayerOpts.exportGrid = false
        multiLayerOpts.exportColorbar = false
        multiLayerOpts.exportMetadataCSV = false
        var checkCalls = 0
        let midCancel = try Exporter.batchExportWithProgress(
            samples: [sample], settings: RenderSettings(), roisBySample: [:], sharedROI: nil,
            options: multiLayerOpts, to: singleCancelDir,
            isCancelled: {
                checkCalls += 1
                // Cancel mid-sample after overlay render/encode before sample commits
                return checkCalls >= 4
            },
            onProgress: nil
        )
        let singleCancelRemaining = try FileManager.default.contentsOfDirectory(atPath: singleCancelDir.path)
        try require(midCancel.cancelled && midCancel.written == 0 && singleCancelRemaining.isEmpty,
                    "Single-sample mid-layer cancel failed: \(midCancel) remaining=\(singleCancelRemaining)")

        // Simulate concurrent writer creating a colliding file right inside directory
        let raceDir = dir.appendingPathComponent("race-no-clobber", isDirectory: true)
        try FileManager.default.createDirectory(at: raceDir, withIntermediateDirectories: false)
        let sentinel = Data("KEEP_ME".utf8)
        let existingOverlay = raceDir.appendingPathComponent("Fixture_overlay.png")
        try sentinel.write(to: existingOverlay)
        var oneOpt = Exporter.BatchExportOptions()
        oneOpt.exportOverlay = true
        oneOpt.exportCutout = false
        oneOpt.exportGrid = false
        oneOpt.exportColorbar = false
        oneOpt.exportMetadataCSV = false
        _ = try Exporter.batchExport(
            samples: [sample], settings: RenderSettings(), roisBySample: [:], sharedROI: nil,
            options: oneOpt, to: raceDir)
        try require(try Data(contentsOf: existingOverlay) == sentinel, "Existing file was overwritten!")

        // 10) Compressed TIFF truncated stream rejection (LZW, Deflate, PackBits) + IFD overlap rejection
        func makeCustomTIFF(
            width: UInt32, height: UInt32, bits: UInt16 = 16, compression: UInt16 = 1,
            photometric: UInt16 = 1, spp: UInt16 = 1, payload: Data, overlapIFD: Bool = false
        ) -> Data {
            var d = Data()
            func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
            func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
            u16(0x4949); u16(42); u32(8)
            let bpsOutOfLine = spp > 2
            let tagCount = 10
            let ifdEnd = 8 + 2 + tagCount * 12 + 4
            let bpsOffset = ifdEnd
            let dataOffset = bpsOutOfLine ? (ifdEnd + Int(spp) * 2) : ifdEnd
            u16(UInt16(tagCount))
            func tag(_ id: UInt16, _ type: UInt16, _ count: UInt32, _ val: UInt32) {
                u16(id); u16(type); u32(count); u32(val)
            }
            tag(256, 4, 1, width)
            tag(257, 4, 1, height)
            if bpsOutOfLine {
                tag(258, 3, UInt32(spp), UInt32(bpsOffset))
            } else {
                tag(258, 3, UInt32(spp), UInt32(bits))
            }
            tag(259, 3, 1, UInt32(compression))
            tag(262, 3, 1, UInt32(photometric))
            tag(273, 4, 1, overlapIFD ? 8 : UInt32(dataOffset))
            tag(277, 3, 1, UInt32(spp))
            tag(278, 4, 1, height)
            tag(279, 4, 1, UInt32(payload.count))
            tag(339, 3, 1, 1)
            u32(0)
            if bpsOutOfLine {
                for _ in 0..<spp { u16(bits) }
            }
            d.append(payload)
            return d
        }

        // Valid LZW 16-bit TIFF round-trip
        var lzwPixels = [UInt16](repeating: 0, count: 64 * 64)
        for i in 0..<lzwPixels.count { lzwPixels[i] = UInt16((i * 53 + 17) % 65535) }
        let lzwRaw = lzwPixels.withUnsafeBufferPointer { Data(bytes: $0.baseAddress!, count: lzwPixels.count * 2) }
        let cgLZW = CGImage(
            width: 64, height: 64, bitsPerComponent: 16, bitsPerPixel: 16, bytesPerRow: 128,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue | CGBitmapInfo.byteOrder16Little.rawValue),
            provider: CGDataProvider(data: lzwRaw as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        )!
        let lzwValidURL = dir.appendingPathComponent("lzw_valid.tif")
        let lzwDest = CGImageDestinationCreateWithURL(lzwValidURL as CFURL, "public.tiff" as CFString, 1, nil)!
        CGImageDestinationAddImage(lzwDest, cgLZW, [kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFCompression: 5]] as CFDictionary)
        try require(CGImageDestinationFinalize(lzwDest), "Write LZW fixture")
        let lzwParsed = try BLT2Parser.parseTIFFPair(rawURL: lzwValidURL)
        try require(lzwParsed.luminescence == lzwPixels, "Valid LZW 16-bit TIFF mismatch")

        // Truncated compressed streams (LZW, Deflate, PackBits) MUST be rejected
        for (name, comp, badStream): (String, UInt16, Data) in [
            ("lzw", 5, Data([0x80, 0x00, 0x01, 0x02, 0x03])),
            ("deflate", 8, Data([0x78, 0x9C, 0x03, 0x00, 0x00, 0x00, 0x00, 0x01])),
            ("packbits", 32773, Data([0x01, 0x12, 0x34])),
        ] {
            let u = dir.appendingPathComponent("trunc_\(name).tif")
            try makeCustomTIFF(width: 32, height: 32, compression: comp, payload: badStream).write(to: u)
            try require((try? BLT2Parser.parseTIFFPair(rawURL: u)) == nil, "Truncated \(name) TIFF accepted!")
        }

        // IFD-overlapping StripOffset MUST be rejected
        let overlapURL = dir.appendingPathComponent("ifd_overlap.tif")
        try makeCustomTIFF(width: 8, height: 8, payload: Data(repeating: 0x22, count: 128), overlapIFD: true).write(to: overlapURL)
        try require((try? BLT2Parser.parseTIFFPair(rawURL: overlapURL)) == nil, "IFD-overlapping TIFF accepted!")

        // Brightfield names with -raw MUST be rejected as luminescence
        for bfRawName in [
            "X-In vivo brightfield[1]-raw[100,300].tif",
            "Mouse_brightfield-raw.tif",
            "Test_brightfield-raw16.tif",
            "Test_brightfield-raw[1].tif",
            "Test_brightfield-raw[100, 300].tif",
        ] {
            let u = dir.appendingPathComponent(bfRawName)
            try fullTIFF.write(to: u)
            try require((try? BLT2Parser.parseTIFFPair(rawURL: u)) == nil, "Brightfield -raw accepted as luminescence: \(bfRawName)")
        }

        // Overlapping TIFF strips (partial & full overlap) MUST be rejected; normal adjacent strips MUST pass
        func makeTwoStripTIFF(offset0: UInt32, offset1: UInt32) -> Data {
            var bytes = Data()
            func short(_ n: UInt16) { withUnsafeBytes(of: n.littleEndian) { bytes.append(contentsOf: $0) } }
            func long(_ n: UInt32) { withUnsafeBytes(of: n.littleEndian) { bytes.append(contentsOf: $0) } }
            short(0x4949); short(42); long(8)
            // IFD at offset 8: 11 entries -> 2 + 11*12 + 4 = 138 bytes (8..<146)
            // StripOffsets array (8 bytes) at 146..<154, StripByteCounts array (8 bytes) at 154..<162
            // Pixel data starts at 162: 4 UInt16 = 8 bytes (162..<170)
            let tags: [(UInt16, UInt16, UInt32, UInt32)] = [
                (256, 3, 1, 2), (257, 3, 1, 2), (258, 3, 1, 16), (259, 3, 1, 1),
                (262, 3, 1, 1), (273, 4, 2, 146), (277, 3, 1, 1), (278, 3, 1, 1),
                (279, 4, 2, 154), (284, 3, 1, 1), (339, 3, 1, 1),
            ]
            short(UInt16(tags.count))
            for (tag, type, count, val) in tags { short(tag); short(type); long(count); long(val) }
            long(0)
            long(offset0); long(offset1)
            long(4); long(4)
            for px: UInt16 in [101, 102, 201, 202] { short(px) }
            return bytes
        }
        let adjacentURL = dir.appendingPathComponent("strips-adjacent.tif")
        try makeTwoStripTIFF(offset0: 162, offset1: 166).write(to: adjacentURL)
        let adjSample = try BLT2Parser.parseTIFFPair(rawURL: adjacentURL)
        try require(adjSample.luminescence == [101, 102, 201, 202], "Valid adjacent strips failed: \(adjSample.luminescence)")
        for (name, o1) in [("strips-partial-overlap.tif", UInt32(164)), ("strips-full-overlap.tif", UInt32(162))] {
            let u = dir.appendingPathComponent(name)
            try makeTwoStripTIFF(offset0: 162, offset1: o1).write(to: u)
            try require((try? BLT2Parser.parseTIFFPair(rawURL: u)) == nil, "Overlapping TIFF strips accepted: \(name)")
        }

        // Luminescence-only export MUST NOT collide with existing .tiff brightfield and mispair on re-import
        let staleBFDir = dir.appendingPathComponent("stale-tiff-bf", isDirectory: true)
        try FileManager.default.createDirectory(at: staleBFDir, withIntermediateDirectories: false)
        try Exporter.writeRaw16TIFF(
            pixels: [UInt16](repeating: 777, count: 32 * 32), width: 32, height: 32,
            to: staleBFDir.appendingPathComponent("Case_brightfield_raw16.tiff")
        )
        let lumOnlyCase = BLT2Sample(
            id: UUID(), url: dir.appendingPathComponent("Case.tif"), sourceFormat: "TIFF",
            displayName: "Case", modelName: "TIFF", serialNumber: "", softwareVersion: "",
            width: 32, height: 32, brightfield: nil, bfNativeMin: 0, bfNativeMax: 65535,
            luminescence: [UInt16](repeating: 1400, count: 32 * 32),
            lumNativeMin: 100, lumNativeMax: 2000, lumActualMin: 1400, lumActualMax: 1400,
            exposureMs: nil, bfExposureMs: nil
        )
        var rawOnlyOpts = Exporter.BatchExportOptions()
        rawOnlyOpts.exportOverlay = false; rawOnlyOpts.exportCutout = false
        rawOnlyOpts.exportGrid = false; rawOnlyOpts.exportColorbar = false
        rawOnlyOpts.exportMetadataCSV = true; rawOnlyOpts.exportRaw16TIFF = true
        _ = try Exporter.batchExport(
            samples: [lumOnlyCase], settings: RenderSettings(), roisBySample: [:], sharedROI: nil,
            options: rawOnlyOpts, to: staleBFDir
        )
        let exportedCase2 = staleBFDir.appendingPathComponent("Case_2_luminescence_raw16.tif")
        try require(FileManager.default.fileExists(atPath: exportedCase2.path), "Did not avoid colliding with existing .tiff brightfield")
        let reimportedCase2 = try BLT2Parser.parseTIFFPair(rawURL: exportedCase2)
        try require(reimportedCase2.brightfield == nil, "Exported luminescence-only sample mispaired with stale .tiff brightfield!")

        // Truncated 8-bit RGB display brightfield MUST NOT be paired into overlay
        let pairDir = dir.appendingPathComponent("trunc-bf-pair", isDirectory: true)
        try FileManager.default.createDirectory(at: pairDir, withIntermediateDirectories: false)
        let lum32 = pairDir.appendingPathComponent("Pair_luminescence_raw16.tif")
        let bf32 = pairDir.appendingPathComponent("Pair_brightfield_raw16.tif")
        try Exporter.writeRaw16TIFF(pixels: [UInt16](repeating: 1200, count: 32 * 32), width: 32, height: 32, to: lum32)
        // Truncated 8-bit RGB (needs 3072 bytes, only has 1000 bytes)
        try makeCustomTIFF(width: 32, height: 32, bits: 8, photometric: 2, spp: 3, payload: Data(repeating: 0x80, count: 1000)).write(to: bf32)
        let parsedTruncBF = try BLT2Parser.parseTIFFPair(rawURL: lum32)
        try require(parsedTruncBF.brightfield == nil, "Truncated 8-bit RGB brightfield was paired!")

        // 00_Colorbar_luminescence_raw16.tif MUST NOT be filtered out by folder scan
        let rawPrefixDir = dir.appendingPathComponent("raw-prefix-scan", isDirectory: true)
        try FileManager.default.createDirectory(at: rawPrefixDir, withIntermediateDirectories: false)
        try fullTIFF.write(to: rawPrefixDir.appendingPathComponent("00_Colorbar_luminescence_raw16.tif"))
        try fullTIFF.write(to: rawPrefixDir.appendingPathComponent("00_Figure_Grid_luminescence_raw16.tif"))
        let (prefScanned, prefErrs) = BLT2Parser.discoverAndLoad(urls: [rawPrefixDir])
        try require(prefScanned.count == 2 && prefErrs.isEmpty, "Valid 00_*_luminescence_raw16.tif filtered out by scan")

        // Narrow scientific ticks MUST NOT distort span 1 into 1000 (15499-15500 -> exact 1.5499×10⁴ - 1.5500×10⁴)
        for (lo, hi) in [(15499.0, 15500.0), (12500.0, 12501.0)] {
            for isLog in [false, true] {
                let ticks = ImageRenderer.tickPositionsAndLabels(
                    lo: lo, hi: hi, useLogScale: isLog, scientific: true, requestedTicks: 5)
                try require(ticks.count >= 2, "Missing narrow sci ticks")
                try require(ticks.first!.label != "1.5×10⁴" && ticks.first!.label != "1.2×10⁴",
                            "Narrow sci tick distorted span by 1000x: \(ticks)")
            }
        }

        // O(1) roiHasAnySampledPixel matches computeROIStats != nil
        for rect in [
            CGRect(x: 0, y: 0, width: 10, height: 10),
            CGRect(x: 319.6, y: 319.6, width: 10, height: 10),
            CGRect(x: 10.6, y: 10.6, width: 0.3, height: 0.3),
            CGRect(x: 10.2, y: 10.2, width: 0.6, height: 0.6),
            CGRect(x: -50, y: -50, width: 20, height: 20),
            CGRect(x: 100, y: 100, width: 2, height: 2),
        ] {
            for shape: ROIShape in [.rectangle, .ellipse] {
                let r = ROIRegion(shape: shape, pixelRect: rect)
                let fast = ImageRenderer.roiHasAnySampledPixel(width: sample.width, height: sample.height, roi: r)
                let full = ImageRenderer.computeROIStats(sample: sample, roi: r, settings: RenderSettings()) != nil
                try require(fast == full, "roiHasAnySampledPixel mismatch for \(shape) \(rect): fast=\(fast) full=\(full)")
            }
        }

        // Concurrent collision mid-batch MUST keep raw16 luminescence+brightfield+CSV under ONE unified base name!
        let concurrentDir = dir.appendingPathComponent("concurrent-group", isDirectory: true)
        try FileManager.default.createDirectory(at: concurrentDir, withIntermediateDirectories: false)
        let sSecond = BLT2Sample(
            id: UUID(), url: dir.appendingPathComponent("Second.blt2"), sourceFormat: "BLT2",
            displayName: "Mouse", modelName: "GV6000 Plus", serialNumber: "", softwareVersion: "",
            width: 32, height: 32, brightfield: [UInt16](repeating: 99, count: 32 * 32),
            bfNativeMin: 0, bfNativeMax: 1000, luminescence: [UInt16](repeating: 1500, count: 32 * 32),
            lumNativeMin: 100, lumNativeMax: 2000, lumActualMin: 1500, lumActualMax: 1500,
            exposureMs: 1000, bfExposureMs: 50
        )
        let sFirst = BLT2Sample(
            id: UUID(), url: dir.appendingPathComponent("First.blt2"), sourceFormat: "BLT2",
            displayName: "First", modelName: "GV6000 Plus", serialNumber: "", softwareVersion: "",
            width: 32, height: 32, brightfield: [UInt16](repeating: 55, count: 32 * 32),
            bfNativeMin: 0, bfNativeMax: 1000, luminescence: [UInt16](repeating: 1200, count: 32 * 32),
            lumNativeMin: 100, lumNativeMax: 2000, lumActualMin: 1200, lumActualMax: 1200,
            exposureMs: 1000, bfExposureMs: 50
        )
        var concOpts = Exporter.BatchExportOptions()
        concOpts.exportOverlay = false
        concOpts.exportCutout = false
        concOpts.exportGrid = false
        concOpts.exportColorbar = false
        concOpts.exportRaw16TIFF = true
        concOpts.exportMetadataCSV = true
        let concRes = try Exporter.batchExportWithProgress(
            samples: [sFirst, sSecond], settings: RenderSettings(), roisBySample: [:], sharedROI: nil,
            options: concOpts, to: concurrentDir, isCancelled: { false },
            onProgress: { done, _ in
                if done == 1 {
                    // Simulate external process dropping a colliding brightfield right before Mouse commits!
                    let intruder = concurrentDir.appendingPathComponent("Mouse_brightfield_raw16.tif")
                    try? Exporter.writeRaw16TIFF(pixels: [UInt16](repeating: 666, count: 32 * 32), width: 32, height: 32, to: intruder)
                }
            }
        )
        try require(!concRes.cancelled && concRes.written == 5, "Concurrent group export count: \(concRes)")
        let concCSV = try String(contentsOf: concurrentDir.appendingPathComponent("00_Scale_Metadata.csv"), encoding: .utf8)
        try require(concCSV.contains("\"Mouse_2\","), "CSV ExportBaseName did not reflect atomic group rename: \(concCSV)")
        let reimportedMouse = try BLT2Parser.parseTIFFPair(rawURL: concurrentDir.appendingPathComponent("Mouse_2_luminescence_raw16.tif"))
        try require(reimportedMouse.brightfield?.first == 99, "Concurrent rename mispaired brightfield!")
        // Ensure zero hidden temp files remain
        let leftoverTmps = try FileManager.default.contentsOfDirectory(atPath: concurrentDir.path).filter { $0.hasPrefix(".openblt2-tmp-") }
        try require(leftoverTmps.isEmpty, "Leftover temp files found: \(leftoverTmps)")

        // Post-encode cancellation on last single item MUST return cancelled:true, written:0 with zero files!
        let lastCancelDir = dir.appendingPathComponent("last-cancel", isDirectory: true)
        try FileManager.default.createDirectory(at: lastCancelDir, withIntermediateDirectories: false)
        var singleOnlyOpts = Exporter.BatchExportOptions()
        singleOnlyOpts.exportOverlay = true
        singleOnlyOpts.exportCutout = false
        singleOnlyOpts.exportGrid = false
        singleOnlyOpts.exportColorbar = false
        singleOnlyOpts.exportMetadataCSV = false
        var cancelPoll = 0
        let lastCancelRes = try Exporter.batchExportWithProgress(
            samples: [sFirst], settings: RenderSettings(), roisBySample: [:], sharedROI: nil,
            options: singleOnlyOpts, to: lastCancelDir,
            isCancelled: {
                cancelPoll += 1
                // Cancel AFTER renderSample (poll 3) before commit!
                return cancelPoll >= 3
            },
            onProgress: nil
        )
        try require(lastCancelRes.cancelled && lastCancelRes.written == 0, "Post-render cancel failed: \(lastCancelRes)")
        let lastCancelFiles = try FileManager.default.contentsOfDirectory(atPath: lastCancelDir.path)
        try require(lastCancelFiles.isEmpty, "Cancelled last export left files behind: \(lastCancelFiles)")

        print("11) Hardened TIFF IFD/compressed/overlap, -raw BF filter, narrow sci ticks, O(1) ROI, atomic group export and post-encode cancel passed")

        // 12) Dual-model audit regressions (BLT-01, BLT-03, BLT-05, BLT-06, BLT-07)
        // BLT-01: Single raw16 export detects conflicting sibling brightfield (.tif/.tiff)
        let sibDir = dir.appendingPathComponent("sib-check", isDirectory: true)
        try FileManager.default.createDirectory(at: sibDir, withIntermediateDirectories: false)
        let sibBF = sibDir.appendingPathComponent("Exp1_brightfield_raw16.tiff")
        try Exporter.writeRaw16TIFF(pixels: [UInt16](repeating: 100, count: 4), width: 2, height: 2, to: sibBF)
        try require(Exporter.hasConflictingBrightfieldSibling(forLuminescenceURL: sibDir.appendingPathComponent("Exp1_luminescence_raw16.tif")),
                    "BLT-01: missed conflicting brightfield sibling")
        try require(!Exporter.hasConflictingBrightfieldSibling(forLuminescenceURL: sibDir.appendingPathComponent("Exp2_luminescence_raw16.tif")),
                    "BLT-01: false positive brightfield sibling")
        // BLT-01 R2: Empty prefix and instrument naming collisions are also detected
        try Exporter.writeRaw16TIFF(pixels: [UInt16](repeating: 100, count: 4), width: 2, height: 2,
                                    to: sibDir.appendingPathComponent("_brightfield_raw16.tif"))
        try require(Exporter.hasConflictingBrightfieldSibling(forLuminescenceURL: sibDir.appendingPathComponent("_luminescence_raw16.tif")),
                    "BLT-01 R2: missed empty-prefix brightfield sibling")
        try Exporter.writeRaw16TIFF(pixels: [UInt16](repeating: 100, count: 4), width: 2, height: 2,
                                    to: sibDir.appendingPathComponent("01-In vivo Brightfield[01].tif"))
        try require(Exporter.hasConflictingBrightfieldSibling(forLuminescenceURL: sibDir.appendingPathComponent("01-In vivo Luminescence[01]-raw[500,1000].tif")),
                    "BLT-01 R2: missed instrument-named brightfield sibling")

        // BLT-03: Quantitative 16-bit TIFF with Tag 270 "Open WB DERIVED" or "Magic WB DERIVED" (including >65,536 byte Tag 270) is rejected,
        // while anatomical 16-bit brightfield underlay with derived Tag 270 still loads and pairs cleanly!
        func makeTag270TIFF(_ descBytes: Data) -> Data {
            var d = Data()
            func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
            func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
            u16(0x4949); u16(42); u32(8)
            let tagCount: UInt16 = 11
            let ifdEnd = 8 + 2 + Int(tagCount) * 12 + 4
            let descOff = UInt32(ifdEnd)
            let dataOff = UInt32(ifdEnd + descBytes.count)
            u16(tagCount)
            func tag(_ id: UInt16, _ type: UInt16, _ count: UInt32, _ val: UInt32) {
                u16(id); u16(type); u32(count); u32(val)
            }
            tag(256, 4, 1, 2); tag(257, 4, 1, 2); tag(258, 3, 1, 16); tag(259, 3, 1, 1); tag(262, 3, 1, 1)
            tag(270, 2, UInt32(descBytes.count), descOff)
            tag(273, 4, 1, dataOff); tag(277, 3, 1, 1); tag(278, 4, 1, 2); tag(279, 4, 1, 8); tag(339, 3, 1, 1)
            u32(0)
            d.append(descBytes)
            for px: UInt16 in [100, 200, 300, 400] { u16(px) }
            return d
        }
        for badge in ["Open WB DERIVED", "Magic WB DERIVED"] {
            let badURL = dir.appendingPathComponent("derived_\(badge.replacingOccurrences(of: " ", with: "_")).tif")
            try makeTag270TIFF(Data((badge + "\0").utf8)).write(to: badURL)
            try require((try? BLT2Parser.parseTIFFPair(rawURL: badURL)) == nil, "BLT-03: accepted \(badge) TIFF as quantitative raw")
        }
        // BLT-03 R2: 65,537-byte Tag 270 with derived marker must NOT bypass check!
        let longDesc = Data((String(repeating: "A", count: 65_520) + " Open WB DERIVED\0").utf8)
        try require(longDesc.count == 65_537, "BLT-03 R2: test fixture length mismatch")
        let longDescURL = dir.appendingPathComponent("derived_long_tag270.tif")
        try makeTag270TIFF(longDesc).write(to: longDescURL)
        try require((try? BLT2Parser.parseTIFFPair(rawURL: longDescURL)) == nil, "BLT-03 R2: 65,537-byte Tag 270 bypassed derived check")
        // BLT-03 R2: 16-bit grayscale brightfield with derived marker MUST still pair as anatomical underlay!
        let derivedBFDir = dir.appendingPathComponent("derived-bf-underlay", isDirectory: true)
        try FileManager.default.createDirectory(at: derivedBFDir, withIntermediateDirectories: false)
        let derivedBFLum = derivedBFDir.appendingPathComponent("M1_luminescence_raw16.tif")
        let derivedBFFile = derivedBFDir.appendingPathComponent("M1_brightfield_raw16.tif")
        try Exporter.writeRaw16TIFF(pixels: [500, 600, 700, 800], width: 2, height: 2, to: derivedBFLum)
        try makeTag270TIFF(Data("Open WB DERIVED\0".utf8)).write(to: derivedBFFile)
        let parsedWithDerivedBF = try BLT2Parser.parseTIFFPair(rawURL: derivedBFLum)
        try require(parsedWithDerivedBF.brightfield == [100, 200, 300, 400],
                    "BLT-03 R2: 16-bit derived brightfield underlay was silently dropped!")

        // BLT-05: Standalone .luminescence preserves full LUT intensity even when overlay opacity/feather are lowered
        var lumModeSettings = RenderSettings()
        lumModeSettings.displayMode = .luminescence
        lumModeSettings.scaleMin = 0
        lumModeSettings.scaleMax = 1000
        lumModeSettings.lumOpacity = 0.25
        lumModeSettings.softEdgeFeather = 0.25
        let lumSample = BLT2Sample(
            id: UUID(), url: dir.appendingPathComponent("LumFidelity.tif"), sourceFormat: "TIFF",
            displayName: "LumFidelity", modelName: "TIFF", serialNumber: "", softwareVersion: "",
            width: 2, height: 2, brightfield: nil, bfNativeMin: 0, bfNativeMax: 65535,
            luminescence: [1000, 1000, 1000, 1000], lumNativeMin: 0, lumNativeMax: 1000,
            lumActualMin: 1000, lumActualMax: 1000, exposureMs: nil, bfExposureMs: nil
        )
        let lumImg = ImageRenderer.renderSample(lumSample, settings: lumModeSettings)!
        let lumBytes = lumImg.dataProvider!.data! as Data
        let lutMax = lumModeSettings.colormap.lut256
        try require(lumBytes[0] == lutMax[255 * 3] && lumBytes[1] == lutMax[255 * 3 + 1] && lumBytes[2] == lutMax[255 * 3 + 2],
                    "BLT-05: .luminescence dimmed LUT pixel under overlay opacity")

        // BLT-06: All-65535 saturated brightfield with bfAutoLevel renders white (255), not black (0)
        let satBF = BLT2Sample(
            id: UUID(), url: dir.appendingPathComponent("SatBF.blt2"), sourceFormat: "BLT2",
            displayName: "SatBF", modelName: "GV6000 Plus", serialNumber: "", softwareVersion: "",
            width: 2, height: 2, brightfield: [65535, 65535, 65535, 65535], bfNativeMin: 65535, bfNativeMax: 65535,
            luminescence: [0, 0, 0, 0], lumNativeMin: 0, lumNativeMax: 1000,
            lumActualMin: 0, lumActualMax: 0, exposureMs: 100, bfExposureMs: 10
        )
        var bfAuto = RenderSettings()
        bfAuto.displayMode = .brightfield
        bfAuto.bfAutoLevel = true
        let bfImg = ImageRenderer.renderSample(satBF, settings: bfAuto)!
        let bfBytes = bfImg.dataProvider!.data! as Data
        try require(bfBytes[0] == 255 && bfBytes[1] == 255 && bfBytes[2] == 255,
                    "BLT-06: saturated 65535 brightfield rendered dark: \(bfBytes[0])")

        // BLT-07: Duplicate displayNames across folders & pre-existing "#1" colliding name produce globally unique labels
        let dupA = BLT2Sample(
            id: UUID(), url: dir.appendingPathComponent("GroupA/Mouse1.blt2"), sourceFormat: "BLT2",
            displayName: "Mouse1", modelName: "M", serialNumber: "", softwareVersion: "",
            width: 2, height: 2, brightfield: nil, bfNativeMin: 0, bfNativeMax: 65535,
            luminescence: [1, 1, 1, 1], lumNativeMin: 0, lumNativeMax: 100, lumActualMin: 1, lumActualMax: 1,
            exposureMs: nil, bfExposureMs: nil
        )
        let dupB = BLT2Sample(
            id: UUID(), url: dir.appendingPathComponent("GroupB/Mouse1.blt2"), sourceFormat: "BLT2",
            displayName: "Mouse1", modelName: "M", serialNumber: "", softwareVersion: "",
            width: 2, height: 2, brightfield: nil, bfNativeMin: 0, bfNativeMax: 65535,
            luminescence: [1, 1, 1, 1], lumNativeMin: 0, lumNativeMax: 100, lumActualMin: 1, lumActualMax: 1,
            exposureMs: nil, bfExposureMs: nil
        )
        let labels = ImageRenderer.disambiguatedDisplayLabels(for: [dupA, dupB, lumSample])
        try require(labels[dupA.id] != labels[dupB.id] && labels[dupA.id]!.contains("GroupA") && labels[dupB.id]!.contains("GroupB"),
                    "BLT-07: duplicate displayNames not disambiguated: \(labels)")
        try require(labels[lumSample.id] == "LumFidelity", "BLT-07: unique displayName altered")
        let sameParent1 = BLT2Sample(
            id: UUID(), url: dir.appendingPathComponent("P/M.blt2"), sourceFormat: "BLT2",
            displayName: "M", modelName: "M", serialNumber: "", softwareVersion: "",
            width: 2, height: 2, brightfield: nil, bfNativeMin: 0, bfNativeMax: 65535,
            luminescence: [1, 1, 1, 1], lumNativeMin: 0, lumNativeMax: 100, lumActualMin: 1, lumActualMax: 1,
            exposureMs: nil, bfExposureMs: nil
        )
        let sameParent2 = BLT2Sample(
            id: UUID(), url: dir.appendingPathComponent("P/M.tif"), sourceFormat: "TIFF",
            displayName: "M", modelName: "M", serialNumber: "", softwareVersion: "",
            width: 2, height: 2, brightfield: nil, bfNativeMin: 0, bfNativeMax: 65535,
            luminescence: [1, 1, 1, 1], lumNativeMin: 0, lumNativeMax: 100, lumActualMin: 1, lumActualMax: 1,
            exposureMs: nil, bfExposureMs: nil
        )
        let preNamed = BLT2Sample(
            id: UUID(), url: dir.appendingPathComponent("Q/M (P) #1.blt2"), sourceFormat: "BLT2",
            displayName: "M (P) #1", modelName: "M", serialNumber: "", softwareVersion: "",
            width: 2, height: 2, brightfield: nil, bfNativeMin: 0, bfNativeMax: 65535,
            luminescence: [1, 1, 1, 1], lumNativeMin: 0, lumNativeMax: 100, lumActualMin: 1, lumActualMax: 1,
            exposureMs: nil, bfExposureMs: nil
        )
        let clashLabels = ImageRenderer.disambiguatedDisplayLabels(for: [sameParent1, sameParent2, preNamed])
        try require(Set(clashLabels.values).count == 3, "BLT-07 R2: generated #1 collided with existing name: \(clashLabels)")

        // BLT-08: Exported _brightfield_raw16 / _luminescence_raw16 suffix takes precedence over embedded instrument naming.
        let nestedDir = dir.appendingPathComponent("nested-export-reimport", isDirectory: true)
        try FileManager.default.createDirectory(at: nestedDir, withIntermediateDirectories: false)
        let nestedLum = nestedDir.appendingPathComponent("Mouse-In vivo luminescence[1]-raw[600,9600]_luminescence_raw16.tif")
        let nestedBF = nestedDir.appendingPathComponent("Mouse-In vivo luminescence[1]-raw[600,9600]_brightfield_raw16.tif")
        let otherInstrBF = nestedDir.appendingPathComponent("Mouse-In vivo brightfield[1].tif")
        try Exporter.writeRaw16TIFF(pixels: [1300, 1300, 1300, 1300], width: 2, height: 2, to: nestedLum)
        try Exporter.writeRaw16TIFF(pixels: [4000, 4000, 4000, 4000], width: 2, height: 2, to: nestedBF)
        try Exporter.writeRaw16TIFF(pixels: [5000, 5000, 5000, 5000], width: 2, height: 2, to: otherInstrBF)
        let (reimported, reimportErrs) = BLT2Parser.discoverAndLoad(urls: [nestedDir])
        try require(reimportErrs.isEmpty && reimported.count == 1,
                    "BLT-08: exported _brightfield_raw16 misclassified as luminescence (count=\(reimported.count), errs=\(reimportErrs))")
        try require(reimported[0].luminescence == [1300, 1300, 1300, 1300] && reimported[0].brightfield == [4000, 4000, 4000, 4000],
                    "BLT-08: paired wrong brightfield (got bf=\(reimported[0].brightfield?.first ?? 0))")
        try require((try? BLT2Parser.parseTIFFPair(rawURL: nestedBF)) == nil,
                    "BLT-08: direct parseTIFFPair accepted _brightfield_raw16 as luminescence")
        let siblingOnlyDir = dir.appendingPathComponent("nested-sibling-check", isDirectory: true)
        try FileManager.default.createDirectory(at: siblingOnlyDir, withIntermediateDirectories: false)
        try Exporter.writeRaw16TIFF(pixels: [5000, 5000, 5000, 5000], width: 2, height: 2,
                                    to: siblingOnlyDir.appendingPathComponent("Mouse-In vivo brightfield[1].tif"))
        try require(!Exporter.hasConflictingBrightfieldSibling(
            forLuminescenceURL: siblingOnlyDir.appendingPathComponent("Mouse-In vivo luminescence[1]-raw[600,9600]_luminescence_raw16.tif")),
            "BLT-08: _luminescence_raw16 falsely collided with instrument brightfield")

        // BLT-09: Both Open WB SIMULATION and Magic WB SIMULATION TIFFs are rejected for quantification.
        for simBadge in ["Open WB SIMULATION", "Magic WB SIMULATION"] {
            let simURL = dir.appendingPathComponent("sim_\(simBadge.replacingOccurrences(of: " ", with: "_")).tif")
            try makeTag270TIFF(Data((simBadge + "\0").utf8)).write(to: simURL)
            try require((try? BLT2Parser.parseTIFFPair(rawURL: simURL)) == nil,
                        "BLT-09: accepted \(simBadge) TIFF as quantitative raw")
        }

        // BLT-10: Single-file export refuses overwriting any loaded raw or companion brightfield source file.
        try require(Exporter.wouldOverwriteLoadedSource(nestedLum, loadedSourceURLs: [nestedLum, nestedBF]),
                    "BLT-10: missed direct overwrite of loaded luminescence source")
        try require(Exporter.wouldOverwriteLoadedSource(nestedBF, loadedSourceURLs: [nestedLum, nestedBF]),
                    "BLT-10: missed direct overwrite of loaded companion brightfield source")
        try require(!Exporter.wouldOverwriteLoadedSource(dir.appendingPathComponent("safe_export.tif"), loadedSourceURLs: [nestedLum, nestedBF]),
                    "BLT-10: false positive overwrite block for new export file")

        // P3-3: All-65535 saturated (and all-0) 16-bit TIFFs preserve strict lumNativeMin < lumNativeMax.
        let satLumURL = dir.appendingPathComponent("Sat65535_luminescence_raw16.tif")
        try Exporter.writeRaw16TIFF(pixels: [65535, 65535, 65535, 65535], width: 2, height: 2, to: satLumURL)
        let satLum = try BLT2Parser.parseTIFFPair(rawURL: satLumURL)
        try require(satLum.lumActualMin == 65535 && satLum.lumActualMax == 65535,
                    "P3-3: saturated TIFF actual min/max altered: \(satLum.lumActualMin)-\(satLum.lumActualMax)")
        try require(satLum.lumNativeMin == 65534 && satLum.lumNativeMax == 65535 && satLum.lumNativeMin < satLum.lumNativeMax,
                    "P3-3: saturated TIFF broke lumNativeMin < lumNativeMax: \(satLum.lumNativeMin)-\(satLum.lumNativeMax)")
        let zeroLumURL = dir.appendingPathComponent("Zero_luminescence_raw16.tif")
        try Exporter.writeRaw16TIFF(pixels: [0, 0, 0, 0], width: 2, height: 2, to: zeroLumURL)
        let zeroLum = try BLT2Parser.parseTIFFPair(rawURL: zeroLumURL)
        try require(zeroLum.lumNativeMin == 0 && zeroLum.lumNativeMax == 1 && zeroLum.lumNativeMin < zeroLum.lumNativeMax,
                    "P3-3: all-zero TIFF broke lumNativeMin < lumNativeMax: \(zeroLum.lumNativeMin)-\(zeroLum.lumNativeMax)")
        print("12) Dual-model audit regressions (BLT-01..BLT-10 + P3-3 saturated TIFF range) passed")
    }
}
