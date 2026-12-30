import CoreGraphics
import Darwin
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
    case refusesOverwritingLoadedSource(URL)
    case partialBatchFailure(written: Int, directoryName: String, underlyingDescription: String)

    var errorDescription: String? {
        switch self {
        case .noSamplesSelected: return L10n.tr("未勾选任何样本，无法执行导出。")
        case .imageRenderFailed(let detail): return L10n.fmt("渲染导出图像失败：%@", detail)
        case .destinationCreationFailed(let u): return L10n.fmt("无法创建目标文件：%@", u.lastPathComponent)
        case .writeFailed(let u): return L10n.fmt("写入文件失败：%@", u.lastPathComponent)
        case .inconsistentScaleForGrid: return L10n.tr("导出多样本拼图或共用标尺时，必须开启「全组统一标尺」。")
        case .missingBrightfield: return L10n.tr("样本缺少明场，无法导出明场图或叠图。请补充配对图像，或改用发光图或透明层。")
        case .refusesOverwritingLoadedSource(let u):
            return L10n.fmt("不能覆盖当前已打开的原始数据文件「%@」，请另存为其他文件名或目录。", u.lastPathComponent)
        case .partialBatchFailure(let written, let directoryName, let detail):
            return L10n.fmt("%@\n\n失败前已在「%@」中生成并保留 %lld 个文件。", detail, directoryName, written)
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
    private static func encodePNG(_ image: CGImage, dpi: Double = 300.0) throws -> Data {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data as CFMutableData, UTType.png.identifier as CFString, 1, nil)
        else {
            throw ExportError.imageRenderFailed(L10n.tr("无法创建 PNG 编码器"))
        }
        let props: [CFString: Any] = [
            kCGImagePropertyDPIWidth: dpi,
            kCGImagePropertyDPIHeight: dpi,
        ]
        CGImageDestinationAddImage(dest, image, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            throw ExportError.imageRenderFailed(L10n.tr("PNG 编码失败"))
        }
        return data as Data
    }

    private static func encodeTIFF(_ image: CGImage, dpi: Double = 300.0) throws -> Data {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data as CFMutableData, UTType.tiff.identifier as CFString, 1, nil)
        else {
            throw ExportError.imageRenderFailed(L10n.tr("无法创建 TIFF 编码器"))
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
            throw ExportError.imageRenderFailed(L10n.tr("TIFF 编码失败"))
        }
        return data as Data
    }

    private static func encodeImage(_ image: CGImage, format: ExportImageFormat, dpi: Double = 300.0) throws -> Data {
        switch format {
        case .png: return try encodePNG(image, dpi: dpi)
        case .tiff: return try encodeTIFF(image, dpi: dpi)
        }
    }

    private static func encodeRaw16TIFF(pixels: [UInt16], width: Int, height: Int) throws -> Data {
        guard width > 0, height > 0, pixels.count == width * height else {
            throw ExportError.imageRenderFailed(L10n.tr("16 位像素数组长度与分辨率不匹配"))
        }
        let byteCount = width * height * 2
        let rawData = pixels.withUnsafeBufferPointer { buf in
            Data(bytes: buf.baseAddress!, count: byteCount)
        }
        guard let provider = CGDataProvider(data: rawData as CFData) else {
            throw ExportError.imageRenderFailed(L10n.tr("无法构造 TIFF 数据提供器"))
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
            throw ExportError.imageRenderFailed(L10n.tr("无法创建 16 位 CGImage"))
        }
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data as CFMutableData, UTType.tiff.identifier as CFString, 1, nil)
        else {
            throw ExportError.imageRenderFailed(L10n.tr("无法创建 16 位 TIFF 编码器"))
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
            throw ExportError.imageRenderFailed(L10n.tr("16 位 TIFF 编码失败"))
        }
        return data as Data
    }

    /// Writes complete data to a hidden temporary file inside `directory` so readers never observe partial files.
    private static func writeStagedTempFile(_ data: Data, in directory: URL) throws -> URL {
        let tempURL = directory.appendingPathComponent(".openblt2-tmp-\(UUID().uuidString)")
        let fd = tempURL.withUnsafeFileSystemRepresentation { cPath -> Int32 in
            guard let cPath else {
                errno = EINVAL
                return -1
            }
            return Darwin.open(cPath, O_WRONLY | O_CREAT | O_EXCL, S_IRUSR | S_IWUSR)
        }
        guard fd >= 0 else {
            throw ExportError.destinationCreationFailed(tempURL)
        }
        let writeOK: Bool = data.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return true }
            var remaining = rawBuf.count
            var offset = 0
            while remaining > 0 {
                let written = Darwin.write(fd, base.advanced(by: offset), remaining)
                if written < 0 {
                    if errno == EINTR { continue }
                    return false
                }
                if written == 0 { return false }
                offset += written
                remaining -= written
            }
            return true
        }
        let closeOK = Darwin.close(fd) == 0
        if !writeOK || !closeOK {
            try? FileManager.default.removeItem(at: tempURL)
            throw ExportError.writeFailed(tempURL)
        }
        // Restore standard 0644 permissions before publishing.
        tempURL.withUnsafeFileSystemRepresentation { cPath in
            if let cPath { _ = Darwin.chmod(cPath, S_IRUSR | S_IWUSR | S_IRGRP | S_IROTH) }
        }
        return tempURL
    }

    private enum ExclusiveCommitResult {
        case committed(movedTemp: Bool, destIdentity: FileIdentity)
        case exists
    }

    /// Atomically publishes a finished staged file to `destURL` without ever overwriting an existing file.
    /// Captures the staged inode BEFORE rename/link (or from open fd via fstat on copy fallback) so rollback
    /// can strictly prove file identity without a post-commit TOCTOU window.
    private static func commitStagedFileExclusively(
        from tempURL: URL, to destURL: URL, keepTempOnCopyOrLink: Bool = false
    ) throws -> ExclusiveCommitResult {
        guard let tempIdentity = fileIdentity(of: tempURL) else {
            throw ExportError.writeFailed(tempURL)
        }
        let renameErr: Int32 = tempURL.withUnsafeFileSystemRepresentation { src in
            destURL.withUnsafeFileSystemRepresentation { dst in
                guard let src, let dst else { return EINVAL }
                if Darwin.renameatx_np(AT_FDCWD, src, AT_FDCWD, dst, UInt32(RENAME_EXCL)) == 0 {
                    return 0
                }
                return errno
            }
        }
        if renameErr == 0 {
            return .committed(movedTemp: true, destIdentity: tempIdentity)
        }
        if renameErr == EEXIST { return .exists }

        // Fallback for non-APFS/network filesystems that do not support RENAME_EXCL: atomic POSIX hard-link + unlink.
        if renameErr == ENOTSUP || renameErr == EINVAL {
            let linkErr: Int32 = tempURL.withUnsafeFileSystemRepresentation { src in
                destURL.withUnsafeFileSystemRepresentation { dst in
                    guard let src, let dst else { return EINVAL }
                    if Darwin.link(src, dst) == 0 { return 0 }
                    return errno
                }
            }
            if linkErr == 0 {
                if !keepTempOnCopyOrLink { try? FileManager.default.removeItem(at: tempURL) }
                return .committed(movedTemp: false, destIdentity: tempIdentity)
            }
            if linkErr == EEXIST { return .exists }
            // Final fallback for filesystems without hard links (e.g. FAT32/exFAT): exclusive create + write.
            if linkErr == ENOTSUP || linkErr == EPERM || linkErr == EMLINK {
                let data = try Data(contentsOf: tempURL)
                let fd = destURL.withUnsafeFileSystemRepresentation { cPath -> Int32 in
                    guard let cPath else {
                        errno = EINVAL
                        return -1
                    }
                    return Darwin.open(cPath, O_WRONLY | O_CREAT | O_EXCL, S_IRUSR | S_IWUSR | S_IRGRP | S_IROTH)
                }
                if fd < 0 {
                    if errno == EEXIST { return .exists }
                    throw ExportError.destinationCreationFailed(destURL)
                }
                var st = stat()
                let fstatOK = Darwin.fstat(fd, &st) == 0
                let ok: Bool = fstatOK && data.withUnsafeBytes { rawBuf in
                    guard let base = rawBuf.baseAddress else { return true }
                    var remaining = rawBuf.count
                    var offset = 0
                    while remaining > 0 {
                        let written = Darwin.write(fd, base.advanced(by: offset), remaining)
                        if written < 0 {
                            if errno == EINTR { continue }
                            return false
                        }
                        if written == 0 { return false }
                        offset += written
                        remaining -= written
                    }
                    return true
                }
                let synced = ok && (Darwin.fsync(fd) == 0 || errno == ENOTSUP || errno == EINVAL)
                let closed = Darwin.close(fd) == 0
                if !fstatOK || !synced || !closed {
                    if fstatOK {
                        let createdID = FileIdentity(dev: st.st_dev, ino: st.st_ino)
                        if fileIdentity(of: destURL) == createdID {
                            try? FileManager.default.removeItem(at: destURL)
                        }
                    } else {
                        try? FileManager.default.removeItem(at: destURL)
                    }
                    throw ExportError.writeFailed(destURL)
                }
                let destID = FileIdentity(dev: st.st_dev, ino: st.st_ino)
                if !keepTempOnCopyOrLink { try? FileManager.default.removeItem(at: tempURL) }
                return .committed(movedTemp: false, destIdentity: destID)
            }
        }
        throw ExportError.writeFailed(destURL)
    }

    /// Atomically publishes a single staged file with an exclusive auto-incrementing suffix if needed.
    @discardableResult
    private static func publishSingleExclusively(
        _ data: Data, baseName: String, suffix: String, in directory: URL, isCancelled: () -> Bool
    ) throws -> URL? {
        if isCancelled() { return nil }
        let tempURL = try writeStagedTempFile(data, in: directory)
        var cleanupTemp = true
        defer { if cleanupTemp { try? FileManager.default.removeItem(at: tempURL) } }
        if isCancelled() { return nil }

        for attempt in 1...10_000 {
            let fileName = attempt == 1 ? "\(baseName)\(suffix)" : "\(baseName)_\(attempt)\(suffix)"
            let destURL = directory.appendingPathComponent(fileName)
            switch try commitStagedFileExclusively(from: tempURL, to: destURL) {
            case .committed:
                cleanupTemp = false
                return destURL
            case .exists:
                continue
            }
        }
        throw ExportError.destinationCreationFailed(directory.appendingPathComponent("\(baseName)\(suffix)"))
    }

    private struct FileIdentity: Equatable {
        let dev: dev_t
        let ino: ino_t
    }

    private static func fileIdentity(of url: URL) -> FileIdentity? {
        url.withUnsafeFileSystemRepresentation { cPath in
            guard let cPath else { return nil }
            var st = stat()
            guard Darwin.lstat(cPath, &st) == 0 else { return nil }
            return FileIdentity(dev: st.st_dev, ino: st.st_ino)
        }
    }

    private static func existingDirectoryLowercasedNames(in directory: URL) -> Set<String> {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return [] }
        return Set(names.map { $0.lowercased() })
    }

    /// Atomically commits all staged outputs of one sample under a single collision-free base name so
    /// companion layers (e.g. luminescence + brightfield) and CSV metadata never diverge on concurrent races.
    /// Returns `nil` if cancelled before or during the group commit (rolling back any partial commit).
    private static func commitSampleGroupAtomically(
        staged: [(suffix: String, tempURL: URL)],
        guardSuffixes: [String],
        initialBase: String,
        in directory: URL,
        isCancelled: () -> Bool = { false }
    ) throws -> String? {
        guard !staged.isEmpty else { return initialBase }
        let fm = FileManager.default
        for attempt in 1...10_000 {
            if isCancelled() { return nil }
            let candidate = attempt == 1 ? initialBase : "\(initialBase)_\(attempt)"
            let existingLower = existingDirectoryLowercasedNames(in: directory)
            if guardSuffixes.contains(where: { existingLower.contains("\(candidate)\($0)".lowercased()) }) {
                continue
            }
            var committed: [(tempURL: URL, destURL: URL, movedTemp: Bool, identity: FileIdentity)] = []
            var collided = false
            var cancelledMidGroup = false

            func rollbackCommitted() -> [String] {
                var leftovers: [String] = []
                for pair in committed.reversed() {
                    // Fail closed if identity cannot be verified or no longer matches the committed file.
                    guard let currentID = fileIdentity(of: pair.destURL), currentID == pair.identity else {
                        leftovers.append(pair.destURL.lastPathComponent)
                        continue
                    }
                    do {
                        if pair.movedTemp {
                            try fm.moveItem(at: pair.destURL, to: pair.tempURL)
                        } else {
                            // Hard-link or O_EXCL copy kept `tempURL` intact for clean retry.
                            try fm.removeItem(at: pair.destURL)
                        }
                    } catch {
                        leftovers.append(pair.destURL.lastPathComponent)
                    }
                }
                return leftovers
            }

            do {
                for item in staged {
                    if isCancelled() {
                        cancelledMidGroup = true
                        break
                    }
                    let destURL = directory.appendingPathComponent("\(candidate)\(item.suffix)")
                    switch try commitStagedFileExclusively(from: item.tempURL, to: destURL, keepTempOnCopyOrLink: true) {
                    case .committed(let movedTemp, let destIdentity):
                        committed.append((item.tempURL, destURL, movedTemp, destIdentity))
                    case .exists:
                        collided = true
                    }
                    if collided { break }
                }
            } catch {
                let leftovers = rollbackCommitted()
                if !leftovers.isEmpty {
                    throw ExportError.imageRenderFailed(
                        L10n.fmt("导出回滚失败，目标目录可能残留部分文件：%@", leftovers.joined(separator: ", "))
                    )
                }
                throw error
            }
            if cancelledMidGroup {
                let leftovers = rollbackCommitted()
                if !leftovers.isEmpty {
                    throw ExportError.imageRenderFailed(
                        L10n.fmt("导出回滚失败，目标目录可能残留部分文件：%@", leftovers.joined(separator: ", "))
                    )
                }
                return nil
            }
            if !collided {
                var tempLeftovers: [String] = []
                for pair in committed where !pair.movedTemp {
                    do {
                        try fm.removeItem(at: pair.tempURL)
                    } catch {
                        if fm.fileExists(atPath: pair.tempURL.path) {
                            tempLeftovers.append(pair.tempURL.lastPathComponent)
                        }
                    }
                }
                if !tempLeftovers.isEmpty {
                    throw ExportError.imageRenderFailed(
                        L10n.fmt("临时文件清理失败，目标目录可能残留临时文件：%@", tempLeftovers.joined(separator: ", "))
                    )
                }
                return candidate
            }
            let leftovers = rollbackCommitted()
            if !leftovers.isEmpty {
                throw ExportError.imageRenderFailed(
                    L10n.fmt("导出回滚失败，目标目录可能残留部分文件：%@", leftovers.joined(separator: ", "))
                )
            }
        }
        throw ExportError.destinationCreationFailed(directory.appendingPathComponent("\(initialBase)\(staged[0].suffix)"))
    }

    static func writePNG(_ image: CGImage, to url: URL, dpi: Double = 300.0) throws {
        let data = try encodePNG(image, dpi: dpi)
        do {
            try data.write(to: url, options: .atomic)
        } catch {
            throw ExportError.writeFailed(url)
        }
    }

    /// Lossless 300 DPI sRGB/RGBA TIFF suitable for journal submission (preserves alpha for cutouts/transparent bars).
    static func writeTIFF(_ image: CGImage, to url: URL, dpi: Double = 300.0) throws {
        let data = try encodeTIFF(image, dpi: dpi)
        do {
            try data.write(to: url, options: .atomic)
        } catch {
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

    /// Returns true if `destination` resolves to any currently loaded raw sample or companion brightfield source file.
    static func wouldOverwriteLoadedSource(_ destination: URL, loadedSourceURLs: [URL]) -> Bool {
        let destStd = destination.standardizedFileURL.resolvingSymlinksInPath()
        let destID = try? destination.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier
        for src in loadedSourceURLs {
            let srcStd = src.standardizedFileURL.resolvingSymlinksInPath()
            if destStd.path == srcStd.path {
                return true
            }
            if let destID,
               let srcID = try? src.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier,
               destID.isEqual(srcID) {
                return true
            }
        }
        return false
    }

    /// Throws `ExportError.refusesOverwritingLoadedSource` if `destination` would overwrite an open source file.
    static func assertDestinationNotLoadedSource(_ destination: URL, loadedSourceURLs: [URL]) throws {
        if wouldOverwriteLoadedSource(destination, loadedSourceURLs: loadedSourceURLs) {
            throw ExportError.refusesOverwritingLoadedSource(destination)
        }
    }

    /// Returns true if saving a standalone luminescence TIFF to `url` would collide with an existing
    /// companion brightfield TIFF in the same folder under either OpenBLT2 (`*_luminescence_raw16`,
    /// including empty prefix) or instrument (`*-in vivo luminescence...-raw[...]`) pairing rules.
    static func hasConflictingBrightfieldSibling(forLuminescenceURL url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        guard ext == "tif" || ext == "tiff" else { return false }
        let stem = url.deletingPathExtension().lastPathComponent
        let lowerStem = stem.lowercased()
        let expectedLowerStem: String
        let expectedCaseStem: String
        if lowerStem.hasSuffix("_luminescence_raw16") {
            let keepLen = stem.count - "_luminescence_raw16".count
            expectedLowerStem = String(lowerStem.prefix(keepLen)) + "_brightfield_raw16"
            expectedCaseStem = String(stem.prefix(keepLen)) + "_brightfield_raw16"
        } else if let r = lowerStem.range(of: "-in vivo luminescence"),
           let end = lowerStem.range(of: "-raw[", options: .backwards),
           r.upperBound <= end.lowerBound
        {
            expectedLowerStem = String(lowerStem[..<r.lowerBound]) + "-in vivo brightfield" + String(lowerStem[r.upperBound..<end.lowerBound])
            let loOffset = lowerStem.distance(from: lowerStem.startIndex, to: r.lowerBound)
            let upOffset = lowerStem.distance(from: lowerStem.startIndex, to: r.upperBound)
            let endOffset = lowerStem.distance(from: lowerStem.startIndex, to: end.lowerBound)
            let sLo = stem.index(stem.startIndex, offsetBy: loOffset)
            let sUp = stem.index(stem.startIndex, offsetBy: upOffset)
            let sEnd = stem.index(stem.startIndex, offsetBy: endOffset)
            expectedCaseStem = String(stem[..<sLo]) + "-In vivo Brightfield" + String(stem[sUp..<sEnd])
        } else {
            return false
        }
        let targetsLower: Set<String> = ["\(expectedLowerStem).tif", "\(expectedLowerStem).tiff"]
        let dir = url.deletingLastPathComponent()
        let existingLower = existingDirectoryLowercasedNames(in: dir)
        if !targetsLower.isDisjoint(with: existingLower) { return true }
        let probeNames = Set(["\(expectedLowerStem).tif", "\(expectedLowerStem).tiff", "\(expectedCaseStem).tif", "\(expectedCaseStem).tiff"])
        return probeNames.contains { FileManager.default.fileExists(atPath: dir.appendingPathComponent($0).path) }
    }

    static func writeRaw16TIFF(pixels: [UInt16], width: Int, height: Int, to url: URL) throws {
        let data = try encodeRaw16TIFF(pixels: pixels, width: width, height: height)
        do {
            try data.write(to: url, options: .atomic)
        } catch {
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
        let existingLower = existingDirectoryLowercasedNames(in: directory)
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
                    let name = base + suf
                    if existingLower.contains(name.lowercased())
                        || fm.fileExists(atPath: directory.appendingPathComponent(name).path)
                    {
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
            suffixes.append("_luminescence_raw16.tiff")
            suffixes.append("_brightfield_raw16.tif")
            suffixes.append("_brightfield_raw16.tiff")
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

        func wrapPartial(_ error: Error) -> Error {
            if count > 0 {
                return ExportError.partialBatchFailure(
                    written: count,
                    directoryName: directory.lastPathComponent,
                    underlyingDescription: error.localizedDescription
                )
            }
            return error
        }

        do {
            for sample in samples {
                if isCancelled() { return BatchExportResult(written: count, cancelled: true) }
                let initialBase = nameMap[sample.id] ?? sanitizeFilenameComponent(sample.displayName)
                var staged: [(suffix: String, tempURL: URL)] = []
                func cleanupStaged() {
                    for item in staged { try? FileManager.default.removeItem(at: item.tempURL) }
                    staged.removeAll()
                }
                do {
                    if options.exportOverlay {
                        if isCancelled() { cleanupStaged(); return BatchExportResult(written: count, cancelled: true) }
                        guard let img = ImageRenderer.renderSample(sample, settings: overlaySettings) else {
                            throw ExportError.imageRenderFailed(L10n.fmt("%@ 叠图渲染失败", sample.displayName))
                        }
                        if isCancelled() { cleanupStaged(); return BatchExportResult(written: count, cancelled: true) }
                        let encoded = try encodeImage(img, format: options.imageFormat)
                        if isCancelled() { cleanupStaged(); return BatchExportResult(written: count, cancelled: true) }
                        let tmp = try writeStagedTempFile(encoded, in: directory)
                        staged.append(("_overlay.\(ext)", tmp))
                    }

                    if options.exportOverlayWithScale {
                        if isCancelled() { cleanupStaged(); return BatchExportResult(written: count, cancelled: true) }
                        let compositeSettings = sample.brightfield != nil ? overlaySettings : lumSettings
                        guard let img = ImageRenderer.renderSampleWithColorbar(sample, settings: compositeSettings) else {
                            throw ExportError.imageRenderFailed(L10n.fmt("%@ 带标尺组合图渲染失败", sample.displayName))
                        }
                        if isCancelled() { cleanupStaged(); return BatchExportResult(written: count, cancelled: true) }
                        let encoded = try encodeImage(img, format: options.imageFormat)
                        if isCancelled() { cleanupStaged(); return BatchExportResult(written: count, cancelled: true) }
                        let tmp = try writeStagedTempFile(encoded, in: directory)
                        staged.append(("_with_scale.\(ext)", tmp))
                    }

                    if options.exportLuminescence {
                        if isCancelled() { cleanupStaged(); return BatchExportResult(written: count, cancelled: true) }
                        guard let img = ImageRenderer.renderSample(sample, settings: lumSettings) else {
                            throw ExportError.imageRenderFailed(L10n.fmt("%@ 发光图渲染失败", sample.displayName))
                        }
                        if isCancelled() { cleanupStaged(); return BatchExportResult(written: count, cancelled: true) }
                        let encoded = try encodeImage(img, format: options.imageFormat)
                        if isCancelled() { cleanupStaged(); return BatchExportResult(written: count, cancelled: true) }
                        let tmp = try writeStagedTempFile(encoded, in: directory)
                        staged.append(("_luminescence.\(ext)", tmp))
                    }

                    if options.exportCutout {
                        if isCancelled() { cleanupStaged(); return BatchExportResult(written: count, cancelled: true) }
                        guard let img = ImageRenderer.renderSample(sample, settings: cutoutSettings) else {
                            throw ExportError.imageRenderFailed(L10n.fmt("%@ 透明层渲染失败", sample.displayName))
                        }
                        if isCancelled() { cleanupStaged(); return BatchExportResult(written: count, cancelled: true) }
                        let encoded = try encodeImage(img, format: options.imageFormat)
                        if isCancelled() { cleanupStaged(); return BatchExportResult(written: count, cancelled: true) }
                        let tmp = try writeStagedTempFile(encoded, in: directory)
                        staged.append(("_cutout.\(ext)", tmp))
                    }

                    if options.exportBrightfield {
                        if isCancelled() { cleanupStaged(); return BatchExportResult(written: count, cancelled: true) }
                        guard let img = ImageRenderer.renderSample(sample, settings: bfSettings) else {
                            throw ExportError.imageRenderFailed(L10n.fmt("%@ 明场图渲染失败", sample.displayName))
                        }
                        if isCancelled() { cleanupStaged(); return BatchExportResult(written: count, cancelled: true) }
                        let encoded = try encodeImage(img, format: options.imageFormat)
                        if isCancelled() { cleanupStaged(); return BatchExportResult(written: count, cancelled: true) }
                        let tmp = try writeStagedTempFile(encoded, in: directory)
                        staged.append(("_brightfield.\(ext)", tmp))
                    }

                    if options.exportRaw16TIFF {
                        if isCancelled() { cleanupStaged(); return BatchExportResult(written: count, cancelled: true) }
                        let lumEncoded = try encodeRaw16TIFF(
                            pixels: sample.luminescence, width: sample.width, height: sample.height)
                        if isCancelled() { cleanupStaged(); return BatchExportResult(written: count, cancelled: true) }
                        let lumTmp = try writeStagedTempFile(lumEncoded, in: directory)
                        staged.append(("_luminescence_raw16.tif", lumTmp))
                        if sample.sourceFormat == "BLT2", let bf = sample.brightfield {
                            if isCancelled() { cleanupStaged(); return BatchExportResult(written: count, cancelled: true) }
                            let bfEncoded = try encodeRaw16TIFF(pixels: bf, width: sample.width, height: sample.height)
                            if isCancelled() { cleanupStaged(); return BatchExportResult(written: count, cancelled: true) }
                            let bfTmp = try writeStagedTempFile(bfEncoded, in: directory)
                            staged.append(("_brightfield_raw16.tif", bfTmp))
                        }
                    }

                    if isCancelled() { cleanupStaged(); return BatchExportResult(written: count, cancelled: true) }
                    guard let exportBase = try commitSampleGroupAtomically(
                        staged: staged,
                        guardSuffixes: suffixes,
                        initialBase: initialBase,
                        in: directory,
                        isCancelled: isCancelled
                    ) else {
                        cleanupStaged()
                        return BatchExportResult(written: count, cancelled: true)
                    }
                    count += staged.count
                    staged.removeAll()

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
                            escapeCSV(snapshot.colormap.csvIdentifier),
                            "\(sample.lumActualMin)",
                            "\(sample.lumActualMax)",
                            roiCols,
                        ].joined(separator: ","))
                } catch {
                    cleanupStaged()
                    throw error
                }
                completedSteps += 1
                onProgress?(completedSteps, max(totalSteps, 1))
            }

            if options.exportGrid {
                if isCancelled() { return BatchExportResult(written: count, cancelled: true) }
                var gridSettings = snapshot
                gridSettings.displayMode = options.gridDisplayMode
                if gridSettings.displayMode == .cutout { gridSettings.transparentBelowMin = true }
                guard let gridImg = ImageRenderer.renderFigureGrid(samples: samples, settings: gridSettings) else {
                    throw ExportError.imageRenderFailed(L10n.tr("多样本拼图渲染失败"))
                }
                if isCancelled() { return BatchExportResult(written: count, cancelled: true) }
                let encoded = try encodeImage(gridImg, format: options.imageFormat)
                guard try publishSingleExclusively(
                    encoded, baseName: "00_Figure_Grid", suffix: ".\(ext)", in: directory, isCancelled: isCancelled
                ) != nil else {
                    return BatchExportResult(written: count, cancelled: true)
                }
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
                    throw ExportError.imageRenderFailed(L10n.tr("独立标尺渲染失败"))
                }
                if isCancelled() { return BatchExportResult(written: count, cancelled: true) }
                let encoded = try encodeImage(barImg, format: options.imageFormat)
                guard try publishSingleExclusively(
                    encoded, baseName: "00_Colorbar", suffix: ".\(ext)", in: directory, isCancelled: isCancelled
                ) != nil else {
                    return BatchExportResult(written: count, cancelled: true)
                }
                count += 1
                completedSteps += 1
                onProgress?(completedSteps, max(totalSteps, 1))
            }

            if options.exportMetadataCSV {
                if isCancelled() { return BatchExportResult(written: count, cancelled: true) }
                // Prefix UTF-8 BOM so Microsoft Excel displays CJK sample names cleanly without mojibake.
                let csv = "\u{FEFF}" + csvRows.joined(separator: "\n") + "\n"
                guard try publishSingleExclusively(
                    Data(csv.utf8), baseName: "00_Scale_Metadata", suffix: ".csv", in: directory, isCancelled: isCancelled
                ) != nil else {
                    return BatchExportResult(written: count, cancelled: true)
                }
                count += 1
                completedSteps += 1
                onProgress?(completedSteps, max(totalSteps, 1))
            }
        } catch {
            throw wrapPartial(error)
        }

        return BatchExportResult(written: count, cancelled: false)
    }
}
