import SwiftUI

/// A single even-odd silhouette for both appearances and the app icon.
struct MicroscopeMark: Shape {
    func path(in rect: CGRect) -> Path {
        var mark = Path()
        let compact = min(rect.width, rect.height) < 32
        func curve(_ x1: CGFloat, _ y1: CGFloat, _ x2: CGFloat, _ y2: CGFloat, _ x: CGFloat, _ y: CGFloat) {
            mark.addCurve(to: CGPoint(x: x, y: y), control1: CGPoint(x: x1, y: y1), control2: CGPoint(x: x2, y: y2))
        }

        // Eyepiece, barrel and objective. Give the pivot extra clearance at Finder list sizes.
        let axis = CGAffineTransform(translationX: 795, y: 195).rotated(by: .pi / 5.5)
        mark.addRoundedRect(in: CGRect(x: -98, y: -44, width: 196, height: 88),
                            cornerSize: CGSize(width: 44, height: 44), transform: axis)
        let gap: CGFloat = compact ? 32 : 0
        mark.move(to: CGPoint(x: 665 - gap / 2, y: 237 + gap))
        curve(677 - gap / 2, 218 + gap, 699 - gap / 2, 214 + gap, 718 - gap / 2, 226 + gap)
        mark.addLine(to: CGPoint(x: 794 - gap / 2, y: 275 + gap))
        curve(812 - gap / 2, 287 + gap, 815 - gap / 2, 307 + gap, 803 - gap / 2, 326 + gap)
        mark.addLine(to: CGPoint(x: 743, y: 417 - gap))
        curve(640 - gap, 369 - gap, 541 - gap, 506, 627 - gap, 588 + gap / 2)
        mark.addLine(to: CGPoint(x: 545, y: 715 - gap))
        curve(536, 729 - gap, 521, 730 - gap, 507, 721 - gap)
        mark.addLine(to: CGPoint(x: 417, y: 663 - gap))
        curve(401, 653 - gap, 401, 637 - gap, 410, 623 - gap)
        mark.closeSubpath()
        mark.move(to: CGPoint(x: 414, y: 681))
        mark.addLine(to: CGPoint(x: 503, y: 737))
        mark.addLine(to: CGPoint(x: 467, y: 793))
        curve(453, 816, 429, 806, 395, 784)
        curve(374, 771, 368, 755, 379, 736)
        mark.closeSubpath()

        // Arm, focusing knob and base form one continuous outline.
        mark.move(to: CGPoint(x: 785, y: 480))
        curve(1032, 568, 1014, 948, 763, 1046)
        mark.addLine(to: CGPoint(x: 946, y: 1046))
        curve(1006, 1046, 1006, 1136, 946, 1136)
        mark.addLine(to: CGPoint(x: 308, y: 1136))
        curve(248, 1136, 248, 1046, 308, 1046)
        mark.addLine(to: CGPoint(x: 463, y: 1046))
        mark.addLine(to: CGPoint(x: 463, y: 958))
        mark.addLine(to: CGPoint(x: 631, y: 958))
        curve(846, 958, 909, 664, 743, 592)
        curve(682, 627, 607, 581, 607, 512)
        curve(607, 410, 749, 384, 785, 480)
        mark.closeSubpath()
        let radius: CGFloat = compact ? 52 : 42
        mark.addEllipse(in: CGRect(x: 699 - radius, y: 512 - radius, width: radius * 2, height: radius * 2))
        mark.addRoundedRect(in: CGRect(x: 276, y: 846, width: 341, height: 72),
                            cornerSize: CGSize(width: 36, height: 36))

        let scale = min(rect.width / 728, rect.height / 1014)
        return mark.applying(CGAffineTransform(translationX: rect.midX, y: rect.midY)
            .scaledBy(x: scale, y: scale)
            .translatedBy(x: -627, y: -629))
    }
}

struct BrandHeader: View {
    let subtitle: String

    var body: some View {
        VStack(spacing: 8) {
            MicroscopeMark()
                .fill(.primary, style: FillStyle(eoFill: true))
                .frame(width: 76, height: 76)
                .padding(.bottom, 8)
                .accessibilityHidden(true)
            Text("OpenBLT2").font(.title.bold())
            Text(subtitle).foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center)
    }
}

private struct WorkspaceSurface: ViewModifier {
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        content
            .background(.background.secondary, in: shape)
            .overlay {
                if contrast == .increased {
                    shape.strokeBorder(.secondary).allowsHitTesting(false)
                }
            }
    }
}

private struct WorkspaceHUD: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var solid
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        content
            .background {
                if solid {
                    Capsule().fill(.background.secondary)
                } else {
                    Capsule().fill(.regularMaterial)
                }
            }
            .overlay(Capsule().strokeBorder(.primary.opacity(contrast == .increased ? 0.5 : 0.08)))
            .shadow(color: .black.opacity(0.08), radius: 5, y: 2)
    }
}

extension View {
    func workspaceSurface() -> some View { modifier(WorkspaceSurface()) }
    func workspaceHUD() -> some View { modifier(WorkspaceHUD()) }
}

struct WorkspaceCard<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.headline).accessibilityAddTraits(.isHeader)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .workspaceSurface()
    }
}

/// Use native controls so the primary action follows the user's accent and keyboard focus.
struct CapsuleAction: View {
    let title: String
    let symbol: String?
    let primary: Bool
    let preventTruncation: Bool
    let action: () -> Void

    init(
        _ title: String,
        systemImage: String? = nil,
        primary: Bool = false,
        preventTruncation: Bool = false,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.symbol = systemImage
        self.primary = primary
        self.preventTruncation = preventTruncation
        self.action = action
    }

    private var button: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let symbol { Image(systemName: symbol).accessibilityHidden(true) }
                if preventTruncation {
                    Text(title)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                } else {
                    Text(title)
                }
            }
            .frame(maxWidth: .infinity)
        }
        .buttonBorderShape(.capsule)
    }

    var body: some View {
        if primary {
            button.buttonStyle(.borderedProminent)
        } else {
            button.buttonStyle(.bordered)
        }
    }
}
