import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum BLT2ParseError: LocalizedError {
    case unknownChannels
    case fileTooSmall
    case invalidHeader
    case truncatedFile
    case noFramesFound
    case missingLuminescenceChannel
    case frameDimensionMismatch
    case unsupportedTIFF(String)

    var errorDescription: String? {
        switch self {
        case .unknownChannels: return "通道类型未知或重复，无法确定唯一的发光层。"
        case .fileTooSmall: return "文件体积过小，不是有效的 .blt2 原始成像文件。"
        case .invalidHeader: return "无法解析 .blt2 帧头结构或图像尺寸越界。"
        case .truncatedFile: return ".blt2 文件尾部数据截断或不完整，已拒绝读取以防错层。"
        case .noFramesFound: return "未在 .blt2 文件中找到任何有效图像帧。"
        case .missingLuminescenceChannel: return "该 .blt2 文件仅包含明场层，缺少发光通道。"
        case .frameDimensionMismatch: return ".blt2 明场与发光帧分辨率不一致，无法安全叠图。"
        case .unsupportedTIFF(let msg): return "无法读取 TIFF 图像：\(msg)"
        }
    }
}

struct BLT2Frame: Sendable {
    let width: Int
    let height: Int
    let displayMin: UInt32
    let displayMax: UInt32
    let channelType: UInt32  // 1 = brightfield, 12 = luminescence
    let exposureMs: UInt32
    let pixels: [UInt16]  // top-to-bottom row-major
}

struct BLT2Sample: Identifiable, Sendable, Equatable {
    let id: UUID
    let url: URL
    let sourceFormat: String  // "BLT2" or "TIFF"
    let displayName: String
    let modelName: String
    let serialNumber: String
    let softwareVersion: String
    let width: Int
    let height: Int
    let brightfield: [UInt16]?
    let bfNativeMin: UInt16
    let bfNativeMax: UInt16
    let luminescence: [UInt16]
    let lumNativeMin: UInt16
    let lumNativeMax: UInt16
    let lumActualMin: UInt16
    let lumActualMax: UInt16
    let exposureMs: UInt32?
    let bfExposureMs: UInt32?
    var retainedBrightfield = false

    var pixelBytes: Int { (luminescence.count + (brightfield?.count ?? 0)) * 2 }

    var formattedExposure: String {
        guard let ms = exposureMs, ms > 0 else { return "—" }
        if ms < 1000 {
            return "\(ms) ms"
        }
        return String(format: "%.2f s", Double(ms) / 1000.0)
    }

    var metadataSummary: String {
        var parts: [String] = []
        if !modelName.isEmpty { parts.append(modelName) }
        if brightfield == nil { parts.append("无明场") }
        parts.append("\(width)×\(height) 16-bit")
        if exposureMs != nil { parts.append("曝光 \(formattedExposure)") }
        return parts.joined(separator: " · ")
    }
}

enum BLT2Parser {
    static let globalHeaderSize = 1012
    static let frameHeaderSize = 376

    private static func readUInt32LE(_ data: Data, at offset: Int) -> UInt32 {
        var value: UInt32 = 0
        _ = withUnsafeMutableBytes(of: &value) { dst in
            data.copyBytes(to: dst, from: offset..<(offset + 4))
        }
        return UInt32(littleEndian: value)
    }

    private static func readUTF16String(_ data: Data, range: Range<Int>) -> String {
        guard range.lowerBound >= 0, range.upperBound <= data.count else { return "" }
        let sub = data.subdata(in: range)
        var units: [UInt16] = []
        var started = false
        var idx = 0
        while idx + 1 < sub.count {
            let lo = UInt16(sub[idx])
            let hi = UInt16(sub[idx + 1])
            let code = lo | (hi << 8)
            idx += 2
            if code == 0 {
                if started { break }
                continue
            }
            if code >= 0x20 && code <= 0x7E {
                started = true
                units.append(code)
            } else if started {
                break
            }
        }
        return String(utf16CodeUnits: units, count: units.count)
            .trimmingCharacters(in: CharacterSet(charactersIn: "() \t\r\n"))
    }

    static func parseBLT2(url: URL, id: UUID = UUID()) throws -> BLT2Sample {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard data.count >= globalHeaderSize + frameHeaderSize else {
            throw BLT2ParseError.fileTooSmall
        }

        guard readUInt32LE(data, at: 0) == 1 else { throw BLT2ParseError.invalidHeader }
        let model = readUTF16String(data, range: 106..<208)
        let serial = readUTF16String(data, range: 208..<310)
        let version = readUTF16String(data, range: 310..<360)

        var frames: [BLT2Frame] = []
        var pos = globalHeaderSize

        while pos < data.count {
            guard pos + frameHeaderSize <= data.count else {
                throw BLT2ParseError.truncatedFile
            }
            let width = Int(readUInt32LE(data, at: pos))
            let height = Int(readUInt32LE(data, at: pos + 4))
            let dispMin = readUInt32LE(data, at: pos + 12)
            let dispMax = readUInt32LE(data, at: pos + 16)
            let chType = readUInt32LE(data, at: pos + 36)
            let exposureMs = readUInt32LE(data, at: pos + 40)

            guard width > 0, width <= 16384, height > 0, height <= 16384 else {
                throw BLT2ParseError.invalidHeader
            }

            let (pixelCount, ov1) = width.multipliedReportingOverflow(by: height)
            let (pixelBytes, ov2) = pixelCount.multipliedReportingOverflow(by: 2)
            guard chType == 1 || chType == 12,
                !frames.contains(where: { $0.channelType == chType })
            else {
                throw BLT2ParseError.unknownChannels
            }
            guard !ov1, !ov2, pixelCount <= 32_000_000 else {
                throw BLT2ParseError.invalidHeader
            }
            guard pos + frameHeaderSize + pixelBytes <= data.count else {
                throw BLT2ParseError.truncatedFile
            }

            let pixelStart = pos + frameHeaderSize
            var pixels = [UInt16](repeating: 0, count: pixelCount)

            data.withUnsafeBytes { rawBuf in
                guard let basePtr = rawBuf.baseAddress else { return }
                let srcBase = basePtr.advanced(by: pixelStart)
                pixels.withUnsafeMutableBufferPointer { dstBuf in
                    guard let dstBase = dstBuf.baseAddress else { return }
                    let rowBytes = width * 2
                    for srcRow in 0..<height {
                        // BLT2 stores rows bottom-to-top (DIB convention); flip vertically
                        let dstRow = height - 1 - srcRow
                        let srcRowPtr = srcBase.advanced(by: srcRow * rowBytes)
                        let dstRowPtr = dstBase.advanced(by: dstRow * width)
                        memcpy(dstRowPtr, srcRowPtr, rowBytes)
                        #if _endian(big)
                            for col in 0..<width {
                                dstRowPtr[col] = UInt16(littleEndian: dstRowPtr[col])
                            }
                        #endif
                    }
                }
            }

            frames.append(
                BLT2Frame(
                    width: width,
                    height: height,
                    displayMin: dispMin,
                    displayMax: dispMax,
                    channelType: chType,
                    exposureMs: exposureMs,
                    pixels: pixels
                ))
            pos = pixelStart + pixelBytes
        }

        guard !frames.isEmpty else {
            throw BLT2ParseError.noFramesFound
        }

        guard let lumFrame = frames.first(where: { $0.channelType == 12 }) else {
            throw BLT2ParseError.missingLuminescenceChannel
        }
        let bfFrame = frames.first(where: { $0.channelType == 1 })

        // Strictly verify frame dimensions and buffer sizes match
        let expectedCount = lumFrame.width * lumFrame.height
        guard lumFrame.pixels.count == expectedCount else {
            throw BLT2ParseError.frameDimensionMismatch
        }
        if let bf = bfFrame {
            guard bf.width == lumFrame.width,
                bf.height == lumFrame.height,
                bf.pixels.count == expectedCount
            else {
                throw BLT2ParseError.frameDimensionMismatch
            }
        }

        let (lumMin, lumMax) = minMax(of: lumFrame.pixels)
        let bfMinVal: UInt16
        let bfMaxVal: UInt16
        if let bf = bfFrame {
            if bf.displayMax > bf.displayMin && bf.displayMax <= 65535 {
                bfMinVal = UInt16(bf.displayMin)
                bfMaxVal = UInt16(bf.displayMax)
            } else {
                let mm = minMax(of: bf.pixels)
                bfMinVal = mm.0
                bfMaxVal = mm.1
            }
        } else {
            bfMinVal = 0
            bfMaxVal = 65535
        }

        let validRange = lumFrame.displayMin < lumFrame.displayMax && lumFrame.displayMax <= 65535
        let natLumMin = validRange ? UInt16(lumFrame.displayMin) : min(lumMin, 65534)
        let natLumMax = validRange ? UInt16(lumFrame.displayMax) : max(lumMax, natLumMin + 1)

        return BLT2Sample(
            id: id,
            url: url,
            sourceFormat: "BLT2",
            displayName: url.deletingPathExtension().lastPathComponent,
            modelName: model.isEmpty ? "BLT Imager" : model,
            serialNumber: serial,
            softwareVersion: version,
            width: lumFrame.width,
            height: lumFrame.height,
            brightfield: bfFrame?.pixels,
            bfNativeMin: bfMinVal,
            bfNativeMax: bfMaxVal,
            luminescence: lumFrame.pixels,
            lumNativeMin: natLumMin,
            lumNativeMax: natLumMax,
            lumActualMin: lumMin,
            lumActualMax: lumMax,
            exposureMs: lumFrame.exposureMs > 0 ? lumFrame.exposureMs : nil,
            bfExposureMs: bfFrame?.exposureMs
        )
    }

    // Require an exact sample name, including the acquisition index in brackets.
    private static func matchingBrightfield(for raw: URL, among files: [URL]) -> URL? {
        let stem = raw.deletingPathExtension().lastPathComponent.lowercased()
        let expected: String
        if let r = stem.range(of: "-in vivo luminescence"), let end = stem.range(of: "-raw[", options: .backwards),
            r.upperBound <= end.lowerBound
        {
            expected = stem[..<r.lowerBound] + "-in vivo brightfield" + stem[r.upperBound..<end.lowerBound]
        } else if stem.hasSuffix("_luminescence_raw16") {
            expected = String(stem.dropLast("_luminescence_raw16".count)) + "_brightfield_raw16"
        } else {
            return nil
        }
        let matches = files.filter {
            $0.deletingLastPathComponent().standardizedFileURL == raw.deletingLastPathComponent().standardizedFileURL
                && ["tif", "tiff"].contains($0.pathExtension.lowercased())
                && $0.deletingPathExtension().lastPathComponent.lowercased() == expected
        }
        return matches.count == 1 ? matches.first : nil
    }

    static func parseTIFFPair(
        rawURL: URL, brightfieldURL: URL? = nil, previous: BLT2Sample? = nil
    ) throws -> BLT2Sample {
        guard !rawURL.lastPathComponent.lowercased().contains("brightfield") else {
            throw BLT2ParseError.unsupportedTIFF("请选择发光原图，明场图仅用于叠加。")
        }
        // Strictly require true 16-bit single-channel grayscale TIFF for quantitative luminescence
        let (lumPixels, w, h) = try loadStrict16BitGrayscaleTIFF(from: rawURL)
        let (lumMin, lumMax) = minMax(of: lumPixels)

        var natMin: UInt16 = lumMin
        var natMax: UInt16 = max(lumMax, min(lumMin, 65534) + 1)
        let fname = rawURL.lastPathComponent
        if let regex = try? NSRegularExpression(pattern: #"-raw\[(\d+),(\d+)\]"#, options: .caseInsensitive),
            let match = regex.firstMatch(in: fname, range: NSRange(fname.startIndex..., in: fname)),
            let r1 = Range(match.range(at: 1), in: fname),
            let r2 = Range(match.range(at: 2), in: fname),
            let v1 = UInt16(fname[r1]),
            let v2 = UInt16(fname[r2]),
            v2 > v1
        {
            natMin = v1
            natMax = v2
        }

        var resolvedBFURL = brightfieldURL
        if resolvedBFURL == nil {
            do {
                let siblings = try FileManager.default.contentsOfDirectory(
                    at: rawURL.deletingLastPathComponent(), includingPropertiesForKeys: nil)
                resolvedBFURL = matchingBrightfield(for: rawURL, among: siblings)
            } catch {
                // A single-file sandbox grant may exclude listing the parent directory.
                // Never reuse anatomy for changed data or a genuinely missing companion.
                let e = error as NSError
                let denied = (error as? CocoaError)?.code == .fileReadNoPermission ||
                    (e.domain == NSPOSIXErrorDomain && (e.code == Int(EACCES) || e.code == Int(EPERM)))
                if denied, var prior = previous, prior.brightfield != nil,
                   prior.url.standardizedFileURL == rawURL.standardizedFileURL,
                   prior.width == w, prior.height == h, prior.luminescence == lumPixels {
                    prior.retainedBrightfield = true
                    return prior
                }
            }
        }

        var bfPixels: [UInt16]? = nil
        var bfMin: UInt16 = 0
        var bfMax: UInt16 = 65535
        if let bfURL = resolvedBFURL,
            let (bfArr, bw, bh) = try? loadDisplayBrightfieldUInt16(from: bfURL),
            bw == w && bh == h && bfArr.count == w * h
        {
            bfPixels = bfArr
            let mm = minMax(of: bfArr)
            bfMin = mm.0
            bfMax = mm.1
        }

        let cleanName = rawURL.deletingPathExtension().lastPathComponent
            .replacingOccurrences(of: "-In vivo luminescence", with: "", options: .caseInsensitive)

        return BLT2Sample(
            id: previous?.id ?? UUID(),
            url: rawURL,
            sourceFormat: "TIFF",
            displayName: cleanName,
            modelName: "16-bit TIFF",
            serialNumber: "",
            softwareVersion: "",
            width: w,
            height: h,
            brightfield: bfPixels,
            bfNativeMin: bfMin,
            bfNativeMax: bfMax,
            luminescence: lumPixels,
            lumNativeMin: natMin,
            lumNativeMax: natMax,
            lumActualMin: lumMin,
            lumActualMax: lumMax,
            exposureMs: nil,
            bfExposureMs: nil
        )
    }

    // ImageIO can expose signed integers as an unsigned CGImage. Check the source
    // directory before using its decoded samples for quantitative measurements.
    private static func hasUnsignedSamples(_ data: Data) -> Bool {
        guard data.count >= 8 else { return false }
        let little = data[0] == 0x49
        guard (little || data[0] == 0x4d), data[1] == data[0] else { return false }
        func integer(_ offset: Int, _ size: Int) -> Int? {
            guard offset >= 0, offset <= data.count - size else { return nil }
            var value: UInt64 = 0
            for i in 0..<size {
                let byte = data[offset + (little ? size - 1 - i : i)]
                value = (value << 8) | UInt64(byte)
            }
            return Int(exactly: value)
        }
        let bigTIFF = integer(2, 2) == 43
        if bigTIFF {
            guard integer(4, 2) == 8, integer(6, 2) == 0 else { return false }
        } else if integer(2, 2) != 42 {
            return false
        }
        let offsetSize = bigTIFF ? 8 : 4
        let countSize = bigTIFF ? 8 : 2
        let entrySize = bigTIFF ? 20 : 12
        guard let directory = integer(offsetSize, offsetSize), directory >= 2 * offsetSize,
              let count = integer(directory, countSize),
              count <= (data.count - directory - countSize) / entrySize else { return false }
        for i in 0..<count {
            let entry = directory + countSize + i * entrySize
            guard integer(entry, 2) == 339 else { continue } // SampleFormat defaults to unsigned when absent.
            guard integer(entry + 2, 2) == 3, integer(entry + 4, offsetSize) == 1,
                  integer(entry + 4 + offsetSize, 2) == 1 else { return false }
        }
        return true
    }

    private static func tiffSource(_ url: URL, quantitative: Bool = false) throws -> CGImageSource {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
            (CGImageSourceGetType(src) as String?) == UTType.tiff.identifier,
            CGImageSourceGetCount(src) == 1,
            let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
            let w = props[kCGImagePropertyPixelWidth] as? Int,
            let h = props[kCGImagePropertyPixelHeight] as? Int,
            w > 0, h > 0, w <= 16384, h <= 16384, w * h <= 32_000_000,
            (props[kCGImagePropertyOrientation] as? Int ?? 1) == 1
        else {
            throw BLT2ParseError.unsupportedTIFF("需要单页、正向且不超过 3200 万像素的 TIFF。")
        }
        if quantitative && !hasUnsignedSamples(data) {
            throw BLT2ParseError.unsupportedTIFF("定量仅支持无符号 16 位灰度原图，请检查 TIFF 像素类型。")
        }
        return src
    }

    /// Strict 16-bit single-component unsigned monochrome TIFF loader (rejects 8-bit/RGB rendered TIFFs)
    private static func loadStrict16BitGrayscaleTIFF(from url: URL) throws -> ([UInt16], Int, Int) {
        let src = try tiffSource(url, quantitative: true)
        guard let cgImage = CGImageSourceCreateImageAtIndex(src, 0, nil),
            CGImageSourceGetStatusAtIndex(src, 0) == .statusComplete
        else {
            throw BLT2ParseError.unsupportedTIFF("\(url.lastPathComponent) 无法解码")
        }
        let isMono = (cgImage.colorSpace?.model == .monochrome)
        let isFloat = cgImage.bitmapInfo.contains(.floatComponents)
        guard cgImage.bitsPerComponent == 16,
            cgImage.bitsPerPixel == 16,
            isMono,
            !isFloat,
            let provider = cgImage.dataProvider,
            let cfData = provider.data
        else {
            throw BLT2ParseError.unsupportedTIFF(
                "「\(url.lastPathComponent)」是 \(cgImage.bitsPerComponent)-bit (\(cgImage.bitsPerPixel)bpp) 非原始 16-bit 灰度发光图；请打开 .blt2 或 *-raw*.tif"
            )
        }

        let w = cgImage.width
        let h = cgImage.height
        let bpr = cgImage.bytesPerRow
        let dataLen = CFDataGetLength(cfData)
        guard w > 0, h > 0, bpr >= w * 2, dataLen >= (h - 1) * bpr + w * 2 else {
            throw BLT2ParseError.unsupportedTIFF("TIFF 像素缓冲区尺寸异常")
        }

        let bytes = CFDataGetBytePtr(cfData)!
        let isBigEndian = cgImage.bitmapInfo.contains(.byteOrder16Big)
        var out = [UInt16](repeating: 0, count: w * h)
        out.withUnsafeMutableBufferPointer { dst in
            guard let dstBase = dst.baseAddress else { return }
            for row in 0..<h {
                let rowPtr = bytes.advanced(by: row * bpr)
                let dstRow = dstBase.advanced(by: row * w)
                if !isBigEndian {
                    memcpy(dstRow, rowPtr, w * 2)
                } else {
                    for col in 0..<w {
                        let hi = UInt16(rowPtr[col * 2])
                        let lo = UInt16(rowPtr[col * 2 + 1])
                        dstRow[col] = (hi << 8) | lo
                    }
                }
            }
        }
        return (out, w, h)
    }

    /// Flexible grayscale loader strictly for anatomical brightfield underlay (supports 8-bit RGB or 16-bit gray)
    private static func loadDisplayBrightfieldUInt16(from url: URL) throws -> ([UInt16], Int, Int) {
        if let strict = try? loadStrict16BitGrayscaleTIFF(from: url) {
            return strict
        }
        let src = try tiffSource(url)
        guard let cgImage = CGImageSourceCreateImageAtIndex(src, 0, nil),
            // Never reinterpret rejected 16-bit gray data as an 8-bit display image.
            !(cgImage.bitsPerComponent == 16 && cgImage.colorSpace?.model == .monochrome),
            CGImageSourceGetStatusAtIndex(src, 0) == .statusComplete
        else {
            throw BLT2ParseError.unsupportedTIFF(url.lastPathComponent)
        }
        let w = cgImage.width
        let h = cgImage.height
        let count = w * h
        let colorSpace = CGColorSpaceCreateDeviceGray()
        var gray8 = [UInt8](repeating: 0, count: count)
        try gray8.withUnsafeMutableBytes { storage in
            guard
                let ctx = CGContext(
                    data: storage.baseAddress,
                    width: w,
                    height: h,
                    bitsPerComponent: 8,
                    bytesPerRow: w,
                    space: colorSpace,
                    bitmapInfo: CGImageAlphaInfo.none.rawValue
                )
            else {
                throw BLT2ParseError.unsupportedTIFF("无法创建明场灰度解码上下文")
            }
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        var out = [UInt16](repeating: 0, count: count)
        for i in 0..<count {
            out[i] = UInt16(gray8[i]) * 257
        }
        return (out, w, h)
    }

    static func minMax(of arr: [UInt16]) -> (UInt16, UInt16) {
        guard !arr.isEmpty else { return (0, 0) }
        var lo: UInt16 = .max
        var hi: UInt16 = 0
        arr.withUnsafeBufferPointer { buf in
            for v in buf {
                if v < lo { lo = v }
                if v > hi { hi = v }
            }
        }
        return (lo, hi)
    }

    static func discoverAndLoad(
        urls: [URL], availableBytes: Int = 1_073_741_824, replacing existing: [String: BLT2Sample] = [:]
    ) -> ([BLT2Sample], [String]) {
        let granted = urls.filter { $0.startAccessingSecurityScopedResource() }
        defer { granted.forEach { $0.stopAccessingSecurityScopedResource() } }
        var budget = availableBytes
        var targetFiles: [URL] = []
        let fm = FileManager.default

        func scanFolder(_ folder: URL, depth: Int) {
            guard depth <= 2,
                let items = try? fm.contentsOfDirectory(
                    at: folder, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])
            else {
                return
            }
            let sorted = items.sorted {
                $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
            }
            let blt2s = sorted.filter { $0.pathExtension.lowercased() == "blt2" }
            if !blt2s.isEmpty {
                targetFiles.append(contentsOf: blt2s)
            } else {
                let rawTifs = sorted.filter {
                    let ext = $0.pathExtension.lowercased()
                    return (ext == "tif" || ext == "tiff")
                        && ($0.lastPathComponent.lowercased().contains("-raw")
                            || $0.deletingPathExtension().lastPathComponent.lowercased().hasSuffix("_luminescence_raw16"))
                }
                targetFiles.append(contentsOf: rawTifs)
            }
            for item in sorted {
                let isDir = (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                if isDir {
                    scanFolder(item, depth: depth + 1)
                }
            }
        }

        let sortedInputs = urls.sorted {
            $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
        }
        for url in sortedInputs {
            let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            if isDir {
                scanFolder(url, depth: 0)
            } else {
                let ext = url.pathExtension.lowercased()
                if ext == "blt2" || ext == "tif" || ext == "tiff" {
                    targetFiles.append(url)
                }
            }
        }

        var loaded: [BLT2Sample] = []
        var errors: [String] = []
        var seen = Set<String>()

        targetFiles = targetFiles.filter { seen.insert($0.standardizedFileURL.path).inserted }
        let pairs = targetFiles.compactMap { matchingBrightfield(for: $0, among: targetFiles) }
        let companions = Set(pairs)
        for file in targetFiles where !companions.contains(file) {
            let path = file.standardizedFileURL.path
            let previous = existing[path]
            do {
                let sample = try autoreleasepool {
                    if file.pathExtension.lowercased() == "blt2" {
                        return try parseBLT2(url: file, id: previous?.id ?? UUID())
                    }
                    return try parseTIFFPair(
                        rawURL: file, brightfieldURL: matchingBrightfield(for: file, among: pairs), previous: previous)
                }
                let cost = sample.pixelBytes - (previous?.pixelBytes ?? 0)
                guard cost <= budget else {
                    errors.append("\(file.lastPathComponent)：超出 1 GiB 图像缓存上限，未导入。请分批打开。")
                    continue
                }
                budget -= cost
                // Reuse the original buffers for unchanged large folders.
                if let previous, previous == sample {
                    loaded.append(previous)
                } else {
                    loaded.append(sample)
                }
            } catch {
                errors.append("\(file.lastPathComponent): \(error.localizedDescription)")
            }
        }
        return (loaded, errors)
    }
}
