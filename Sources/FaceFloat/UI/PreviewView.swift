import AppKit
import SwiftUI

/// Left side of the control window: the live FaceTime frame with the tracker's face boxes,
/// click-to-select, and a short hint and legend underneath.
struct PreviewPane: View {
    @ObservedObject var preview: PreviewModel
    let statusTitle: String
    let statusDetail: String
    let statusSymbol: String
    let needsPermission: Bool
    let openPermissionSettings: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ZStack {
                Color.black
                if let image = preview.image {
                    PreviewCanvas(image: image, snapshot: preview.snapshot)
                    PreviewInteractionLayer(
                        imageSize: CGSize(width: image.width, height: image.height),
                        faceBoxes: preview.snapshot?.candidates.map(\.box) ?? [],
                        onSelect: { preview.selectTarget(at: $0) },
                        onIgnore: { preview.ignoreFace(at: $0) },
                        onMiss: { preview.reportMiss() }
                    )
                } else {
                    placeholder
                }
                if let feedback = preview.feedback {
                    VStack {
                        Text(feedback)
                            .font(.callout.weight(.medium))
                            .foregroundColor(.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(Capsule().fill(Color.black.opacity(0.7)))
                            .padding(.top, 12)
                        Spacer()
                    }
                    .allowsHitTesting(false)
                    .transition(.opacity)
                }
            }
            .animation(.easeInOut(duration: 0.2), value: preview.feedback)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
            )

            HStack(spacing: 6) {
                Image(systemName: "cursorarrow.click")
                    .foregroundStyle(.secondary)
                Text("Click her face to lock on. Right-click your own face to ignore it.")
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            .font(.callout)

            PreviewLegend()
        }
    }

    private var placeholder: some View {
        VStack(spacing: 10) {
            Image(systemName: statusSymbol)
                .font(.system(size: 40, weight: .regular))
                .foregroundColor(.white.opacity(0.55))
            Text(statusTitle)
                .font(.title3.weight(.semibold))
                .foregroundColor(.white.opacity(0.9))
                .multilineTextAlignment(.center)
                .lineLimit(3)
            Text(statusDetail)
                .font(.callout)
                .foregroundColor(.white.opacity(0.6))
                .multilineTextAlignment(.center)
                .frame(maxWidth: 360)
            if needsPermission {
                Button("Open Screen Recording Settings", action: openPermissionSettings)
                    .padding(.top, 4)
            }
        }
        .padding(24)
    }
}

/// Color key for the boxes drawn on the preview.
private struct PreviewLegend: View {
    var body: some View {
        HStack(spacing: 12) {
            item(.green, "Her", dashed: false)
            item(.yellow, "Face", dashed: false)
            item(.red, "Rejected", dashed: true)
            item(.blue, "You / ignored", dashed: true)
            item(.white, "Crop", dashed: false)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .lineLimit(1)
    }

    private func item(_ color: Color, _ title: String, dashed: Bool) -> some View {
        HStack(spacing: 4) {
            RoundedRectangle(cornerRadius: 2)
                .strokeBorder(color, style: StrokeStyle(lineWidth: 2, dash: dashed ? [3, 2] : []))
                .background(RoundedRectangle(cornerRadius: 2).fill(color == .white ? Color.gray.opacity(0.5) : Color.clear))
                .frame(width: 12, height: 9)
            Text(title)
        }
    }
}

// MARK: - Drawing

/// Draws the frame aspect-fit, the self-view zone, the crop and the face boxes.
/// Snapshot coordinates are normalized with a bottom-left origin; Canvas is top-left,
/// so y is flipped in `viewRect`.
struct PreviewCanvas: View {
    let image: CGImage
    let snapshot: TrackingSnapshot?

    var body: some View {
        Canvas { context, size in
            let imageSize = CGSize(width: image.width, height: image.height)
            let fit = PreviewGeometry.fittedRect(content: imageSize, in: CGRect(origin: .zero, size: size))
            guard fit.width > 0, fit.height > 0 else { return }

            context.draw(Image(decorative: image, scale: 1), in: fit)
            guard let snapshot else { return }

            func viewRect(_ r: CGRect) -> CGRect {
                CGRect(x: fit.minX + r.minX * fit.width,
                       y: fit.minY + (1 - r.maxY) * fit.height,
                       width: r.width * fit.width,
                       height: r.height * fit.height)
            }

            if let zone = snapshot.selfViewZone {
                let path = Path(viewRect(zone))
                context.fill(path, with: .color(Color.blue.opacity(0.18)))
                context.stroke(path, with: .color(Color.blue.opacity(0.5)),
                               style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
            }

            context.stroke(Path(viewRect(snapshot.crop.cropRect)),
                           with: .color(Color.white.opacity(0.85)),
                           lineWidth: 1)

            // Draw the target last so it stays on top.
            let ordered = snapshot.candidates.filter { $0.verdict != .target }
                + snapshot.candidates.filter { $0.verdict == .target }
            for candidate in ordered {
                let style = BoxStyle(candidate.verdict)
                let rect = viewRect(candidate.box)
                let stroke = StrokeStyle(lineWidth: style.lineWidth,
                                         lineJoin: .round,
                                         dash: style.dashed ? [6, 4] : [])
                context.stroke(Path(roundedRect: rect, cornerRadius: 3), with: .color(style.color), style: stroke)
                drawLabel(style, above: rect, within: fit, in: context)
            }
        }
    }

    /// Small colored tag at the box's top-left corner (inside the box if there's no room above).
    private func drawLabel(_ style: BoxStyle, above rect: CGRect, within fit: CGRect, in context: GraphicsContext) {
        var text = context.resolve(Text(style.label).font(.system(size: 11, weight: .semibold)))
        text.shading = .color(style.textColor)
        let textSize = text.measure(in: CGSize(width: 300, height: 40))
        var tag = CGRect(x: rect.minX - style.lineWidth / 2,
                         y: rect.minY - textSize.height - 4,
                         width: textSize.width + 8,
                         height: textSize.height + 4)
        if tag.minY < fit.minY { tag.origin.y = rect.minY }
        if tag.maxX > fit.maxX { tag.origin.x = fit.maxX - tag.width }
        if tag.minX < fit.minX { tag.origin.x = fit.minX }
        context.fill(Path(roundedRect: tag, cornerRadius: 3), with: .color(style.color))
        context.draw(text, at: CGPoint(x: tag.minX + 4, y: tag.midY), anchor: .leading)
    }
}

/// How each tracker verdict is drawn.
private struct BoxStyle {
    let color: Color
    let textColor: Color
    let dashed: Bool
    let lineWidth: CGFloat
    let label: String

    init(_ verdict: FaceCandidate.Verdict) {
        switch verdict {
        case .target:
            color = .green; textColor = .black; dashed = false; lineWidth = 3; label = "Her"
        case .candidate:
            color = .yellow; textColor = .black; dashed = false; lineWidth = 1.5; label = "face"
        case .rejectedNotAFace:
            color = .red; textColor = .white; dashed = true; lineWidth = 1.5; label = "not a face"
        case .rejectedNoPerson:
            color = .red; textColor = .white; dashed = true; lineWidth = 1.5; label = "no person"
        case .rejectedNotHer:
            color = .red; textColor = .white; dashed = true; lineWidth = 1.5; label = "not her"
        case .rejectedSelfView:
            color = .blue; textColor = .white; dashed = true; lineWidth = 1.5; label = "you / ignored"
        }
    }
}

// MARK: - Mouse interaction

/// Transparent AppKit layer over the preview that turns clicks into normalized frame
/// coordinates (bottom-left origin, letterboxing removed) and shows the right-click menu.
struct PreviewInteractionLayer: NSViewRepresentable {
    let imageSize: CGSize
    let faceBoxes: [CGRect]
    let onSelect: (CGPoint) -> Void
    let onIgnore: (CGPoint) -> Void
    let onMiss: () -> Void

    func makeNSView(context: Context) -> PreviewInteractionView {
        PreviewInteractionView(frame: .zero)
    }

    func updateNSView(_ view: PreviewInteractionView, context: Context) {
        view.imageSize = imageSize
        view.faceBoxes = faceBoxes
        view.onSelect = onSelect
        view.onIgnore = onIgnore
        view.onMiss = onMiss
    }
}

/// Click: "This is her". Option-click: ignore. Right-click / control-click: menu.
/// Not flipped, so view coordinates already have the same bottom-left origin as the
/// normalized frame coordinates.
final class PreviewInteractionView: NSView {
    var imageSize: CGSize = .zero
    var faceBoxes: [CGRect] = [] {
        didSet {
            if faceBoxes != oldValue { window?.invalidateCursorRects(for: self) }
        }
    }
    var onSelect: ((CGPoint) -> Void)?
    var onIgnore: ((CGPoint) -> Void)?
    var onMiss: (() -> Void)?

    override var isFlipped: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private var fittedRect: CGRect {
        PreviewGeometry.fittedRect(content: imageSize, in: bounds)
    }

    /// Normalized bottom-left point for the event, or nil if it's outside the picture.
    private func normalizedPoint(for event: NSEvent) -> CGPoint? {
        let p = convert(event.locationInWindow, from: nil)
        let fit = fittedRect
        guard fit.width > 0, fit.height > 0, fit.contains(p) else { return nil }
        return CGPoint(x: (p.x - fit.minX) / fit.width, y: (p.y - fit.minY) / fit.height)
    }

    private func isOnFace(_ point: CGPoint) -> Bool {
        faceBoxes.contains { $0.insetBy(dx: -0.01, dy: -0.01).contains(point) }
    }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) {
            showMenu(for: event)
            return
        }
        guard let point = normalizedPoint(for: event) else { return }
        guard isOnFace(point) else {
            onMiss?()
            return
        }
        if event.modifierFlags.contains(.option) {
            onIgnore?(point)
        } else {
            onSelect?(point)
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        showMenu(for: event)
    }

    private func showMenu(for event: NSEvent) {
        let menu = NSMenu()
        menu.autoenablesItems = false
        if let point = normalizedPoint(for: event), isOnFace(point) {
            menu.addItem(ClosureMenuItem(title: "This is her") { [weak self] in self?.onSelect?(point) })
            menu.addItem(ClosureMenuItem(title: "Ignore this face (that's me)") { [weak self] in self?.onIgnore?(point) })
        } else {
            let hint = NSMenuItem(title: "Right-click on a face box", action: nil, keyEquivalent: "")
            hint.isEnabled = false
            menu.addItem(hint)
        }
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }

    override func resetCursorRects() {
        let fit = fittedRect
        guard fit.width > 0, fit.height > 0 else { return }
        for box in faceBoxes {
            let rect = CGRect(x: fit.minX + box.minX * fit.width,
                              y: fit.minY + box.minY * fit.height,
                              width: box.width * fit.width,
                              height: box.height * fit.height)
            addCursorRect(rect.intersection(bounds), cursor: .pointingHand)
        }
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        window?.invalidateCursorRects(for: self)
    }
}

/// Menu item that runs a closure (it is its own target; the menu keeps it alive).
private final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(title: String, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
        isEnabled = true
    }

    required init(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    @objc private func fire() {
        handler()
    }
}
