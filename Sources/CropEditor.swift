import AppKit
import SwiftUI

/// All edits are measured from the original image, never from an already cropped preview.
struct CropSelection: Equatable {
    enum Side: String, CaseIterable {
        case left, right, top, bottom

        var localizedTitle: String {
            switch self {
            case .left: return L10n.tr("左")
            case .right: return L10n.tr("右")
            case .top: return L10n.tr("上")
            case .bottom: return L10n.tr("下")
            }
        }

        var accessibilityLabel: String {
            switch self {
            case .left: return L10n.tr("左侧裁掉的像素数")
            case .right: return L10n.tr("右侧裁掉的像素数")
            case .top: return L10n.tr("上侧裁掉的像素数")
            case .bottom: return L10n.tr("下侧裁掉的像素数")
            }
        }
    }

    let width: Int
    let height: Int
    let crop: ImageCrop

    var pixels: (x0: Int, y0: Int, w: Int, h: Int) { crop.pixelRect(width: width, height: height) }

    subscript(_ side: Side) -> Int {
        let p = pixels
        switch side {
        case .left: return p.x0
        case .right: return width - p.x0 - p.w
        case .top: return p.y0
        case .bottom: return height - p.y0 - p.h
        }
    }

    func limit(for side: Side) -> Int {
        switch side {
        case .left: return max(0, width - self[.right] - ImageCrop.minimumPixels)
        case .right: return max(0, width - self[.left] - ImageCrop.minimumPixels)
        case .top: return max(0, height - self[.bottom] - ImageCrop.minimumPixels)
        case .bottom: return max(0, height - self[.top] - ImageCrop.minimumPixels)
        }
    }

    func changing(_ side: Side, to value: Int) -> ImageCrop {
        var result = crop
        func inset(_ length: Int, opposite: Side) -> Double {
            let limit = max(0, length - self[opposite] - ImageCrop.minimumPixels)
            return Double(min(max(value, 0), limit)) / Double(length)
        }
        // A smaller sample may have expanded a shared crop to the minimum size.
        // Keep its visible opposite edge anchored when the user pulls this edge back.
        switch side {
        case .left:
            result.left = inset(width, opposite: .right)
            if (crop.right * Double(width)).rounded() != Double(self[.right]) {
                result.right = Double(self[.right]) / Double(width)
            }
        case .right: result.right = inset(width, opposite: .left)
        case .top:
            result.top = inset(height, opposite: .bottom)
            if (crop.bottom * Double(height)).rounded() != Double(self[.bottom]) {
                result.bottom = Double(self[.bottom]) / Double(height)
            }
        case .bottom: result.bottom = inset(height, opposite: .top)
        }
        return result
    }

    func rect(in image: CGRect) -> CGRect {
        let sx = image.width / CGFloat(width), sy = image.height / CGFloat(height)
        let p = pixels
        return CGRect(x: image.minX + CGFloat(p.x0) * sx, y: image.minY + CGFloat(p.y0) * sy,
                      width: CGFloat(p.w) * sx, height: CGFloat(p.h) * sy)
    }
}

/// Anchor both hit testing and translation to the frame at mouse-down to avoid cumulative rounding.
struct CropDrag {
    let start: CropSelection
    let image: CGRect
    let horizontal: CropSelection.Side?
    let vertical: CropSelection.Side?

    init?(_ start: CropSelection, image: CGRect, point: CGPoint) {
        guard image.width > 0, image.height > 0 else { return nil }
        let box = start.rect(in: image)
        guard box.insetBy(dx: -10, dy: -10).contains(point) else { return nil }
        self.start = start
        self.image = image
        // Leave space to grab the middle of even a very small selection.
        let x = min(10, box.width / 3), y = min(10, box.height / 3)
        horizontal = point.x <= box.minX + x ? .left : (point.x >= box.maxX - x ? .right : nil)
        vertical = point.y <= box.minY + y ? .top : (point.y >= box.maxY - y ? .bottom : nil)
    }

    func translated(by offset: CGSize) -> ImageCrop {
        let dx = Int((offset.width * CGFloat(start.width) / image.width).rounded())
        let dy = Int((offset.height * CGFloat(start.height) / image.height).rounded())
        var result = start.crop
        if horizontal == nil && vertical == nil {
            let x = min(max(dx, -start[.left]), start[.right])
            let y = min(max(dy, -start[.top]), start[.bottom])
            if x != 0 {
                result.left = Double(start[.left] + x) / Double(start.width)
                result.right = Double(start[.right] - x) / Double(start.width)
            }
            if y != 0 {
                result.top = Double(start[.top] + y) / Double(start.height)
                result.bottom = Double(start[.bottom] - y) / Double(start.height)
            }
        } else {
            if let h = horizontal, dx != 0 {
                result = start.changing(h, to: start[h] + (h == .left ? dx : -dx))
            }
            if let v = vertical, dy != 0 {
                let current = CropSelection(width: start.width, height: start.height, crop: result)
                result = current.changing(v, to: start[v] + (v == .top ? dy : -dy))
            }
        }
        return result
    }

    @MainActor var cursor: NSCursor {
        if horizontal == nil && vertical == nil { return .openHand }
        if #available(macOS 15, *) {
            let position: NSCursor.FrameResizePosition
            switch (horizontal, vertical) {
            case (.left, .top): position = .topLeft
            case (.right, .top): position = .topRight
            case (.left, .bottom): position = .bottomLeft
            case (.right, .bottom): position = .bottomRight
            case (.left, _): position = .left
            case (.right, _): position = .right
            case (_, .top): position = .top
            default: position = .bottom
            }
            return .frameResize(position: position, directions: .all)
        }
        return horizontal == nil ? .resizeUpDown : (vertical == nil ? .resizeLeftRight : .crosshair)
    }
}

struct CropCanvas: View {
    @ObservedObject var state: AppState
    let sample: BLT2Sample
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label(L10n.tr("裁切"), systemImage: "crop").font(.headline)
                Text(sample.displayName).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                Spacer()
                Button(L10n.tr("取消")) { state.finishCrop(apply: false) }
                    .conditionalShortcut(.cancelAction, active: !state.isEditingCropField)
                Button(L10n.tr("完成")) { state.finishCrop(apply: true) }
                    .conditionalShortcut(.defaultAction, active: !state.isEditingCropField)
                    .buttonStyle(.borderedProminent)
            }
            .buttonBorderShape(.capsule)
            .controlSize(.large)
            .frame(minHeight: 56)

            GeometryReader { proxy in
                let w = CGFloat(sample.width), h = CGFloat(sample.height)
                let scale = min(max(1, proxy.size.width - 32) / w, max(1, proxy.size.height - 32) / h)
                let image = CGRect(x: (proxy.size.width - w * scale) / 2, y: (proxy.size.height - h * scale) / 2,
                                   width: w * scale, height: h * scale)
                ZStack {
                    Color(white: scheme == .dark ? 0.10 : 0.94)
                    if let frame = state.activeRenderedFrame,
                       frame.sampleID == sample.id,
                       frame.crop == .full,
                       frame.image.width == sample.width,
                       frame.image.height == sample.height,
                       let crop = state.cropDraft {
                        let selection = CropSelection(width: sample.width, height: sample.height, crop: crop)
                        if state.previewSettings.displayMode == .cutout {
                            CheckerboardBackground().frame(width: image.width, height: image.height)
                        }
                        Image(decorative: frame.image, scale: 1)
                            .resizable().interpolation(.high)
                            .frame(width: image.width, height: image.height)
                        CropOverlay(image: image, box: selection.rect(in: image))
                            .overlay {
                                CropInteraction(selection: selection, image: image) { crop in
                                    if state.isCropping, crop != state.cropDraft { state.cropDraft = crop }
                                }
                            }
                    } else {
                        VStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text(L10n.tr("正在准备完整原图…"))
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .onDisappear { NSCursor.arrow.set() }
        }
        .padding(.horizontal, 12).padding(.bottom, 12)
    }
}

/// Track mouse positions in the same fixed, top-left coordinate space as the overlay.
private struct CropInteraction: NSViewRepresentable {
    let selection: CropSelection
    let image: CGRect
    let update: (ImageCrop) -> Void

    func makeNSView(context: Context) -> Surface {
        let view = Surface()
        view.addTrackingArea(NSTrackingArea(rect: .zero, options: [
            .activeInKeyWindow, .inVisibleRect, .mouseMoved, .cursorUpdate, .mouseEnteredAndExited
        ], owner: view))
        return view
    }

    func updateNSView(_ view: Surface, context: Context) { view.interaction = self }

    final class Surface: NSView {
        var interaction: CropInteraction?
        private var drag: CropDrag?
        private var origin = CGPoint.zero
        override var isFlipped: Bool { true }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        private func target(_ event: NSEvent) -> CropDrag? {
            guard let interaction else { return nil }
            return CropDrag(interaction.selection, image: interaction.image, point: convert(event.locationInWindow, from: nil))
        }

        override func cursorUpdate(with event: NSEvent) {
            if let drag {
                (drag.horizontal == nil && drag.vertical == nil ? NSCursor.closedHand : drag.cursor).set()
            } else {
                (target(event)?.cursor ?? .arrow).set()
            }
        }

        override func mouseMoved(with event: NSEvent) { cursorUpdate(with: event) }
        override func mouseExited(with event: NSEvent) { NSCursor.arrow.set() }

        override func mouseDown(with event: NSEvent) {
            window?.makeFirstResponder(nil)
            origin = convert(event.locationInWindow, from: nil)
            drag = target(event)
            cursorUpdate(with: event)
        }

        override func mouseDragged(with event: NSEvent) {
            guard let drag else { return }
            let point = convert(event.locationInWindow, from: nil)
            interaction?.update(drag.translated(by: CGSize(width: point.x - origin.x, height: point.y - origin.y)))
        }

        override func mouseUp(with event: NSEvent) {
            mouseDragged(with: event)
            drag = nil
            cursorUpdate(with: event)
        }
    }
}

private struct CropOverlay: View {
    let image: CGRect
    let box: CGRect

    var body: some View {
        Canvas { context, _ in
            var shade = Path(image)
            shade.addRect(box)
            context.fill(shade, with: .color(.black.opacity(0.62)), style: FillStyle(eoFill: true))
            let border = Path(box)
            context.stroke(border, with: .color(.black.opacity(0.7)), lineWidth: 3)
            context.stroke(border, with: .color(.white), lineWidth: 1)
            var grips = Path()
            let arm = min(16, box.width / 4, box.height / 4)
            for x in [box.minX, box.maxX] {
                for y in [box.minY, box.maxY] {
                    grips.move(to: CGPoint(x: x, y: y + (y == box.minY ? arm : -arm)))
                    grips.addLine(to: CGPoint(x: x, y: y))
                    grips.addLine(to: CGPoint(x: x + (x == box.minX ? arm : -arm), y: y))
                }
                if box.height > 64 {
                    grips.move(to: CGPoint(x: x, y: box.midY - 9))
                    grips.addLine(to: CGPoint(x: x, y: box.midY + 9))
                }
            }
            if box.width > 64 {
                for y in [box.minY, box.maxY] {
                    grips.move(to: CGPoint(x: box.midX - 9, y: y))
                    grips.addLine(to: CGPoint(x: box.midX + 9, y: y))
                }
            }
            context.stroke(grips, with: .color(.black.opacity(0.6)),
                           style: StrokeStyle(lineWidth: 6, lineCap: .round, lineJoin: .round))
            context.stroke(grips, with: .color(.white),
                           style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round))
        }
    }
}

struct CropCard: View {
    @ObservedObject var state: AppState
    let sample: BLT2Sample
    @FocusState private var focused: CropSelection.Side?
    @State private var editingText: [CropSelection.Side: String] = [:]
    @State private var fieldStartCrop: ImageCrop?
    @State private var clampHint: String?

    private var selection: CropSelection {
        CropSelection(width: sample.width, height: sample.height, crop: state.cropDraft ?? state.settings.crop)
    }

    var body: some View {
        WorkspaceCard(L10n.tr("裁切")) {
            let p = selection.pixels
            HStack {
                Text(L10n.tr("裁切后")).foregroundStyle(.secondary)
                Spacer()
                Text(verbatim: "\(p.w) × \(p.h) px").monospacedDigit()
            }
            VStack(spacing: 8) {
                HStack(spacing: 12) { field(.left); field(.right) }
                HStack(spacing: 12) { field(.top); field(.bottom) }
            }
            if let clampHint {
                Text(clampHint)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                CapsuleAction(L10n.tr("居中裁黑边")) { preset(.centered) }
                CapsuleAction(L10n.tr("重置")) { preset(.full) }
            }
            if state.isCropping {
                VStack(alignment: .leading, spacing: 4) {
                    Text(L10n.tr("拖动边角调整大小，拖动框内移动选区；在画布顶部点「完成」应用。"))
                    if state.samples.count > 1 { Text(L10n.tr("所有样本按相同比例裁切。")) }
                }
                .font(.footnote).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            } else {
                CapsuleAction(L10n.tr("调整裁切"), systemImage: "crop", primary: true) { state.beginCrop() }
                    .controlSize(.large)
            }
        }
        .onChange(of: focused) { oldSide, newSide in
            state.isEditingCropField = (newSide != nil)
            if let oldSide {
                editingText.removeValue(forKey: oldSide)
                clampHint = nil
            }
            if newSide != nil {
                fieldStartCrop = state.cropDraft ?? state.settings.crop
            } else {
                fieldStartCrop = nil
                clampHint = nil
            }
        }
        .onChange(of: state.activeSampleID) { _, _ in
            focused = nil
            state.isEditingCropField = false
            editingText.removeAll()
            fieldStartCrop = nil
            clampHint = nil
        }
        .onChange(of: state.cropDraft) { _, newDraft in
            guard newDraft != nil else { return }
            let current = CropSelection(width: sample.width, height: sample.height, crop: newDraft ?? state.settings.crop)
            var externallyChanged = false
            for side in CropSelection.Side.allCases {
                if let text = editingText[side], let typed = Int(text), typed != current[side] {
                    editingText.removeValue(forKey: side)
                    externallyChanged = true
                }
            }
            if focused == nil || externallyChanged {
                clampHint = nil
            }
        }
        .onChange(of: state.isCropping) {
            if !state.isCropping {
                focused = nil
                state.isEditingCropField = false
                editingText.removeAll()
                fieldStartCrop = nil
                clampHint = nil
            }
        }
        .onDisappear {
            state.isEditingCropField = false
            clampHint = nil
        }
        .onExitCommand {
            guard let side = focused else { return }
            editingText.removeValue(forKey: side)
            if state.isCropping, let original = fieldStartCrop {
                state.cropDraft = original
            }
            clampHint = nil
            focused = nil
        }
    }

    @MainActor
    @discardableResult
    static func applyEdgeChange(
        side: CropSelection.Side,
        pixels: Int,
        selection: CropSelection,
        to state: AppState
    ) -> Bool {
        let clamped = min(max(pixels, 0), selection.limit(for: side))
        guard clamped != selection[side] else { return false }
        state.beginCrop()
        guard state.isCropping else { return false }
        state.cropDraft = selection.changing(side, to: clamped)
        return true
    }

    private func preset(_ crop: ImageCrop) {
        focused = nil
        editingText.removeAll()
        fieldStartCrop = nil
        clampHint = nil
        state.setCrop(crop)
    }

    private func field(_ side: CropSelection.Side) -> some View {
        let value = selection[side]
        return HStack(spacing: 4) {
            Text(side.localizedTitle)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            TextField("0", text: Binding(
                get: { editingText[side] ?? String(value) },
                set: { text in
                    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if trimmed.isEmpty {
                        // Hold empty string while typing so clearing a field does not jump the crop box to 0.
                        if focused == side {
                            editingText[side] = ""
                        } else {
                            editingText.removeValue(forKey: side)
                        }
                        clampHint = nil
                        return
                    }
                    guard let pixels = Int(trimmed) else {
                        clampHint = (focused == side) ? L10n.tr("请输入整数像素值。") : nil
                        return
                    }
                    let limit = selection.limit(for: side)
                    let clamped = min(max(pixels, 0), limit)
                    if pixels < 0 {
                        clampHint = (focused == side) ? L10n.tr("裁切像素不能小于 0，已限制为 0 px。") : nil
                    } else if pixels > limit {
                        clampHint = (focused == side) ? L10n.fmt("至少保留 %lld px 选区，已限制为 %lld px。", ImageCrop.minimumPixels, limit) : nil
                    } else {
                        clampHint = nil
                    }
                    // AppKit also writes the existing text back when a field loses focus.
                    guard clamped != value else {
                        if focused == side {
                            editingText[side] = String(clamped)
                        } else {
                            editingText.removeValue(forKey: side)
                        }
                        return
                    }
                    guard Self.applyEdgeChange(side: side, pixels: clamped, selection: selection, to: state) else {
                        editingText.removeValue(forKey: side)
                        clampHint = nil
                        return
                    }
                    if focused == side {
                        editingText[side] = String(clamped)
                    } else {
                        editingText.removeValue(forKey: side)
                    }
                }))
                .focused($focused, equals: side)
                .multilineTextAlignment(.trailing)
                .textFieldStyle(.roundedBorder)
                .monospacedDigit()
                .frame(minWidth: 44)
                .accessibilityLabel(side.accessibilityLabel)
                .onSubmit {
                    editingText.removeValue(forKey: side)
                    clampHint = nil
                    focused = nil
                }
            Text("px").foregroundStyle(.secondary)
        }
    }
}

private extension View {
    @ViewBuilder func conditionalShortcut(_ shortcut: KeyboardShortcut, active: Bool) -> some View {
        if active {
            keyboardShortcut(shortcut)
        } else {
            self
        }
    }
}
