import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import zlib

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
        case .unknownChannels: return L10n.tr("通道类型未知或重复，无法确定唯一的发光层。")
        case .fileTooSmall: return L10n.tr("文件体积过小，不是有效的 .blt2 原始成像文件。")
        case .invalidHeader: return L10n.tr("无法解析 .blt2 帧头结构或图像尺寸越界。")
        case .truncatedFile: return L10n.tr(".blt2 文件尾部数据截断或不完整，已拒绝读取以防错层。")
        case .noFramesFound: return L10n.tr("未在 .blt2 文件中找到任何有效图像帧。")
        case .missingLuminescenceChannel: return L10n.tr("该 .blt2 文件仅包含明场层，缺少发光通道。")
        case .frameDimensionMismatch: return L10n.tr(".blt2 明场与发光帧分辨率不一致，无法安全叠图。")
        case .unsupportedTIFF(let msg): return L10n.fmt("无法读取 TIFF 图像：%@", msg)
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
    var brightfieldURL: URL? = nil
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
        if brightfield == nil { parts.append(L10n.tr("无明场")) }
        parts.append(L10n.fmt("%lld×%lld · 16 位", width, height))
        if exposureMs != nil { parts.append(L10n.fmt("曝光 %@", formattedExposure)) }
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
        if stem.hasSuffix("_luminescence_raw16") {
            expected = String(stem.dropLast("_luminescence_raw16".count)) + "_brightfield_raw16"
        } else if let r = stem.range(of: "-in vivo luminescence"), let end = stem.range(of: "-raw[", options: .backwards),
            r.upperBound <= end.lowerBound
        {
            expected = stem[..<r.lowerBound] + "-in vivo brightfield" + stem[r.upperBound..<end.lowerBound]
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

    private static func isLikelyBrightfieldFilename(_ url: URL) -> Bool {
        let stem = url.deletingPathExtension().lastPathComponent.lowercased()
        if stem.hasSuffix("_brightfield_raw16") {
            return true
        }
        if stem.hasSuffix("_luminescence_raw16") || stem.contains("-in vivo luminescence") {
            return false
        }
        if stem.contains("-in vivo brightfield")
            || stem.hasSuffix("_brightfield")
            || stem.hasSuffix("-brightfield")
            || stem == "brightfield"
            || stem.range(
                of: #"(^|[_\-\s])brightfield(\[\d+\])?([_\-\s]+raw(16)?(\[\s*\d+(\s*,\s*\d+)?\s*\])?)?$"#,
                options: .regularExpression
            ) != nil
        {
            return true
        }
        return false
    }

    private static func isRenderedExportTIFF(_ url: URL) -> Bool {
        let stem = url.deletingPathExtension().lastPathComponent.lowercased()
        if stem.hasSuffix("_luminescence_raw16") || stem.hasSuffix("_brightfield_raw16") {
            return false
        }
        if stem.range(of: #"^00_(figure_grid|colorbar)(_\d+)?$"#, options: .regularExpression) != nil {
            return true
        }
        let renderedSuffixes = ["_overlay", "_with_scale", "_luminescence", "_cutout", "_brightfield"]
        return renderedSuffixes.contains { stem.hasSuffix($0) }
    }

    static func parseTIFFPair(
        rawURL: URL, brightfieldURL: URL? = nil, previous: BLT2Sample? = nil
    ) throws -> BLT2Sample {
        guard !isLikelyBrightfieldFilename(rawURL) else {
            throw BLT2ParseError.unsupportedTIFF(L10n.tr("请选择发光原图，明场图仅用于叠加。"))
        }
        // Strictly require true 16-bit single-channel grayscale TIFF for quantitative luminescence
        let (lumPixels, w, h) = try loadStrict16BitGrayscaleTIFF(from: rawURL)
        let (lumMin, lumMax) = minMax(of: lumPixels)

        var natMin: UInt16 = min(lumMin, 65534)
        var natMax: UInt16 = max(lumMax, natMin + 1)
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
            modelName: "TIFF",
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
            bfExposureMs: nil,
            brightfieldURL: bfPixels != nil ? resolvedBFURL : nil
        )
    }

    private static func verifyPackBits(
        _ data: Data, offset: Int, length: Int, expectedBytes: UInt64
    ) -> Bool {
        guard offset >= 0, length > 0, offset <= data.count - length else { return false }
        let end = offset + length
        var idx = offset
        var decoded: UInt64 = 0
        while idx < end && decoded < expectedBytes {
            let header = Int8(bitPattern: data[idx])
            idx += 1
            if header >= 0 {
                let run = Int(header) + 1
                guard idx <= end - run else { return false }
                idx += run
                decoded += UInt64(run)
            } else if header != -128 {
                let run = 1 - Int(header)
                guard idx < end else { return false }
                idx += 1
                decoded += UInt64(run)
            }
        }
        return decoded == expectedBytes
    }

    private static func verifyDeflate(
        _ data: Data, offset: Int, length: Int, expectedBytes: UInt64
    ) -> Bool {
        guard offset >= 0, length > 0, offset <= data.count - length else { return false }
        return data.withUnsafeBytes { rawBuf -> Bool in
            guard let base = rawBuf.baseAddress else { return false }
            let srcStart = base.advanced(by: offset).assumingMemoryBound(to: Bytef.self)
            var stream = z_stream()
            guard inflateInit_(&stream, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
                return false
            }
            defer { inflateEnd(&stream) }
            var remainingIn = length
            var inPtr = srcStart
            var scratch = [UInt8](repeating: 0, count: 16_384)
            var decoded: UInt64 = 0

            while true {
                if stream.avail_in == 0 && remainingIn > 0 {
                    let chunk = min(remainingIn, Int(UInt32.max))
                    stream.next_in = UnsafeMutablePointer(mutating: inPtr)
                    stream.avail_in = uInt(chunk)
                    inPtr = inPtr.advanced(by: chunk)
                    remainingIn -= chunk
                }
                let status: Int32 = scratch.withUnsafeMutableBufferPointer { outBuf in
                    stream.next_out = outBuf.baseAddress
                    stream.avail_out = uInt(outBuf.count)
                    let before = stream.avail_out
                    let res = inflate(&stream, Z_NO_FLUSH)
                    decoded += UInt64(before - stream.avail_out)
                    return res
                }
                if decoded > expectedBytes { return false }
                if status == Z_STREAM_END {
                    return decoded == expectedBytes
                }
                if status != Z_OK {
                    return false
                }
                if stream.avail_in == 0 && remainingIn == 0 && stream.avail_out > 0 {
                    return false
                }
            }
        }
    }

    private static func verifyTIFFLZW(
        _ data: Data, offset: Int, length: Int, expectedBytes: UInt64
    ) -> Bool {
        guard offset >= 0, length > 0, offset <= data.count - length else { return false }
        return data.withUnsafeBytes { rawBuf -> Bool in
            guard let base = rawBuf.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return false }
            let end = offset + length
            var bytePos = offset
            var bitBuf: UInt32 = 0
            var bitsInBuf = 0

            func readCode(_ width: Int) -> Int? {
                while bitsInBuf < width {
                    guard bytePos < end else { return nil }
                    bitBuf = (bitBuf << 8) | UInt32(base[bytePos])
                    bytePos += 1
                    bitsInBuf += 8
                }
                bitsInBuf -= width
                let mask = UInt32((1 << width) - 1)
                return Int((bitBuf >> bitsInBuf) & mask)
            }

            let clearCode = 256
            let eoiCode = 257
            var entryLen = [Int](repeating: 0, count: 4096)
            for i in 0..<256 { entryLen[i] = 1 }
            var codeSize = 9
            var nextCode = 258
            var oldCode = -1
            var decoded: UInt64 = 0
            var sawEOI = false

            while let code = readCode(codeSize) {
                if code == clearCode {
                    codeSize = 9
                    nextCode = 258
                    oldCode = -1
                    continue
                }
                if code == eoiCode {
                    sawEOI = true
                    break
                }
                if oldCode == -1 {
                    guard code < 256 else { return false }
                    decoded += 1
                    if decoded > expectedBytes { return false }
                    oldCode = code
                    continue
                }
                let outLen: Int
                if code < nextCode {
                    outLen = entryLen[code]
                } else if code == nextCode {
                    outLen = entryLen[oldCode] + 1
                } else {
                    return false
                }
                decoded += UInt64(outLen)
                if decoded > expectedBytes { return false }
                if nextCode < 4096 {
                    entryLen[nextCode] = entryLen[oldCode] + 1
                    nextCode += 1
                    if nextCode == 511 {
                        codeSize = 10
                    } else if nextCode == 1023 {
                        codeSize = 11
                    } else if nextCode == 2047 {
                        codeSize = 12
                    }
                }
                oldCode = code
            }
            return decoded == expectedBytes && (sawEOI || bytePos == end)
        }
    }

    private static func verifyTIFFBlockPayload(
        compression: UInt64, data: Data, offset: UInt64, byteLen: UInt64, expectedBytes: UInt64
    ) -> Bool {
        guard let offInt = Int(exactly: offset), let lenInt = Int(exactly: byteLen) else { return false }
        switch compression {
        case 1:
            return byteLen >= expectedBytes
        case 5:
            return verifyTIFFLZW(data, offset: offInt, length: lenInt, expectedBytes: expectedBytes)
        case 8, 32946:
            return verifyDeflate(data, offset: offInt, length: lenInt, expectedBytes: expectedBytes)
        case 32773:
            return verifyPackBits(data, offset: offInt, length: lenInt, expectedBytes: expectedBytes)
        default:
            return false
        }
    }

    // ImageIO can upscale 10/12/14-bit samples to 16-bit, accept signed integers as unsigned,
    // zero-pad truncated uncompressed or compressed strips, read IFD metadata as pixels, or
    // attach an inverted decode array for WhiteIsZero TIFFs.
    // Validate the raw TIFF/BigTIFF IFD tags, non-overlapping metadata ranges, and payload integrity.
    private static func validateTIFFStructure(
        _ data: Data, expectedWidth: Int, expectedHeight: Int, quantitative: Bool, rejectDerived: Bool = true
    ) -> String? {
        guard data.count >= 8 else { return L10n.tr("TIFF 文件头不完整。") }
        let little = data[0] == 0x49
        guard (little || data[0] == 0x4d), data[1] == data[0] else { return L10n.tr("无效的 TIFF 字节序标记。") }

        func readUInt64(_ offset: Int, _ size: Int) -> UInt64? {
            guard size > 0, size <= 8, offset >= 0, offset <= data.count - size else { return nil }
            var value: UInt64 = 0
            for i in 0..<size {
                let byte = data[offset + (little ? size - 1 - i : i)]
                value = (value << 8) | UInt64(byte)
            }
            return value
        }

        func readInt(_ offset: Int, _ size: Int) -> Int? {
            guard let v = readUInt64(offset, size) else { return nil }
            return Int(exactly: v)
        }

        let version = readInt(2, 2)
        let bigTIFF = version == 43
        if bigTIFF {
            guard readInt(4, 2) == 8, readInt(6, 2) == 0 else { return L10n.tr("不支持的 BigTIFF 头格式。") }
        } else if version != 42 {
            return L10n.tr("无效的 TIFF 版本标识。")
        }

        let offsetSize = bigTIFF ? 8 : 4
        let countSize = bigTIFF ? 8 : 2
        let entrySize = bigTIFF ? 20 : 12

        guard let directory = readInt(offsetSize, offsetSize),
            directory >= 2 * offsetSize,
            let entryCount = readInt(directory, countSize),
            entryCount > 0,
            entryCount <= (data.count - directory - countSize) / entrySize
        else {
            return L10n.tr("TIFF IFD 目录结构越界或不完整。")
        }

        let ifdEnd = directory + countSize + entryCount * entrySize + offsetSize
        guard ifdEnd <= data.count else {
            return L10n.tr("TIFF IFD 目录结构越界或不完整。")
        }

        var reservedRanges: [Range<UInt64>] = [
            0..<UInt64(2 * offsetSize),
            UInt64(directory)..<UInt64(ifdEnd),
        ]

        func typeElementSize(_ type: Int) -> Int? {
            switch type {
            case 1, 2, 6, 7: return 1
            case 3, 8: return 2
            case 4, 9, 11, 13: return 4
            case 5, 10, 12, 16, 17, 18: return 8
            default: return nil
            }
        }

        func readUnsignedIntegers(entryOffset: Int, type: Int, count: Int) -> [UInt64]? {
            guard count > 0, count <= 1_000_000 else { return nil }
            let elemSize: Int
            switch type {
            case 1: elemSize = 1
            case 3: elemSize = 2
            case 4: elemSize = 4
            case 16 where bigTIFF: elemSize = 8
            default: return nil
            }
            let (totalBytes, ov) = count.multipliedReportingOverflow(by: elemSize)
            guard !ov else { return nil }
            let valueFieldOffset = entryOffset + 4 + offsetSize
            let startOffset: Int
            if totalBytes <= offsetSize {
                startOffset = valueFieldOffset
            } else {
                guard let ptr = readInt(valueFieldOffset, offsetSize),
                    ptr >= 0, ptr <= data.count - totalBytes
                else { return nil }
                startOffset = ptr
            }
            var values: [UInt64] = []
            values.reserveCapacity(count)
            for idx in 0..<count {
                guard let v = readUInt64(startOffset + idx * elemSize, elemSize) else { return nil }
                values.append(v)
            }
            return values
        }

        func readASCIIString(entryOffset: Int, type: Int, count: Int) -> String? {
            guard (type == 2 || type == 1 || type == 7), count > 0, count <= 4 * 1024 * 1024 else { return nil }
            let valueFieldOffset = entryOffset + 4 + offsetSize
            let startOffset: Int
            if count <= offsetSize {
                startOffset = valueFieldOffset
            } else {
                guard let ptr = readInt(valueFieldOffset, offsetSize),
                    ptr >= 0, ptr <= data.count - count
                else { return nil }
                startOffset = ptr
            }
            let slice = data.subdata(in: startOffset..<(startOffset + count))
            let cleaned = slice.map { $0 == 0 ? UInt8(0x20) : $0 }
            return String(decoding: cleaned, as: UTF8.self)
        }

        var ifdWidth: UInt64?
        var ifdHeight: UInt64?
        var bitsPerSample: [UInt64]?
        var compression: UInt64 = 1
        var photometric: UInt64?
        var imageDescription: String?
        var unreadableImageDescription = false
        var orientation: UInt64 = 1
        var samplesPerPixel: UInt64 = 1
        var rowsPerStrip: UInt64?
        var stripOffsets: [UInt64]?
        var stripByteCounts: [UInt64]?
        var planarConfig: UInt64 = 1
        var tileWidth: UInt64?
        var tileLength: UInt64?
        var tileOffsets: [UInt64]?
        var tileByteCounts: [UInt64]?
        var sampleFormat: [UInt64]?
        var hasExtraSamples = false

        for i in 0..<entryCount {
            let entry = directory + countSize + i * entrySize
            guard let tag = readInt(entry, 2),
                let type = readInt(entry + 2, 2),
                let count = readInt(entry + 4, offsetSize),
                let elemSize = typeElementSize(type)
            else { continue }

            let (entryBytes, ovEntry) = count.multipliedReportingOverflow(by: elemSize)
            if !ovEntry && entryBytes > offsetSize {
                let valueFieldOffset = entry + 4 + offsetSize
                if let ptr = readInt(valueFieldOffset, offsetSize),
                    ptr >= 0, ptr <= data.count - entryBytes
                {
                    reservedRanges.append(UInt64(ptr)..<UInt64(ptr + entryBytes))
                }
            }

            switch tag {
            case 256:
                guard let vals = readUnsignedIntegers(entryOffset: entry, type: type, count: count), vals.count == 1
                else { return L10n.tr("TIFF 宽度标签无效。") }
                ifdWidth = vals[0]
            case 257:
                guard let vals = readUnsignedIntegers(entryOffset: entry, type: type, count: count), vals.count == 1
                else { return L10n.tr("TIFF 高度标签无效。") }
                ifdHeight = vals[0]
            case 258:
                guard let vals = readUnsignedIntegers(entryOffset: entry, type: type, count: count) else {
                    return L10n.tr("TIFF 位深标签无效。")
                }
                bitsPerSample = vals
            case 259:
                guard let vals = readUnsignedIntegers(entryOffset: entry, type: type, count: count), vals.count == 1
                else { return L10n.tr("TIFF 压缩标签无效。") }
                compression = vals[0]
            case 262:
                guard let vals = readUnsignedIntegers(entryOffset: entry, type: type, count: count), vals.count == 1
                else { return L10n.tr("TIFF 光度解释标签无效。") }
                photometric = vals[0]
            case 270:
                if count > 0 {
                    if let parsed = readASCIIString(entryOffset: entry, type: type, count: count) {
                        imageDescription = parsed
                    } else {
                        unreadableImageDescription = true
                    }
                }
            case 273:
                guard let vals = readUnsignedIntegers(entryOffset: entry, type: type, count: count) else {
                    return L10n.tr("TIFF 像素偏移表损坏或截断。")
                }
                stripOffsets = vals
            case 274:
                guard let vals = readUnsignedIntegers(entryOffset: entry, type: type, count: count), vals.count == 1
                else { return L10n.tr("TIFF 方向标签无效。") }
                orientation = vals[0]
            case 277:
                guard let vals = readUnsignedIntegers(entryOffset: entry, type: type, count: count), vals.count == 1
                else { return L10n.tr("TIFF 通道数标签无效。") }
                samplesPerPixel = vals[0]
            case 278:
                guard let vals = readUnsignedIntegers(entryOffset: entry, type: type, count: count), vals.count == 1
                else { return L10n.tr("TIFF 分条行数标签无效。") }
                rowsPerStrip = vals[0]
            case 279:
                guard let vals = readUnsignedIntegers(entryOffset: entry, type: type, count: count) else {
                    return L10n.tr("TIFF 像素字节长度表损坏或截断。")
                }
                stripByteCounts = vals
            case 284:
                guard let vals = readUnsignedIntegers(entryOffset: entry, type: type, count: count), vals.count == 1
                else { return L10n.tr("TIFF 平面配置标签无效。") }
                planarConfig = vals[0]
            case 322:
                guard let vals = readUnsignedIntegers(entryOffset: entry, type: type, count: count), vals.count == 1
                else { return L10n.tr("TIFF 瓦片宽度标签无效。") }
                tileWidth = vals[0]
            case 323:
                guard let vals = readUnsignedIntegers(entryOffset: entry, type: type, count: count), vals.count == 1
                else { return L10n.tr("TIFF 瓦片高度标签无效。") }
                tileLength = vals[0]
            case 324:
                guard let vals = readUnsignedIntegers(entryOffset: entry, type: type, count: count) else {
                    return L10n.tr("TIFF 瓦片偏移表损坏或截断。")
                }
                tileOffsets = vals
            case 325:
                guard let vals = readUnsignedIntegers(entryOffset: entry, type: type, count: count) else {
                    return L10n.tr("TIFF 瓦片字节长度表损坏或截断。")
                }
                tileByteCounts = vals
            case 338:
                if count > 0 { hasExtraSamples = true }
            case 339:
                guard let vals = readUnsignedIntegers(entryOffset: entry, type: type, count: count) else {
                    return L10n.tr("定量仅支持无符号 16 位灰度原图，请检查 TIFF 像素类型。")
                }
                sampleFormat = vals
            default:
                break
            }
        }

        guard ifdWidth == UInt64(expectedWidth), ifdHeight == UInt64(expectedHeight) else {
            return L10n.tr("TIFF 头尺寸与解码分辨率不一致。")
        }
        guard orientation == 1 else {
            return L10n.tr("需要单页、正向且不超过 3200 万像素的 TIFF。")
        }
        guard planarConfig == 1 || planarConfig == 2 else {
            return L10n.tr("TIFF 平面配置标签无效。")
        }
        let losslessCompressions: Set<UInt64> = [1, 5, 8, 32773, 32946]
        if quantitative {
            guard samplesPerPixel == 1, !hasExtraSamples else {
                return L10n.tr("定量仅支持单通道 16 位灰度原图，请打开 .blt2 或原始单通道 TIFF。")
            }
            guard let bps = bitsPerSample, bps.count == 1, bps[0] == 16 else {
                let actual = bitsPerSample?.first.map { L10n.fmt("%llu 位", $0) } ?? L10n.tr("非 16 位")
                return L10n.fmt("定量仅支持原始 16 位无符号灰度 TIFF（当前为 %@），拒绝自动位深缩放。", actual)
            }
            if let sf = sampleFormat {
                guard sf.count == 1, sf[0] == 1 else {
                    return L10n.tr("定量仅支持无符号 16 位灰度原图，请检查 TIFF 像素类型。")
                }
            }
            guard photometric == 1 else {
                return L10n.tr("定量仅支持黑底递增（BlackIsZero）的原始灰度 TIFF，已拒绝反相或彩色图像。")
            }
            guard losslessCompressions.contains(compression) else {
                return L10n.fmt("不支持该 TIFF 压缩方式（编码 %llu），请使用无压缩或无损 16 位 TIFF。", compression)
            }
            if rejectDerived {
                if unreadableImageDescription {
                    return L10n.tr("TIFF 描述标签异常或过大，无法确认图像来源。")
                }
                if let desc = imageDescription?.lowercased(),
                    desc.contains("open wb derived") || desc.contains("magic wb derived")
                    || desc.contains("open wb simulation") || desc.contains("magic wb simulation")
                {
                    return L10n.tr("定量仅支持原始仪器 16 位灰度图，已拒绝 Open WB 派生的显示副本。")
                }
            }
        } else {
            guard samplesPerPixel >= 1, samplesPerPixel <= 8 else {
                return L10n.tr("TIFF 通道数标签无效。")
            }
        }

        let effectiveBPS: [UInt64] = bitsPerSample ?? [UInt64](repeating: 1, count: Int(samplesPerPixel))
        guard effectiveBPS.count == Int(samplesPerPixel), effectiveBPS.allSatisfy({ $0 >= 1 && $0 <= 64 }) else {
            return L10n.tr("TIFF 位深标签无效。")
        }

        func overlapsReserved(_ off: UInt64, _ byteLen: UInt64) -> Bool {
            let end = off + byteLen
            return reservedRanges.contains { off < $0.upperBound && end > $0.lowerBound }
        }

        func hasInternalOverlap(_ ranges: [(UInt64, UInt64)]) -> Bool {
            guard ranges.count > 1 else { return false }
            let sorted = ranges.sorted { $0.0 == $1.0 ? $0.1 < $1.1 : $0.0 < $1.0 }
            for i in 1..<sorted.count {
                if sorted[i].0 < sorted[i - 1].1 {
                    return true
                }
            }
            return false
        }

        func ceilDiv(_ a: UInt64, _ b: UInt64) -> UInt64 {
            a == 0 ? 0 : ((a - 1) / b) + 1
        }

        let fileLen = UInt64(data.count)
        let shouldVerifyPayload = quantitative || losslessCompressions.contains(compression)

        if let offsets = stripOffsets, let counts = stripByteCounts {
            let rps = rowsPerStrip.map { min($0, UInt64(expectedHeight)) } ?? UInt64(expectedHeight)
            guard rps > 0 else { return L10n.tr("TIFF 分条行数无效。") }
            let stripsPerPlane64 = ceilDiv(UInt64(expectedHeight), rps)
            let planeCount64: UInt64 = planarConfig == 2 ? samplesPerPixel : 1
            let (expectedStrips64, ovS) = stripsPerPlane64.multipliedReportingOverflow(by: planeCount64)
            guard !ovS, let stripsPerPlane = Int(exactly: stripsPerPlane64),
                let expectedStrips = Int(exactly: expectedStrips64),
                offsets.count == expectedStrips, counts.count == expectedStrips
            else {
                return L10n.tr("TIFF 像素分条不完整，文件可能已截断。")
            }
            let chunkyBitsPerPixel = effectiveBPS.reduce(0, +)
            var blockRanges: [(UInt64, UInt64)] = []
            blockRanges.reserveCapacity(expectedStrips)
            for i in 0..<expectedStrips {
                let off = offsets[i]
                let byteLen = counts[i]
                guard byteLen > 0, off <= fileLen, byteLen <= fileLen - off else {
                    return L10n.tr("TIFF 像素数据截断或不完整，已拒绝读取以防补零失真。")
                }
                guard !overlapsReserved(off, byteLen) else {
                    return L10n.tr("TIFF 像素数据与文件头或目录元数据重叠，文件结构异常。")
                }
                blockRanges.append((off, off + byteLen))
                if shouldVerifyPayload {
                    let planeIdx = i / stripsPerPlane
                    let stripIdxInPlane = i % stripsPerPlane
                    let startRow = UInt64(stripIdxInPlane) * rps
                    let stripRows = min(rps, UInt64(expectedHeight) - startRow)
                    let bitsPerPx = planarConfig == 2 ? effectiveBPS[planeIdx] : chunkyBitsPerPixel
                    let (rowBits, ovR) = UInt64(expectedWidth).multipliedReportingOverflow(by: bitsPerPx)
                    guard !ovR else { return L10n.tr("TIFF 原始像素字节数不足，文件已截断。") }
                    let rowBytes = ceilDiv(rowBits, 8)
                    let (requiredBytes, ovB) = stripRows.multipliedReportingOverflow(by: rowBytes)
                    guard !ovB,
                        verifyTIFFBlockPayload(
                            compression: compression, data: data, offset: off, byteLen: byteLen,
                            expectedBytes: requiredBytes
                        )
                    else {
                        return L10n.tr("TIFF 原始像素字节数不足，文件已截断。")
                    }
                }
            }
            guard !hasInternalOverlap(blockRanges) else {
                return L10n.tr("TIFF 像素数据区间存在重叠，文件结构异常。")
            }
            return nil
        }

        if let tw = tileWidth, let th = tileLength, let offsets = tileOffsets, let counts = tileByteCounts {
            guard tw > 0, th > 0 else { return L10n.tr("TIFF 瓦片尺寸无效。") }
            let tilesAcross = ceilDiv(UInt64(expectedWidth), tw)
            let tilesDown = ceilDiv(UInt64(expectedHeight), th)
            let (tilesPerPlane64, ov) = tilesAcross.multipliedReportingOverflow(by: tilesDown)
            let planeCount64: UInt64 = planarConfig == 2 ? samplesPerPixel : 1
            let (expectedTiles64, ovP) = tilesPerPlane64.multipliedReportingOverflow(by: planeCount64)
            guard !ov, !ovP, let tilesPerPlane = Int(exactly: tilesPerPlane64),
                let expectedTiles = Int(exactly: expectedTiles64),
                offsets.count == expectedTiles, counts.count == expectedTiles
            else {
                return L10n.tr("TIFF 瓦片数量不完整，文件可能已截断。")
            }
            let chunkyBitsPerPixel = effectiveBPS.reduce(0, +)
            var blockRanges: [(UInt64, UInt64)] = []
            blockRanges.reserveCapacity(expectedTiles)
            for i in 0..<expectedTiles {
                let off = offsets[i]
                let byteLen = counts[i]
                guard byteLen > 0, off <= fileLen, byteLen <= fileLen - off else {
                    return L10n.tr("TIFF 瓦片像素数据截断或不完整，已拒绝读取以防补零失真。")
                }
                guard !overlapsReserved(off, byteLen) else {
                    return L10n.tr("TIFF 像素数据与文件头或目录元数据重叠，文件结构异常。")
                }
                blockRanges.append((off, off + byteLen))
                if shouldVerifyPayload {
                    let planeIdx = i / tilesPerPlane
                    let bitsPerPx = planarConfig == 2 ? effectiveBPS[planeIdx] : chunkyBitsPerPixel
                    let (rowBits, ov1) = tw.multipliedReportingOverflow(by: bitsPerPx)
                    guard !ov1 else { return L10n.tr("TIFF 瓦片原始像素字节数不足，文件已截断。") }
                    let rowBytes = ceilDiv(rowBits, 8)
                    let (tileBytes, ov2) = th.multipliedReportingOverflow(by: rowBytes)
                    guard !ov2,
                        verifyTIFFBlockPayload(
                            compression: compression, data: data, offset: off, byteLen: byteLen,
                            expectedBytes: tileBytes
                        )
                    else {
                        return L10n.tr("TIFF 瓦片原始像素字节数不足，文件已截断。")
                    }
                }
            }
            guard !hasInternalOverlap(blockRanges) else {
                return L10n.tr("TIFF 像素数据区间存在重叠，文件结构异常。")
            }
            return nil
        }

        return L10n.tr("TIFF 缺少完整的像素位置或长度索引，无法安全读取。")
    }

    private static func tiffSource(_ url: URL, quantitative: Bool = false, rejectDerived: Bool = true) throws -> CGImageSource {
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
            throw BLT2ParseError.unsupportedTIFF(L10n.tr("需要单页、正向且不超过 3200 万像素的 TIFF。"))
        }
        if let reason = validateTIFFStructure(data, expectedWidth: w, expectedHeight: h, quantitative: quantitative, rejectDerived: rejectDerived) {
            throw BLT2ParseError.unsupportedTIFF(reason)
        }
        return src
    }

    /// Strict 16-bit single-component unsigned monochrome TIFF loader (rejects 8/10/12/14-bit, RGB, signed, inverted, or truncated TIFFs)
    private static func loadStrict16BitGrayscaleTIFF(from url: URL, rejectDerived: Bool = true) throws -> ([UInt16], Int, Int) {
        let src = try tiffSource(url, quantitative: true, rejectDerived: rejectDerived)
        guard let cgImage = CGImageSourceCreateImageAtIndex(src, 0, nil),
            CGImageSourceGetStatusAtIndex(src, 0) == .statusComplete
        else {
            throw BLT2ParseError.unsupportedTIFF(L10n.fmt("%@ 无法解码", url.lastPathComponent))
        }
        let isMono = (cgImage.colorSpace?.model == .monochrome)
        let isFloat = cgImage.bitmapInfo.contains(.floatComponents)
        guard cgImage.bitsPerComponent == 16,
            cgImage.bitsPerPixel == 16,
            isMono,
            !isFloat,
            cgImage.decode == nil,
            let provider = cgImage.dataProvider,
            let cfData = provider.data
        else {
            throw BLT2ParseError.unsupportedTIFF(
                L10n.fmt(
                    "「%@」是 %lld 位（%lld bpp）非原始 16 位灰度发光图；请打开 .blt2 或原始 16 位 TIFF。",
                    url.lastPathComponent, cgImage.bitsPerComponent, cgImage.bitsPerPixel
                )
            )
        }

        let w = cgImage.width
        let h = cgImage.height
        let bpr = cgImage.bytesPerRow
        let dataLen = CFDataGetLength(cfData)
        guard w > 0, h > 0, bpr >= w * 2, dataLen >= (h - 1) * bpr + w * 2 else {
            throw BLT2ParseError.unsupportedTIFF(L10n.tr("TIFF 像素缓冲区尺寸异常"))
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

    /// Flexible grayscale loader strictly for anatomical brightfield underlay (supports 8-bit RGB or 16-bit gray, including derived display underlays)
    private static func loadDisplayBrightfieldUInt16(from url: URL) throws -> ([UInt16], Int, Int) {
        if let strict = try? loadStrict16BitGrayscaleTIFF(from: url, rejectDerived: false) {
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
                throw BLT2ParseError.unsupportedTIFF(L10n.tr("无法创建明场灰度解码上下文"))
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
                    guard ext == "tif" || ext == "tiff", !isRenderedExportTIFF($0), !isLikelyBrightfieldFilename($0)
                    else { return false }
                    let stem = $0.deletingPathExtension().lastPathComponent.lowercased()
                    return stem.contains("-raw") || stem.hasSuffix("_luminescence_raw16")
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
                    errors.append(L10n.fmt("%@：超出 1 GiB 图像缓存上限，未导入。请分批打开。", file.lastPathComponent))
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
