import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum ExportError: LocalizedError {
    case noSamplesSelected
    case imageRenderFailed(String)
    case destinationCreationFailed(URL)
    case writeFailed(URL)
    case inconsistentScaleForGrid
    case missingBrightfield

    var errorDescription: String? {
        switch self {
        case .noSamplesSelected: return "未勾选任何样本，无法执行导出。"
        case .imageRenderFailed(let detail): return "渲染导出图像失败：\(detail)"
        case .destinationCreationFailed(let u): return "无法创建目标文件：\(u.lastPathComponent)"
        case .writeFailed(let u): return "写入文件失败：\(u.lastPathComponent)"
        case .inconsistentScaleForGrid: return "导出多样本拼图或共用标尺时，必须开启「全组统一标尺」。"
        case .missingBrightfield: return "样本缺少明场，无法导出明场图或叠图。请补充配对图像，或改用发光图或透明层。"
        }
    }
}

enum ExportImageFormat: String, CaseIterable, Identifiable, Sendable {
    case png = "PNG"
    case tiff = "TIFF"

    var id: String { rawValue }

    var fileExtension: String {
        switch self {
        case .png: return "png"
        case .tiff: return "tif"
        }
    }

    var contentType: UTType {
        switch self {
        case .png: return .png
        case .tiff: return .tiff
        }
    }
}

enum Exporter {
    static func writePNG(_ image: CGImage, to url: URL, dpi: Double = 300.0) throws {
        guard
            let dest = CGImageDestinationCreateWithURL(
                url as CFURL,
                UTType.png.identifier as CFString,
                1,
                nil
            )
        else {
            throw ExportError.destinationCreationFailed(url)
        }
        let props: [CFString: Any] = [
            kCGImagePropertyDPIWidth: dpi,
            kCGImagePropertyDPIHeight: dpi,
        ]
        CGImageDestinationAddImage(dest, image, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            throw ExportError.writeFailed(url)
        }
    }

    /// Lossless 300 DPI sRGB/RGBA TIFF suitable for journal submission (preserves alpha for cutouts/transparent bars).
    static func writeTIFF(_ image: CGImage, to url: URL, dpi: Double = 300.0) throws {
        guard
            let dest = CGImageDestinationCreateWithURL(
                url as CFURL,
                UTType.tiff.identifier as CFString,
                1,
                nil
            )
        else {
            throw ExportError.destinationCreationFailed(url)
        }
        let tiffProps: [CFString: Any] = [
            kCGImagePropertyTIFFCompression: 5  // Lossless LZW
        ]
        let props: [CFString: Any] = [
            kCGImagePropertyTIFFDictionary: tiffProps,
            kCGImagePropertyDPIWidth: dpi,
            kCGImagePropertyDPIHeight: dpi,
        ]
        CGImageDestinationAddImage(dest, image, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            throw ExportError.writeFailed(url)
        }
    }

    static func writeImage(
        _ image: CGImage, format: ExportImageFormat, to url: URL, dpi: Double = 300.0
    ) throws {
        switch format {
        case .png:
            try writePNG(image, to: url, dpi: dpi)
        case .tiff:
            try writeTIFF(image, to: url, dpi: dpi)
        }
    }

    static func writeRaw16TIFF(pixels: [UInt16], width: Int, height: Int, to url: URL) throws {
        guard width > 0, height > 0, pixels.count == width * height else {
            throw ExportError.imageRenderFailed("16-bit 像素数组长度与分辨率不匹配")
        }
        let byteCount = width * height * 2
        let rawData = pixels.withUnsafeBufferPointer { buf in
            Data(bytes: buf.baseAddress!, count: byteCount)
        }
        guard let provider = CGDataProvider(data: rawData as CFData) else {
            throw ExportError.imageRenderFailed("无法构造 TIFF 数据提供器")
        }
        let colorSpace = CGColorSpaceCreateDeviceGray()
        let bitmapInfo = CGBitmapInfo(
            rawValue: CGImageAlphaInfo.none.rawValue | CGBitmapInfo.byteOrder16Little.rawValue)
        guard
            let cgImage = CGImage(
                width: width,
                height: height,
                bitsPerComponent: 16,
                bitsPerPixel: 16,
                bytesPerRow: width * 2,
                space: colorSpace,
                bitmapInfo: bitmapInfo,
                provider: provider,
                decode: nil,
                shouldInterpolate: false,
                intent: .defaultIntent
            )
        else {
            throw ExportError.imageRenderFailed("无法创建 16-bit CGImage")
        }

        guard
            let dest = CGImageDestinationCreateWithURL(
                url as CFURL,
                UTType.tiff.identifier as CFString,
                1,
                nil
            )
        else {
            throw ExportError.destinationCreationFailed(url)
        }
        let tiffProps: [CFString: Any] = [
            kCGImagePropertyTIFFCompression: 1  // Uncompressed lossless
        ]
        let props: [CFString: Any] = [
            kCGImagePropertyTIFFDictionary: tiffProps,
            kCGImagePropertyDPIWidth: 300.0,
            kCGImagePropertyDPIHeight: 300.0,
        ]
        CGImageDestinationAddImage(dest, cgImage, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            throw ExportError.writeFailed(url)
        }
    }

    /// Safe RFC 4180 CSV cell escaping + spreadsheet formula-injection neutralization
    static func escapeCSV(_ value: String) -> String {
        var s = value
        if let first = s.trimmingCharacters(in: .whitespacesAndNewlines).first,
            ["=", "+", "-", "@", "\t", "\r"].contains(first)
        {
            s = "'" + s
        }
        let escaped = s.replacingOccurrences(of: "\"", with: "\"\"")
        return "\"\(escaped)\""
    }

    /// Safe TSV cell escaping for clipboard paste into Excel / GraphPad
    static func escapeTSV(_ value: String) -> String {
        var s =
            value
            .replacingOccurrences(of: "\t", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
        if let first = s.trimmingCharacters(in: .whitespacesAndNewlines).first, ["=", "+", "-", "@"].contains(first) {
            s = "'" + s
        }
        return s
    }

    static func sanitizeFilenameComponent(_ raw: String) -> String {
        let forbidden = CharacterSet(charactersIn: "/:\\?%*|\"<>")
        let parts = raw.components(separatedBy: forbidden)
        let joined = parts.joined(separator: "_").trimmingCharacters(in: .whitespacesAndNewlines)
        return joined.isEmpty ? "sample" : joined
    }

    /// Generate collision-free unique base names across the entire batch and existing target directory
    static func uniqueExportNames(for samples: [BLT2Sample], in directory: URL, suffixes: [String]) -> [UUID: String] {
        let fm = FileManager.default
        var used = Set<String>()
        var mapping: [UUID: String] = [:]

        // Check for duplicate raw displayNames within batch to add parent folder context automatically
        var nameCounts: [String: Int] = [:]
        for s in samples {
            let base = sanitizeFilenameComponent(s.displayName)
            nameCounts[base, default: 0] += 1
        }

        for s in samples {
            let rawBase = sanitizeFilenameComponent(s.displayName)
            var candidate = rawBase
            if (nameCounts[rawBase] ?? 0) > 1 {
                let parent = sanitizeFilenameComponent(s.url.deletingLastPathComponent().lastPathComponent)
                if !parent.isEmpty && !rawBase.hasPrefix(parent) {
                    candidate = "\(parent)_\(rawBase)"
                }
            }

            func collides(_ base: String) -> Bool {
                if used.contains(base.lowercased()) { return true }
                for suf in suffixes {
                    if fm.fileExists(atPath: directory.appendingPathComponent(base + suf).path) {
                        return true
                    }
                }
                return false
            }

            if collides(candidate) {
                var idx = 2
                while collides("\(candidate)_\(idx)") {
                    idx += 1
                }
                candidate = "\(candidate)_\(idx)"
            }
            used.insert(candidate.lowercased())
            mapping[s.id] = candidate
        }
        return mapping
    }

    private static func uniqueTopLevelURL(_ baseName: String, ext: String, in directory: URL) -> URL {
        let fm = FileManager.default
        var url = directory.appendingPathComponent("\(baseName).\(ext)")
        var idx = 2
        while fm.fileExists(atPath: url.path) {
            url = directory.appendingPathComponent("\(baseName)_\(idx).\(ext)")
            idx += 1
        }
        return url
    }

    struct BatchExportOptions: Sendable {
        var hasOutput: Bool {
            exportOverlay || exportOverlayWithScale || exportLuminescence || exportCutout || exportBrightfield
                || exportRaw16TIFF || exportGrid || exportColorbar || exportMetadataCSV
        }

        var imageFormat: ExportImageFormat = .png
        var forceUnifiedScale: Bool = true
        var exportOverlay: Bool = true
        var exportOverlayWithScale: Bool = false
        var exportLuminescence: Bool = false
        var exportCutout: Bool = true
        var exportBrightfield: Bool = false
        var exportRaw16TIFF: Bool = false
        var exportGrid: Bool = true
        var gridDisplayMode: DisplayMode = .overlay
        var exportColorbar: Bool = true
        var exportMetadataCSV: Bool = true

        var requiresBrightfield: Bool {
            exportOverlay || exportBrightfield
                || (exportGrid && gridDisplayMode.requiresBrightfield)
        }
    }

    struct BatchExportResult: Sendable {
        let written: Int
        let cancelled: Bool
    }

    static func batchExport(
        samples: [BLT2Sample],
        settings: RenderSettings,
        roisBySample: [UUID: ROIRegion],
        sharedROI: ROIRegion?,
        options: BatchExportOptions,
        to directory: URL
    ) throws -> Int {
        try batchExportWithProgress(
            samples: samples,
            settings: settings,
            roisBySample: roisBySample,
            sharedROI: sharedROI,
            options: options,
            to: directory,
            isCancelled: { false },
            onProgress: nil
        ).written
    }

    static func batchExportWithProgress(
        samples: [BLT2Sample],
        settings: RenderSettings,
        roisBySample: [UUID: ROIRegion],
        sharedROI: ROIRegion?,
        options: BatchExportOptions,
        to directory: URL,
        isCancelled: () -> Bool,
        onProgress: ((Int, Int) -> Void)?
    ) throws -> BatchExportResult {
        guard !samples.isEmpty else {
            throw ExportError.noSamplesSelected
        }

        // Single consistent RenderSettings snapshot for the entire batch
        var snapshot = settings
        snapshot.sanitize()
        snapshot.useUnifiedScale = options.forceUnifiedScale
        if !snapshot.useUnifiedScale && (options.exportGrid || options.exportColorbar) {
            throw ExportError.inconsistentScaleForGrid
        }
        if options.requiresBrightfield && samples.contains(where: { $0.brightfield == nil }) {
            throw ExportError.missingBrightfield
        }

        let ext = options.imageFormat.fileExtension
        var suffixes: [String] = []
        if options.exportOverlay { suffixes.append("_overlay.\(ext)") }
        if options.exportOverlayWithScale { suffixes.append("_with_scale.\(ext)") }
        if options.exportLuminescence { suffixes.append("_luminescence.\(ext)") }
        if options.exportCutout { suffixes.append("_cutout.\(ext)") }
        if options.exportBrightfield { suffixes.append("_brightfield.\(ext)") }
        if options.exportRaw16TIFF {
            suffixes.append("_luminescence_raw16.tif")
            suffixes.append("_brightfield_raw16.tif")
        }
        let nameMap = uniqueExportNames(for: samples, in: directory, suffixes: suffixes)

        let totalSteps = samples.count + (options.exportGrid ? 1 : 0) + (options.exportColorbar ? 1 : 0)
            + (options.exportMetadataCSV ? 1 : 0)
        var completedSteps = 0
        onProgress?(0, max(totalSteps, 1))

        var count = 0
        var csvRows: [String] = [
            "ExportBaseName,Sample,SourceFile,Width,Height,Exposure_ms,ScaleMode,UnifiedScale,ScaleMin,ScaleMax,Colormap,ActualMin,ActualMax,ROI_Pixels,ROI_TotalCounts,ROI_NetAboveMin,ROI_Mean,ROI_Max,ROI_PopulationSD"
        ]

        var overlaySettings = snapshot
        overlaySettings.displayMode = .overlay

        var lumSettings = snapshot
        lumSettings.displayMode = .luminescence

        var cutoutSettings = snapshot
        cutoutSettings.displayMode = .cutout
        cutoutSettings.transparentBelowMin = true

        var bfSettings = snapshot
        bfSettings.displayMode = .brightfield

        for sample in samples {
            if isCancelled() { return BatchExportResult(written: count, cancelled: true) }
            let exportBase = nameMap[sample.id] ?? sanitizeFilenameComponent(sample.displayName)

            if options.exportOverlay {
                guard let img = ImageRenderer.renderSample(sample, settings: overlaySettings) else {
                    throw ExportError.imageRenderFailed("\(sample.displayName) 叠图渲染失败")
                }
                try writeImage(
                    img, format: options.imageFormat,
                    to: directory.appendingPathComponent("\(exportBase)_overlay.\(ext)"))
                count += 1
            }

            if options.exportOverlayWithScale {
                let compositeSettings = sample.brightfield != nil ? overlaySettings : lumSettings
                guard let img = ImageRenderer.renderSampleWithColorbar(sample, settings: compositeSettings) else {
                    throw ExportError.imageRenderFailed("\(sample.displayName) 带标尺组合图渲染失败")
                }
                try writeImage(
                    img, format: options.imageFormat,
                    to: directory.appendingPathComponent("\(exportBase)_with_scale.\(ext)"))
                count += 1
            }

            if options.exportLuminescence {
                guard let img = ImageRenderer.renderSample(sample, settings: lumSettings) else {
                    throw ExportError.imageRenderFailed("\(sample.displayName) 发光图渲染失败")
                }
                try writeImage(
                    img, format: options.imageFormat,
                    to: directory.appendingPathComponent("\(exportBase)_luminescence.\(ext)"))
                count += 1
            }

            if options.exportCutout {
                guard let img = ImageRenderer.renderSample(sample, settings: cutoutSettings) else {
                    throw ExportError.imageRenderFailed("\(sample.displayName) 透明层渲染失败")
                }
                try writeImage(
                    img, format: options.imageFormat,
                    to: directory.appendingPathComponent("\(exportBase)_cutout.\(ext)"))
                count += 1
            }

            if options.exportBrightfield {
                guard let img = ImageRenderer.renderSample(sample, settings: bfSettings) else {
                    throw ExportError.imageRenderFailed("\(sample.displayName) 明场图渲染失败")
                }
                try writeImage(
                    img, format: options.imageFormat,
                    to: directory.appendingPathComponent("\(exportBase)_brightfield.\(ext)"))
                count += 1
            }

            if options.exportRaw16TIFF {
                let lumURL = directory.appendingPathComponent("\(exportBase)_luminescence_raw16.tif")
                try writeRaw16TIFF(pixels: sample.luminescence, width: sample.width, height: sample.height, to: lumURL)
                count += 1
                if sample.sourceFormat == "BLT2", let bf = sample.brightfield {
                    let bfURL = directory.appendingPathComponent("\(exportBase)_brightfield_raw16.tif")
                    try writeRaw16TIFF(pixels: bf, width: sample.width, height: sample.height, to: bfURL)
                    count += 1
                }
            }

            let (lo, hi) = snapshot.effectiveRange(for: sample)
            let effectiveROI = roisBySample[sample.id] ?? sharedROI
            let stats = effectiveROI.flatMap {
                ImageRenderer.computeROIStats(sample: sample, roi: $0, settings: snapshot)
            }
            let scaleMode = snapshot.useLogScale ? "Log10" : "Linear"
            let expStr = sample.exposureMs.map(String.init) ?? ""
            let roiCols: String
            if let st = stats {
                roiCols =
                    "\(st.pixelCount),\(String(format: "%.1f", st.totalCounts)),\(String(format: "%.1f", st.netTotalAboveMin)),\(String(format: "%.2f", st.mean)),\(st.maxVal),\(String(format: "%.2f", st.stdDev))"
            } else {
                roiCols = ",,,,,"
            }
            csvRows.append(
                [
                    escapeCSV(exportBase),
                    escapeCSV(sample.displayName),
                    escapeCSV(sample.url.lastPathComponent),
                    "\(sample.width)",
                    "\(sample.height)",
                    expStr,
                    scaleMode,
                    snapshot.useUnifiedScale ? "true" : "false",
                    "\(Int(lo.rounded()))",
                    "\(Int(hi.rounded()))",
                    escapeCSV(snapshot.colormap.shortName),
                    "\(sample.lumActualMin)",
                    "\(sample.lumActualMax)",
                    roiCols,
                ].joined(separator: ","))
            completedSteps += 1
            onProgress?(completedSteps, max(totalSteps, 1))
        }

        if options.exportGrid {
            if isCancelled() { return BatchExportResult(written: count, cancelled: true) }
            var gridSettings = snapshot
            gridSettings.displayMode = options.gridDisplayMode
            if gridSettings.displayMode == .cutout { gridSettings.transparentBelowMin = true }
            guard let gridImg = ImageRenderer.renderFigureGrid(samples: samples, settings: gridSettings) else {
                throw ExportError.imageRenderFailed("多样本拼图渲染失败")
            }
            try writeImage(
                gridImg, format: options.imageFormat,
                to: uniqueTopLevelURL("00_Figure_Grid", ext: ext, in: directory))
            count += 1
            completedSteps += 1
            onProgress?(completedSteps, max(totalSteps, 1))
        }

        if options.exportColorbar, let first = samples.first {
            if isCancelled() { return BatchExportResult(written: count, cancelled: true) }
            let (lo, hi) = snapshot.effectiveRange(for: first)
            guard
                let barImg = ImageRenderer.renderColorbar(lo: lo, hi: hi, settings: snapshot, width: 320, height: 1100)
            else {
                throw ExportError.imageRenderFailed("独立标尺渲染失败")
            }
            try writeImage(
                barImg, format: options.imageFormat,
                to: uniqueTopLevelURL("00_Colorbar", ext: ext, in: directory))
            count += 1
            completedSteps += 1
            onProgress?(completedSteps, max(totalSteps, 1))
        }

        if options.exportMetadataCSV {
            if isCancelled() { return BatchExportResult(written: count, cancelled: true) }
            let csv = csvRows.joined(separator: "\n") + "\n"
            try csv.write(
                to: uniqueTopLevelURL("00_Scale_Metadata", ext: "csv", in: directory), atomically: true, encoding: .utf8
            )
            count += 1
            completedSteps += 1
            onProgress?(completedSteps, max(totalSteps, 1))
        }

        return BatchExportResult(written: count, cancelled: false)
    }
}
