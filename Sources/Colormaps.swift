import Foundation
import SwiftUI

enum FluorescenceColormap: String, CaseIterable, Identifiable, Sendable {
    case bltRainbow = "bltRainbow"
    case ivisRainbow = "ivisRainbow"
    case inferno = "inferno"
    case magma = "magma"
    case fire = "fire"
    case viridis = "viridis"
    case hot = "hot"
    case grayscale = "grayscale"

    var id: String { rawValue }

    var localizedTitle: String {
        switch self {
        case .bltRainbow: return L10n.tr("BLT 风格彩虹")
        case .ivisRainbow: return L10n.tr("IVIS 风格彩虹")
        case .inferno: return "Inferno"
        case .magma: return "Magma"
        case .fire: return "Fire"
        case .viridis: return "Viridis"
        case .hot: return "Hot"
        case .grayscale: return L10n.tr("灰度")
        }
    }

    var shortName: String {
        switch self {
        case .bltRainbow: return L10n.tr("BLT 风格")
        case .ivisRainbow: return L10n.tr("IVIS 风格")
        case .inferno: return "Inferno"
        case .magma: return "Magma"
        case .fire: return "Fire"
        case .viridis: return "Viridis"
        case .hot: return "Hot"
        case .grayscale: return L10n.tr("灰度")
        }
    }

    /// Stable, locale-independent ASCII identifier for CSV metadata and exported filenames.
    var csvIdentifier: String {
        switch self {
        case .bltRainbow: return "BLT_Rainbow"
        case .ivisRainbow: return "IVIS_Rainbow"
        case .inferno: return "Inferno"
        case .magma: return "Magma"
        case .fire: return "Fire"
        case .viridis: return "Viridis"
        case .hot: return "Hot"
        case .grayscale: return "Grayscale"
        }
    }

    struct Stop: Sendable {
        let t: Double
        let r: Double
        let g: Double
        let b: Double
    }

    var stops: [Stop] {
        switch self {
        case .bltRainbow:
            // Approximate BLT-style spectrum. No vendor LUT is bundled.
            return [
                Stop(t: 0.000, r: 133, g: 0, b: 255),
                Stop(t: 0.091, r: 0, g: 0, b: 255),
                Stop(t: 0.273, r: 0, g: 255, b: 255),
                Stop(t: 0.455, r: 0, g: 255, b: 0),
                Stop(t: 0.636, r: 255, g: 255, b: 0),
                Stop(t: 1.000, r: 255, g: 0, b: 0),
            ]
        case .ivisRainbow:
            return [
                Stop(t: 0.00, r: 0, g: 0, b: 180),
                Stop(t: 0.15, r: 0, g: 60, b: 255),
                Stop(t: 0.35, r: 0, g: 240, b: 255),
                Stop(t: 0.55, r: 0, g: 255, b: 40),
                Stop(t: 0.78, r: 255, g: 245, b: 0),
                Stop(t: 1.00, r: 255, g: 0, b: 0),
            ]
        case .inferno:
            return [
                Stop(t: 0.000, r: 0, g: 0, b: 4),
                Stop(t: 0.125, r: 27, g: 12, b: 65),
                Stop(t: 0.250, r: 74, g: 12, b: 107),
                Stop(t: 0.375, r: 120, g: 28, b: 109),
                Stop(t: 0.500, r: 165, g: 44, b: 96),
                Stop(t: 0.625, r: 207, g: 68, b: 70),
                Stop(t: 0.750, r: 237, g: 105, b: 37),
                Stop(t: 0.875, r: 251, g: 155, b: 6),
                Stop(t: 1.000, r: 252, g: 255, b: 164),
            ]
        case .magma:
            return [
                Stop(t: 0.000, r: 0, g: 0, b: 4),
                Stop(t: 0.125, r: 24, g: 15, b: 61),
                Stop(t: 0.250, r: 68, g: 15, b: 118),
                Stop(t: 0.375, r: 114, g: 31, b: 129),
                Stop(t: 0.500, r: 158, g: 47, b: 127),
                Stop(t: 0.625, r: 205, g: 64, b: 113),
                Stop(t: 0.750, r: 241, g: 96, b: 93),
                Stop(t: 0.875, r: 253, g: 150, b: 104),
                Stop(t: 1.000, r: 252, g: 253, b: 191),
            ]
        case .fire:
            return [
                Stop(t: 0.000, r: 0, g: 0, b: 0),
                Stop(t: 0.160, r: 40, g: 0, b: 130),
                Stop(t: 0.330, r: 135, g: 0, b: 190),
                Stop(t: 0.500, r: 215, g: 20, b: 75),
                Stop(t: 0.680, r: 255, g: 110, b: 0),
                Stop(t: 0.850, r: 255, g: 220, b: 0),
                Stop(t: 1.000, r: 255, g: 255, b: 255),
            ]
        case .viridis:
            return [
                Stop(t: 0.000, r: 68, g: 1, b: 84),
                Stop(t: 0.143, r: 70, g: 50, b: 126),
                Stop(t: 0.286, r: 54, g: 92, b: 141),
                Stop(t: 0.429, r: 39, g: 127, b: 142),
                Stop(t: 0.571, r: 31, g: 161, b: 135),
                Stop(t: 0.714, r: 74, g: 193, b: 109),
                Stop(t: 0.857, r: 159, g: 218, b: 58),
                Stop(t: 1.000, r: 253, g: 231, b: 37),
            ]
        case .hot:
            return [
                Stop(t: 0.000, r: 0, g: 0, b: 0),
                Stop(t: 0.375, r: 255, g: 0, b: 0),
                Stop(t: 0.750, r: 255, g: 255, b: 0),
                Stop(t: 1.000, r: 255, g: 255, b: 255),
            ]
        case .grayscale:
            return [
                Stop(t: 0.0, r: 0, g: 0, b: 0),
                Stop(t: 1.0, r: 255, g: 255, b: 255),
            ]
        }
    }

    func rgb(at tRaw: Double) -> (UInt8, UInt8, UInt8) {
        let t = min(max(tRaw, 0.0), 1.0)
        let s = stops
        if t <= s[0].t {
            return (UInt8(s[0].r), UInt8(s[0].g), UInt8(s[0].b))
        }
        for i in 0..<(s.count - 1) {
            let a = s[i]
            let b = s[i + 1]
            if t <= b.t {
                let frac = (b.t > a.t) ? (t - a.t) / (b.t - a.t) : 0.0
                let r = a.r + frac * (b.r - a.r)
                let g = a.g + frac * (b.g - a.g)
                let bl = a.b + frac * (b.b - a.b)
                return (
                    UInt8(min(max(r.rounded(), 0), 255)),
                    UInt8(min(max(g.rounded(), 0), 255)),
                    UInt8(min(max(bl.rounded(), 0), 255))
                )
            }
        }
        let last = s[s.count - 1]
        return (UInt8(last.r), UInt8(last.g), UInt8(last.b))
    }

    private static let cachedLUTs: [FluorescenceColormap: [UInt8]] = Dictionary(
        uniqueKeysWithValues: FluorescenceColormap.allCases.map { map in
            var table = [UInt8](repeating: 0, count: 256 * 3)
            for i in 0..<256 {
                let (r, g, b) = map.rgb(at: Double(i) / 255.0)
                table[i * 3] = r
                table[i * 3 + 1] = g
                table[i * 3 + 2] = b
            }
            return (map, table)
        }
    )

    /// 256-entry flattened RGB lookup table [r0, g0, b0, r1, g1, b1, ...]
    var lut256: [UInt8] {
        Self.cachedLUTs[self] ?? []
    }

    var swiftUIGradient: LinearGradient {
        let gradientStops = stops.map { stop in
            Gradient.Stop(
                color: Color(red: stop.r / 255.0, green: stop.g / 255.0, blue: stop.b / 255.0),
                location: stop.t
            )
        }
        return LinearGradient(stops: gradientStops, startPoint: .leading, endPoint: .trailing)
    }
}
