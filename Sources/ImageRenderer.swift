import AppKit
import CoreGraphics
import Foundation

enum DisplayMode: String, CaseIterable, Identifiable, Sendable {
    case overlay
    case luminescence
    case cutout
    case brightfield

    var id: String { rawValue }
    var requiresBrightfield: Bool { self == .overlay || self == .brightfield }

    var localizedTitle: String {
        switch self {
        case .overlay: return L10n.tr("叠图")
        case .luminescence: return L10n.tr("发光")
        case .cutout: return L10n.tr("透明层")
        case .brightfield: return L10n.tr("明场")
        }
    }

    /// Concise segment label for compact macOS segmented pickers.
    var segmentTitle: String {
        switch self {
        case .overlay: return L10n.tr("叠图")
        case .luminescence: return L10n.tr("发光段标签", defaultValue: "发光")
        case .cutout: return L10n.tr("透明层")
        case .brightfield: return L10n.tr("明场")
        }
    }
}

enum ColorbarTheme: String, CaseIterable, Identifiable, Sendable {
    case white
    case black
    case transparent

    var id: String { rawValue }

    var localizedTitle: String {
        switch self {
        case .white: return L10n.tr("白底黑字")
        case .black: return L10n.tr("黑底白字")
        case .transparent: return L10n.tr("透明底")
        }
    }
}

enum ROIShape: String, CaseIterable, Identifiable, Sendable {
    case none
    case ellipse
    case rectangle

    var id: String { rawValue }
}

struct ROIRegion: Equatable, Sendable {
    var shape: ROIShape
    /// Original full-image pixel coordinate rectangle in [0, width] x [0, height], independent of crop/zoom
    var pixelRect: CGRect
}

struct ROIStats: Sendable {
    let pixelCount: Int
    let totalCounts: Double
    let netTotalAboveMin: Double
    let mean: Double
    let maxVal: UInt16
    let minVal: UInt16
    let stdDev: Double
}

/// Shared across samples at their own resolution. Pixel coordinates start at the top left.
struct ImageCrop: Equatable, Sendable {
    var left = 0.0
    var right = 0.0
    var top = 0.0
    var bottom = 0.0

    static let full = ImageCrop()
    static let centered = ImageCrop(left: 0.14, right: 0.14, top: 0.06, bottom: 0.06)
    static let minimumPixels = 16

    func pixelRect(width: Int, height: Int) -> (x0: Int, y0: Int, w: Int, h: Int) {
        func axis(_ length: Int, _ start: Double, _ end: Double) -> (Int, Int) {
            let available = max(0, length - Self.minimumPixels)
            func pixels(_ value: Double) -> Int {
                guard value.isFinite else { return 0 }
                return Int((Double(length) * min(max(value, 0), 1)).rounded())
            }
            let offset = min(pixels(start), available)
            let trailing = min(pixels(end), available - offset)
            return (offset, length - offset - trailing)
        }
        let (x, w) = axis(width, left, right)
        let (y, h) = axis(height, top, bottom)
        return (x, y, w, h)
    }
}

struct RenderSettings: Equatable, Sendable {
    var useUnifiedScale: Bool = true
    var scaleMin: Double = 700
    var scaleMax: Double = 15000
    var useLogScale: Bool = false
    var colormap: FluorescenceColormap = .bltRainbow
    var displayMode: DisplayMode = .overlay
    var transparentBelowMin: Bool = true
    var softEdgeFeather: Double = 0.0
    var lumOpacity: Double = 1.0
    var bfBrightness: Double = 0.0
    var bfContrast: Double = 1.0
    var bfAutoLevel: Bool = true
    var crop = ImageCrop.full
    var colorbarTheme: ColorbarTheme = .white
    var colorbarUnit: String = "Counts"
    var scientificNotation: Bool = false
    var showColorbarInPreview: Bool = true
    var showSampleTitleInGrid: Bool = true
    var gridColumns: Int = 5

    /// Key used to detect when pixel rendering actually needs updating (excludes UI-only fields like colorbarUnit/gridColumns)
    struct PixelKey: Equatable {
        let useUnifiedScale: Bool
        let scaleMin: Double
        let scaleMax: Double
        let useLogScale: Bool
        let colormap: FluorescenceColormap
        let displayMode: DisplayMode
        let transparentBelowMin: Bool
        let softEdgeFeather: Double
        let lumOpacity: Double
        let bfBrightness: Double
        let bfContrast: Double
        let bfAutoLevel: Bool
        let crop: ImageCrop
    }

    struct ColorbarKey: Equatable {
        let useUnifiedScale: Bool
        let scaleMin: Double
        let scaleMax: Double
        let useLogScale: Bool
        let colormap: FluorescenceColormap
        let colorbarTheme: ColorbarTheme
        let colorbarUnit: String
        let scientificNotation: Bool
    }

    var pixelKey: PixelKey {
        PixelKey(
            useUnifiedScale: useUnifiedScale,
            scaleMin: scaleMin,
            scaleMax: scaleMax,
            useLogScale: useLogScale,
            colormap: colormap,
            displayMode: displayMode,
            transparentBelowMin: transparentBelowMin,
            softEdgeFeather: softEdgeFeather,
            lumOpacity: lumOpacity,
            bfBrightness: bfBrightness,
            bfContrast: bfContrast,
            bfAutoLevel: bfAutoLevel,
            crop: crop
        )
    }

    var colorbarKey: ColorbarKey {
        ColorbarKey(
            useUnifiedScale: useUnifiedScale,
            scaleMin: scaleMin,
            scaleMax: scaleMax,
            useLogScale: useLogScale,
            colormap: colormap,
            colorbarTheme: colorbarTheme,
            colorbarUnit: colorbarUnit,
            scientificNotation: scientificNotation
        )
    }

    mutating func sanitize() {
        if !scaleMin.isFinite { scaleMin = 700 }
        if !scaleMax.isFinite { scaleMax = 15000 }
        scaleMin = min(max(scaleMin, useLogScale ? 1 : 0), 65534)
        scaleMax = min(max(scaleMax, scaleMin + 1), 65535)
        lumOpacity = min(max(lumOpacity.isFinite ? lumOpacity : 0.95, 0.05), 1.0)
        softEdgeFeather = min(max(softEdgeFeather.isFinite ? softEdgeFeather : 0.0, 0.0), 0.25)
        bfBrightness = min(max(bfBrightness.isFinite ? bfBrightness : 0.0, -0.4), 0.4)
        bfContrast = min(max(bfContrast.isFinite ? bfContrast : 1.0, 0.5), 2.5)
        gridColumns = min(max(gridColumns, 1), 10)
    }

    func effectiveRange(for sample: BLT2Sample) -> (Double, Double) {
        if useUnifiedScale {
            let sMin = scaleMin.isFinite ? scaleMin : 700
            let sMax = scaleMax.isFinite ? scaleMax : 15000
            let lo = max(useLogScale ? 1 : 0, min(sMin, 65534))
            let hi = max(lo + 1, min(sMax, 65535))
            return (lo, hi)
        } else {
            let lo = max(useLogScale ? 1 : 0, Double(min(sample.lumNativeMin, 65534)))
            let hi = max(lo + 1, Double(sample.lumNativeMax))
            return (lo, hi)
        }
    }

    func cropPixelRect(width: Int, height: Int) -> (x0: Int, y0: Int, w: Int, h: Int) {
        crop.pixelRect(width: width, height: height)
    }
}

enum ImageRenderer {
    static let sRGBColorSpace: CGColorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

    /// Render sample image in explicit sRGB space; optional `maxDimension` downsamples cleanly for fast Grid previews
    static func renderSample(_ sample: BLT2Sample, settings: RenderSettings, maxDimension: Int? = nil) -> CGImage? {
        let expected = sample.width * sample.height
        guard sample.width > 0, sample.height > 0, sample.luminescence.count == expected else {
            return nil
        }
        let validBF: [UInt16]?
        if let bf = sample.brightfield, bf.count == expected {
            validBF = bf
        } else {
            validBF = nil
        }
        guard !settings.displayMode.requiresBrightfield || validBF != nil else { return nil }

        let crop = settings.cropPixelRect(width: sample.width, height: sample.height)
        guard crop.w > 0, crop.h > 0 else { return nil }

        let stride: Int
        if let maxDim = maxDimension, max(crop.w, crop.h) > maxDim {
            stride = max(1, Int(ceil(Double(max(crop.w, crop.h)) / Double(maxDim))))
        } else {
            stride = 1
        }
        let outW = max(1, (crop.w + stride - 1) / stride)
        let outH = max(1, (crop.h + stride - 1) / stride)

        let (lo, hi) = settings.effectiveRange(for: sample)
        let lut = settings.colormap.lut256
        let useLog = settings.useLogScale
        let loLogSafe = max(lo, 1.0)
        let hiLogSafe = max(hi, loLogSafe + 1.0)
        let logLo = log10(loLogSafe)
        let logSpan = max(log10(hiLogSafe) - logLo, 1e-6)
        let linSpan = max(hi - lo, 1e-6)

        let bfLo: Double
        let bfHi: Double
        if settings.bfAutoLevel && sample.bfNativeMax > sample.bfNativeMin {
            bfLo = Double(sample.bfNativeMin)
            bfHi = Double(sample.bfNativeMax)
        } else {
            bfLo = 0.0
            bfHi = 65535.0
        }
        let bfSpan = max(bfHi - bfLo, 1.0)
        let bfBright = settings.bfBrightness
        let bfCont = settings.bfContrast
        let mode = settings.displayMode
        let transparentBelow = mode == .cutout || settings.transparentBelowMin
        let feather = settings.softEdgeFeather
        let opacity = min(max(settings.lumOpacity, 0.0), 1.0)

        var rgba = [UInt8](repeating: 0, count: outW * outH * 4)
        let fullW = sample.width

        rgba.withUnsafeMutableBufferPointer { dstBuf in
            guard let dst = dstBuf.baseAddress else { return }
            sample.luminescence.withUnsafeBufferPointer { lumBuf in
                guard let lumPtr = lumBuf.baseAddress else { return }

                let renderLoop: (UnsafePointer<UInt16>?) -> Void = { bfPtr in
                    for oy in 0..<outH {
                        let sy = min(sample.height - 1, crop.y0 + oy * stride)
                        let srcRowOff = sy * fullW
                        let dstRowOff = oy * outW * 4

                        for ox in 0..<outW {
                            let sx = min(sample.width - 1, crop.x0 + ox * stride)
                            let idx = srcRowOff + sx
                            let outIdx = dstRowOff + ox * 4

                            var bgVal: Double = 0.0
                            if mode == .overlay || mode == .brightfield, let bf = bfPtr {
                                let rawBF = Double(bf[idx])
                                var g = (rawBF - bfLo) / bfSpan
                                g = (g - 0.5) * bfCont + 0.5 + bfBright
                                bgVal = min(max(g, 0.0), 1.0) * 255.0
                            }

                            if mode == .brightfield {
                                let gByte = UInt8(bgVal.rounded())
                                dst[outIdx] = gByte
                                dst[outIdx + 1] = gByte
                                dst[outIdx + 2] = gByte
                                dst[outIdx + 3] = 255
                                continue
                            }

                            var rawLum = Double(lumPtr[idx])
                            // In reduced previews retain the brightest signal in each source block.
                            if stride > 1 {
                                for y in sy..<min(sy + stride, crop.y0 + crop.h) {
                                    for x in sx..<min(sx + stride, crop.x0 + crop.w) {
                                        rawLum = max(rawLum, Double(lumPtr[y * fullW + x]))
                                    }
                                }
                            }
                            if rawLum <= lo && transparentBelow {
                                if mode == .cutout {
                                    dst[outIdx] = 0
                                    dst[outIdx + 1] = 0
                                    dst[outIdx + 2] = 0
                                    dst[outIdx + 3] = 0
                                } else if mode == .overlay {
                                    let gByte = UInt8(bgVal.rounded())
                                    dst[outIdx] = gByte
                                    dst[outIdx + 1] = gByte
                                    dst[outIdx + 2] = gByte
                                    dst[outIdx + 3] = 255
                                } else {
                                    dst[outIdx] = 0
                                    dst[outIdx + 1] = 0
                                    dst[outIdx + 2] = 0
                                    dst[outIdx + 3] = 255
                                }
                                continue
                            }

                            let t: Double
                            if useLog {
                                let clamped = max(rawLum, loLogSafe)
                                t = min(max((log10(clamped) - logLo) / logSpan, 0.0), 1.0)
                            } else {
                                t = min(max((rawLum - lo) / linSpan, 0.0), 1.0)
                            }

                            let lutIdx = Int((t * 255.0).rounded()) * 3
                            let r = Double(lut[lutIdx])
                            let g = Double(lut[lutIdx + 1])
                            let b = Double(lut[lutIdx + 2])

                            var a = opacity
                            if transparentBelow && feather > 0.001 && t < feather {
                                a *= (t / feather)
                            }

                            switch mode {
                            case .overlay:
                                let invA = 1.0 - a
                                dst[outIdx] = UInt8(min(max((r * a + bgVal * invA).rounded(), 0), 255))
                                dst[outIdx + 1] = UInt8(min(max((g * a + bgVal * invA).rounded(), 0), 255))
                                dst[outIdx + 2] = UInt8(min(max((b * a + bgVal * invA).rounded(), 0), 255))
                                dst[outIdx + 3] = 255
                            case .luminescence:
                                // Standalone luminescence must preserve exact LUT intensities matching the colorbar.
                                dst[outIdx] = lut[lutIdx]
                                dst[outIdx + 1] = lut[lutIdx + 1]
                                dst[outIdx + 2] = lut[lutIdx + 2]
                                dst[outIdx + 3] = 255
                            case .cutout:
                                dst[outIdx] = UInt8(min(max((r * a).rounded(), 0), 255))
                                dst[outIdx + 1] = UInt8(min(max((g * a).rounded(), 0), 255))
                                dst[outIdx + 2] = UInt8(min(max((b * a).rounded(), 0), 255))
                                dst[outIdx + 3] = UInt8(min(max((a * 255.0).rounded(), 0), 255))
                            case .brightfield:
                                break
                            }
                        }
                    }
                }

                if let bf = validBF {
                    bf.withUnsafeBufferPointer { bfBuf in
                        renderLoop(bfBuf.baseAddress)
                    }
                } else {
                    renderLoop(nil)
                }
            }
        }

        let data = Data(rgba)
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
        return CGImage(
            width: outW,
            height: outH,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: outW * 4,
            space: sRGBColorSpace,
            bitmapInfo: bitmapInfo,
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
    }

    private static func toSuperscript(_ exp: Int) -> String {
        let map: [Character: Character] = [
            "-": "⁻", "0": "⁰", "1": "¹", "2": "²", "3": "³", "4": "⁴",
            "5": "⁵", "6": "⁶", "7": "⁷", "8": "⁸", "9": "⁹",
        ]
        return String(String(exp).map { map[$0] ?? $0 })
    }

    private static func scientificRoundedValue(_ value: Double, fractionDigits: Int) -> Double {
        if abs(value) < 1e-12 { return 0.0 }
        let sign = value < 0 ? -1.0 : 1.0
        let mag = abs(value)
        let digits = max(0, min(fractionDigits, 6))
        var exp = Int(floor(log10(mag)))
        let p10 = pow(10.0, Double(digits))
        var mantissa = (mag / pow(10.0, Double(exp)) * p10).rounded() / p10
        if mantissa >= 10.0 {
            exp += 1
            mantissa = 1.0
        }
        return sign * mantissa * pow(10.0, Double(exp))
    }

    private final class FormatterCache: @unchecked Sendable {
        let lock = NSLock()
        var decimalFormatters: [String: NumberFormatter] = [:]

        func formatDecimal(_ value: Int, locale: Locale) -> String {
            let localeID = locale.identifier
            lock.lock()
            defer { lock.unlock() }
            let formatter: NumberFormatter
            if let cached = decimalFormatters[localeID] {
                formatter = cached
            } else {
                let created = NumberFormatter()
                created.locale = locale
                created.numberStyle = .decimal
                decimalFormatters[localeID] = created
                formatter = created
            }
            return formatter.string(from: NSNumber(value: value)) ?? "\(value)"
        }
    }

    private static let formatterCache = FormatterCache()

    static func formatTickValue(_ value: Double, scientific: Bool, fractionDigits: Int = 1) -> String {
        let locale = L10n.effectiveLocale()
        if scientific {
            if abs(value) < 1e-12 { return "0" }
            let sign = value < 0 ? "-" : ""
            let mag = abs(value)
            let digits = max(0, min(fractionDigits, 6))
            var exp = Int(floor(log10(mag)))
            var mantissa = mag / pow(10.0, Double(exp))
            let roundThreshold = 10.0 - 0.5 * pow(10.0, Double(-digits))
            if mantissa >= roundThreshold {
                exp += 1
                mantissa = 1.0
            }
            return String(format: "%@%.\(digits)f×10%@", locale: locale, sign, mantissa, toSuperscript(exp))
        }
        let rounded = Int(value.rounded())
        return formatterCache.formatDecimal(rounded, locale: locale)
    }

    static func tickPositionsAndLabels(
        lo: Double, hi: Double, useLogScale: Bool, scientific: Bool, requestedTicks: Int
    ) -> [(frac: Double, label: String)] {
        let loLogSafe = max(lo, 1.0)
        let hiLogSafe = max(hi, loLogSafe + 1.0)
        let logLo = log10(loLogSafe)
        let logHi = log10(hiLogSafe)

        func valueAt(_ frac: Double) -> Double {
            if useLogScale {
                return pow(10.0, logLo + frac * (logHi - logLo))
            }
            return lo + frac * (hi - lo)
        }

        let maxTicks = max(requestedTicks, 2)
        let effectiveMaxTicks: Int
        if !useLogScale && !scientific {
            let intSpan = max(1, Int((hi - lo).rounded()))
            effectiveMaxTicks = max(2, min(maxTicks, intSpan + 1))
        } else {
            effectiveMaxTicks = maxTicks
        }

        let fracs = (0..<effectiveMaxTicks).map { Double($0) / Double(effectiveMaxTicks - 1) }
        let values = fracs.map(valueAt)

        if scientific {
            func isScientificallyAccurate(_ vals: [Double], digits: Int) -> Bool {
                guard vals.count >= 2 else { return true }
                var minGap = Double.greatestFiniteMagnitude
                for i in 1..<vals.count {
                    minGap = min(minGap, abs(vals[i] - vals[i - 1]))
                }
                let maxAllowedError = max(1e-9, minGap * 0.15)
                for v in vals {
                    let approx = scientificRoundedValue(v, fractionDigits: digits)
                    if abs(approx - v) > maxAllowedError {
                        return false
                    }
                }
                return true
            }

            for digits in 1...4 {
                let labels = values.map { formatTickValue($0, scientific: true, fractionDigits: digits) }
                if Set(labels).count == labels.count && isScientificallyAccurate(values, digits: digits) {
                    return Array(zip(fracs, labels))
                }
            }
            // Narrow range: show accurate endpoints whose scientific rounding faithfully reflects the real span.
            let endpointValues = [valueAt(0.0), valueAt(1.0)]
            for digits in 1...5 {
                let labels = endpointValues.map { formatTickValue($0, scientific: true, fractionDigits: digits) }
                if labels[0] != labels[1] && isScientificallyAccurate(endpointValues, digits: digits) {
                    return [(0.0, labels[0]), (1.0, labels[1])]
                }
            }
            let fallback = endpointValues.map { formatTickValue($0, scientific: false) }
            return [(0.0, fallback[0]), (1.0, fallback[1])]
        }

        let labels = values.map { formatTickValue($0, scientific: false) }
        if Set(labels).count == labels.count {
            return Array(zip(fracs, labels))
        }
        return [
            (0.0, formatTickValue(valueAt(0.0), scientific: false)),
            (1.0, formatTickValue(valueAt(1.0), scientific: false)),
        ]
    }

    /// Build an exact pixel-buffer sRGB gradient CGImage from `lut256`
    private static func makeGradientBarImage(lut: [UInt8], width: Int, height: Int) -> CGImage? {
        guard width > 0, height > 0 else { return nil }
        var rgba = [UInt8](repeating: 255, count: width * height * 4)
        for row in 0..<height {
            // Top row (row == 0) = hi (t = 1.0); bottom row (row == height - 1) = lo (t = 0.0)
            let t = height > 1 ? 1.0 - (Double(row) / Double(height - 1)) : 1.0
            let lutIdx = Int((t * 255.0).rounded()) * 3
            let r = lut[lutIdx]
            let g = lut[lutIdx + 1]
            let b = lut[lutIdx + 2]
            let rowBase = row * width * 4
            for col in 0..<width {
                let o = rowBase + col * 4
                rgba[o] = r
                rgba[o + 1] = g
                rgba[o + 2] = b
                rgba[o + 3] = 255
            }
        }
        let data = Data(rgba)
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: sRGBColorSpace,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        )
    }

    /// Render publication-grade vertical Colorbar in explicit sRGB with exact LUT buffer
    static func renderColorbar(
        lo: Double,
        hi: Double,
        settings: RenderSettings,
        width: Int = 260,
        height: Int = 900,
        tickCount: Int = 5
    ) -> CGImage? {
        guard
            let ctx = CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: sRGBColorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        else { return nil }

        let w = CGFloat(width)
        let h = CGFloat(height)

        switch settings.colorbarTheme {
        case .white:
            ctx.setFillColor(CGColor(colorSpace: sRGBColorSpace, components: [1, 1, 1, 1])!)
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        case .black:
            ctx.setFillColor(CGColor(colorSpace: sRGBColorSpace, components: [0.05, 0.05, 0.06, 1])!)
            ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        case .transparent:
            ctx.clear(CGRect(x: 0, y: 0, width: w, height: h))
        }

        let textColor: NSColor = (settings.colorbarTheme == .black) ? .white : .black
        let strokeColor: CGColor =
            (settings.colorbarTheme == .black)
            ? CGColor(colorSpace: sRGBColorSpace, components: [0.85, 0.85, 0.85, 1])!
            : CGColor(colorSpace: sRGBColorSpace, components: [0.15, 0.15, 0.15, 1])!

        let padTopPx = Int((h * 0.10).rounded())
        let padBottomPx = Int((h * 0.06).rounded())
        let barLeftPx = Int((w * 0.14).rounded())
        let barWidthPx = max(12, Int((w * 0.24).rounded()))
        let barHeightPx = max(32, height - padTopPx - padBottomPx)

        // Draw bit-exact LUT bar image with nearest interpolation (zero color drift!)
        if let gradImg = makeGradientBarImage(lut: settings.colormap.lut256, width: barWidthPx, height: barHeightPx) {
            ctx.interpolationQuality = .none
            ctx.draw(gradImg, in: CGRect(x: barLeftPx, y: padBottomPx, width: barWidthPx, height: barHeightPx))
        }

        let barLeft = CGFloat(barLeftPx)
        let barWidth = CGFloat(barWidthPx)
        let padBottom = CGFloat(padBottomPx)
        let barHeight = CGFloat(barHeightPx)

        ctx.setStrokeColor(strokeColor)
        ctx.setLineWidth(max(1.5, w * 0.008))
        ctx.stroke(CGRect(x: barLeft, y: padBottom, width: barWidth, height: barHeight))

        let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = nsCtx

        let titleFontSize = max(16.0, min(w * 0.11, h * 0.036))
        let tickFontSize = max(14.0, min(w * 0.095, h * 0.031))

        let unitText = settings.useLogScale ? "\(settings.colorbarUnit) (Log)" : settings.colorbarUnit
        let titleStyle = NSMutableParagraphStyle()
        titleStyle.alignment = .center
        titleStyle.lineBreakMode = .byTruncatingTail
        let titleAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: titleFontSize, weight: .semibold),
            .foregroundColor: textColor,
            .paragraphStyle: titleStyle,
        ]
        let titleNS = NSAttributedString(string: unitText, attributes: titleAttrs)
        let titleSize = titleNS.size()
        let titleRect = CGRect(
            x: 6,
            y: h - CGFloat(padTopPx) + (CGFloat(padTopPx) - titleSize.height) * 0.40,
            width: w - 12,
            height: titleSize.height + 4
        )
        titleNS.draw(in: titleRect)

        let tickAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: tickFontSize, weight: .medium),
            .foregroundColor: textColor,
        ]
        let tickLen: CGFloat = w * 0.05
        let ticks = tickPositionsAndLabels(
            lo: lo,
            hi: hi,
            useLogScale: settings.useLogScale,
            scientific: settings.scientificNotation,
            requestedTicks: tickCount
        )
        let labelX = barLeft + barWidth + tickLen + w * 0.04
        let maxLabelW = max(24, w - labelX - 4)
        for tick in ticks {
            let y = padBottom + CGFloat(tick.frac) * barHeight

            ctx.setStrokeColor(strokeColor)
            ctx.setLineWidth(max(1.5, w * 0.007))
            ctx.move(to: CGPoint(x: barLeft + barWidth, y: y))
            ctx.addLine(to: CGPoint(x: barLeft + barWidth + tickLen, y: y))
            ctx.strokePath()

            var chosenFontSize = tickFontSize
            var attrStr = NSAttributedString(string: tick.label, attributes: tickAttrs)
            var sz = attrStr.size()
            if sz.width > maxLabelW, sz.width > 0 {
                chosenFontSize = max(10.0, floor(tickFontSize * (maxLabelW / sz.width)))
                let fittedAttrs: [NSAttributedString.Key: Any] = [
                    .font: NSFont.monospacedDigitSystemFont(ofSize: chosenFontSize, weight: .medium),
                    .foregroundColor: textColor,
                ]
                attrStr = NSAttributedString(string: tick.label, attributes: fittedAttrs)
                sz = attrStr.size()
            }
            let labelY = y - sz.height * 0.5
            attrStr.draw(at: NSPoint(x: labelX, y: labelY))
        }

        NSGraphicsContext.restoreGraphicsState()
        return ctx.makeImage()
    }

    static func renderSampleWithColorbar(_ sample: BLT2Sample, settings: RenderSettings) -> CGImage? {
        if settings.displayMode == .brightfield { return renderSample(sample, settings: settings) }
        guard let mainImg = renderSample(sample, settings: settings) else { return nil }
        let (lo, hi) = settings.effectiveRange(for: sample)
        // Ensure small cropped heights still produce a legible colorbar while keeping the sample at exact 1:1 pixels.
        let totalH = max(mainImg.height, 260)
        let rawBarW = max(220, Int(Double(mainImg.width) * 0.22))
        let barW = min(rawBarW, max(260, Int(Double(totalH) * 0.45)))
        guard let barImg = renderColorbar(lo: lo, hi: hi, settings: settings, width: barW, height: totalH)
        else {
            return nil
        }

        let totalW = mainImg.width + barW
        guard
            let ctx = CGContext(
                data: nil,
                width: totalW,
                height: totalH,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: sRGBColorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        else { return nil }

        switch settings.colorbarTheme {
        case .white:
            ctx.setFillColor(CGColor(colorSpace: sRGBColorSpace, components: [1, 1, 1, 1])!)
            ctx.fill(CGRect(x: 0, y: 0, width: totalW, height: totalH))
        case .black:
            ctx.setFillColor(CGColor(colorSpace: sRGBColorSpace, components: [0.05, 0.05, 0.06, 1])!)
            ctx.fill(CGRect(x: 0, y: 0, width: totalW, height: totalH))
        case .transparent:
            ctx.clear(CGRect(x: 0, y: 0, width: totalW, height: totalH))
        }

        let mainY = (totalH - mainImg.height) / 2
        if settings.displayMode == .cutout { ctx.clear(CGRect(x: 0, y: 0, width: mainImg.width, height: totalH)) }
        ctx.interpolationQuality = .none
        ctx.draw(mainImg, in: CGRect(x: 0, y: mainY, width: mainImg.width, height: mainImg.height))
        ctx.draw(barImg, in: CGRect(x: mainImg.width, y: 0, width: barW, height: totalH))
        return ctx.makeImage()
    }

    /// Render multi-mouse Figure Grid with aspect-preserving tiles, clipped titles, and a unified Colorbar
    static func renderFigureGrid(samples: [BLT2Sample], settings: RenderSettings) -> CGImage? {
        guard !samples.isEmpty else { return nil }
        var effectiveSettings = settings
        effectiveSettings.useUnifiedScale = true

        let cols = max(1, min(settings.gridColumns, samples.count))
        let rows = (samples.count + cols - 1) / cols
        let maxTileW = samples.count <= 4 ? 900 : (samples.count <= 12 ? 640 : 480)
        let sizes = samples.map { settings.cropPixelRect(width: $0.width, height: $0.height) }
        let cellW = min(max(80, sizes.map { $0.w }.max() ?? 800), maxTileW)
        let maxAspect = sizes.map { Double($0.h) / Double($0.w) }.max() ?? 1
        let cellH = max(64, Int((Double(cellW) * min(maxAspect, 2.5)).rounded()))

        let margin = 28
        let gap = 16
        let titleH = settings.showSampleTitleInGrid ? 34 : 0
        let gridW = cols * cellW + (cols - 1) * gap
        let gridH = rows * (cellH + titleH) + (rows - 1) * gap
        let barW = settings.displayMode == .brightfield ? 0 : max(210, Int(Double(cellW) * 0.42))
        let barGap = barW > 0 ? gap : 0
        let minBarHeight = barW > 0 ? 260 : 0
        let contentH = max(gridH, minBarHeight)
        let totalW = margin * 2 + gridW + barGap + barW
        let totalH = margin * 2 + contentH
        guard totalW * totalH <= 80_000_000 else { return nil }

        guard
            let ctx = CGContext(
                data: nil,
                width: totalW,
                height: totalH,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: sRGBColorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        else { return nil }

        let isDark = (settings.colorbarTheme == .black)
        if settings.colorbarTheme == .transparent {
            ctx.clear(CGRect(x: 0, y: 0, width: totalW, height: totalH))
        } else if isDark {
            ctx.setFillColor(CGColor(colorSpace: sRGBColorSpace, components: [0.05, 0.05, 0.06, 1])!)
            ctx.fill(CGRect(x: 0, y: 0, width: totalW, height: totalH))
        } else {
            ctx.setFillColor(CGColor(colorSpace: sRGBColorSpace, components: [1, 1, 1, 1])!)
            ctx.fill(CGRect(x: 0, y: 0, width: totalW, height: totalH))
        }

        let textColor: NSColor = isDark ? .white : .black
        let para = NSMutableParagraphStyle()
        para.alignment = .center
        para.lineBreakMode = .byTruncatingMiddle
        let titleAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 20, weight: .semibold),
            .foregroundColor: textColor,
            .paragraphStyle: para,
        ]

        let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = nsCtx

        let gridTopOffset = margin + (contentH - gridH) / 2
        let gridLabels = settings.showSampleTitleInGrid ? disambiguatedDisplayLabels(for: samples) : [:]
        defer { NSGraphicsContext.restoreGraphicsState() }
        for (index, sample) in samples.enumerated() {
            guard let tile = renderSample(sample, settings: effectiveSettings) else { return nil }
            let r = index / cols
            let c = index % cols
            let cellX = margin + c * (cellW + gap)
            let rowTopFromTop = gridTopOffset + r * (cellH + titleH + gap)
            let cellBottomY = totalH - rowTopFromTop - titleH - cellH

            // Aspect-fit each tile cleanly inside (cellW, cellH) without stretching
            let imgW = CGFloat(tile.width)
            let imgH = CGFloat(tile.height)
            let fitScale = min(CGFloat(cellW) / max(imgW, 1), CGFloat(cellH) / max(imgH, 1))
            let drawW = imgW * fitScale
            let drawH = imgH * fitScale
            let drawX = CGFloat(cellX) + (CGFloat(cellW) - drawW) * 0.5
            let drawY = CGFloat(cellBottomY) + (CGFloat(cellH) - drawH) * 0.5

            let tileRect = CGRect(x: drawX, y: drawY, width: drawW, height: drawH)
            if settings.displayMode == .cutout { ctx.clear(tileRect) }
            ctx.interpolationQuality = .high
            ctx.draw(tile, in: tileRect)

            if settings.showSampleTitleInGrid {
                let labelText = gridLabels[sample.id] ?? sample.displayName
                let title = NSAttributedString(string: labelText, attributes: titleAttrs)
                let sz = title.size()
                let titleRect = CGRect(
                    x: CGFloat(cellX) + 4,
                    y: CGFloat(cellBottomY + cellH) + (CGFloat(titleH) - sz.height) * 0.40,
                    width: CGFloat(cellW) - 8,
                    height: sz.height + 4
                )
                title.draw(in: titleRect)
            }
        }
        guard barW > 0 else { return ctx.makeImage() }

        let barHeight = min(contentH, max(minBarHeight, max(cellH, Int(Double(contentH) * 0.85))))
        let (lo, hi) = effectiveSettings.effectiveRange(for: samples[0])
        guard let barImg = renderColorbar(lo: lo, hi: hi, settings: effectiveSettings, width: barW, height: barHeight)
        else {
            return nil
        }
        let barX = margin + gridW + barGap
        let barY = margin + (contentH - barHeight) / 2
        ctx.draw(barImg, in: CGRect(x: barX, y: barY, width: barW, height: barHeight))

        return ctx.makeImage()
    }

    /// Disambiguates duplicate `displayName` entries across folders for tables and figure grids while leaving unique names untouched.
    static func disambiguatedDisplayLabels(for samples: [BLT2Sample]) -> [UUID: String] {
        var counts: [String: Int] = [:]
        for s in samples { counts[s.displayName, default: 0] += 1 }
        var withParent: [UUID: String] = [:]
        var parentCounts: [String: Int] = [:]
        for s in samples {
            let label: String
            if (counts[s.displayName] ?? 0) > 1 {
                let parent = s.url.deletingLastPathComponent().lastPathComponent
                if !parent.isEmpty && !s.displayName.contains(parent) {
                    label = "\(s.displayName) (\(parent))"
                } else {
                    label = s.displayName
                }
            } else {
                label = s.displayName
            }
            withParent[s.id] = label
            parentCounts[label, default: 0] += 1
        }
        var usedLabels = Set<String>()
        var result: [UUID: String] = [:]
        // Reserve all non-colliding labels first so generated `#N` suffixes can never collide with an existing sample name.
        for s in samples {
            let base = withParent[s.id] ?? s.displayName
            if (parentCounts[base] ?? 0) == 1 {
                result[s.id] = base
                usedLabels.insert(base)
            }
        }
        var nextIndex: [String: Int] = [:]
        for s in samples where result[s.id] == nil {
            let base = withParent[s.id] ?? s.displayName
            var idx = (nextIndex[base] ?? 0) + 1
            while usedLabels.contains("\(base) #\(idx)") {
                idx += 1
            }
            nextIndex[base] = idx
            let unique = "\(base) #\(idx)"
            result[s.id] = unique
            usedLabels.insert(unique)
        }
        return result
    }

    /// O(1) geometric check matching `computeROIStats != nil` without reading any pixel buffer.
    static func roiHasAnySampledPixel(width: Int, height: Int, roi: ROIRegion) -> Bool {
        guard roi.shape != .none, width > 0, height > 0 else { return false }
        let rect = roi.pixelRect.standardized
        let minX = max(0.0, min(Double(rect.minX), Double(width)))
        let maxX = max(0.0, min(Double(rect.maxX), Double(width)))
        let minY = max(0.0, min(Double(rect.minY), Double(height)))
        let maxY = max(0.0, min(Double(rect.maxY), Double(height)))
        guard maxX > minX, maxY > minY else { return false }

        let xStart = max(0, Int(ceil(minX - 0.5)))
        let xEnd = min(width, Int(ceil(maxX - 0.5)))
        let yStart = max(0, Int(ceil(minY - 0.5)))
        let yEnd = min(height, Int(ceil(maxY - 0.5)))
        guard xEnd > xStart, yEnd > yStart else { return false }
        if roi.shape != .ellipse { return true }

        // Separable convex quadratic attains its minimum on the integer grid at the pixel center closest to (cx, cy).
        let cx = Double(rect.midX)
        let cy = Double(rect.midY)
        let ax = max(Double(rect.width) * 0.5, 1e-6)
        let ay = max(Double(rect.height) * 0.5, 1e-6)
        let bestX = min(max(Int((cx - 0.5).rounded()), xStart), xEnd - 1)
        let bestY = min(max(Int((cy - 0.5).rounded()), yStart), yEnd - 1)
        let dx = (Double(bestX) + 0.5 - cx) / ax
        let dy = (Double(bestY) + 0.5 - cy) / ay
        return dx * dx + dy * dy <= 1.0
    }

    /// Exact pixel-center quantitative ROI statistics on raw 16-bit luminescence counts (half-open bounds)
    static func computeROIStats(sample: BLT2Sample, roi: ROIRegion, settings: RenderSettings) -> ROIStats? {
        guard roi.shape != .none,
            sample.width > 0, sample.height > 0,
            sample.luminescence.count == sample.width * sample.height
        else { return nil }

        let rect = roi.pixelRect.standardized
        let minX = max(0.0, min(Double(rect.minX), Double(sample.width)))
        let maxX = max(0.0, min(Double(rect.maxX), Double(sample.width)))
        let minY = max(0.0, min(Double(rect.minY), Double(sample.height)))
        let maxY = max(0.0, min(Double(rect.maxY), Double(sample.height)))
        guard maxX > minX, maxY > minY else { return nil }

        // Pixel (x, y) has center (x + 0.5, y + 0.5)
        // Inside half-open [minX, maxX) iff minX <= x + 0.5 < maxX
        let xStart = max(0, Int(ceil(minX - 0.5)))
        let xEnd = min(sample.width, Int(ceil(maxX - 0.5)))
        let yStart = max(0, Int(ceil(minY - 0.5)))
        let yEnd = min(sample.height, Int(ceil(maxY - 0.5)))
        guard xEnd > xStart, yEnd > yStart else { return nil }

        let cx = rect.midX
        let cy = rect.midY
        let ax = max(rect.width * 0.5, 1e-6)
        let ay = max(rect.height * 0.5, 1e-6)

        let (lo, _) = settings.effectiveRange(for: sample)
        let fullW = sample.width

        var count = 0
        // 32 million 16-bit samples fit exactly in UInt64, including their squared sum.
        var sum: UInt64 = 0
        var sumSq: UInt64 = 0
        var netSum = 0.0
        var minV: UInt16 = .max
        var maxV: UInt16 = 0

        sample.luminescence.withUnsafeBufferPointer { buf in
            for y in yStart..<yEnd {
                let py = Double(y) + 0.5
                let dy = (py - cy) / ay
                let dy2 = dy * dy
                let rowOff = y * fullW
                for x in xStart..<xEnd {
                    if roi.shape == .ellipse {
                        let px = Double(x) + 0.5
                        let dx = (px - cx) / ax
                        if dx * dx + dy2 > 1.0 { continue }
                    }
                    let v = buf[rowOff + x]
                    let dv = Double(v)
                    count += 1
                    sum += UInt64(v)
                    sumSq += UInt64(v) * UInt64(v)
                    if dv > lo { netSum += (dv - lo) }
                    if v < minV { minV = v }
                    if v > maxV { maxV = v }
                }
            }
        }

        guard count > 0 else { return nil }
        let mean = Double(sum) / Double(count)
        // Center on floor(mean) before converting to Double to preserve small variances.
        let n = UInt64(count)
        let center = sum / n
        let centeredSquares = sumSq - center * (2 * sum - center * n)
        let fraction = Double(sum % n) / Double(count)
        let variance = max(0.0, Double(centeredSquares) / Double(count) - fraction * fraction)
        return ROIStats(
            pixelCount: count,
            totalCounts: Double(sum),
            netTotalAboveMin: netSum,
            mean: mean,
            maxVal: maxV,
            minVal: minV,
            stdDev: sqrt(variance)
        )
    }
}
