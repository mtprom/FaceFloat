import Combine
import CoreGraphics
import CoreImage
import CoreVideo
import Foundation

/// Live preview state for the control window: the latest captured frame (downscaled to a
/// CGImage) and what the tracker saw in it. Published on the main thread at up to ~12 fps.
///
/// Kept separate from `ControlViewModel` so the frequent frame updates only redraw the
/// preview, not the sidebar.
final class PreviewModel: ObservableObject {
    @Published private(set) var image: CGImage?
    @Published private(set) var snapshot: TrackingSnapshot?
    /// Short confirmation shown over the preview after a click ("Locked on…").
    @Published private(set) var feedback: String?

    private let coordinator: Coordinator
    private let renderer = PreviewRenderer()

    /// Main-thread state.
    private var isActive = false
    private var generation = 0
    /// After capture stopped, frames still in flight must not bring back a stale picture.
    private var suppressUntilCapturing = false
    private var feedbackReset: DispatchWorkItem?
    private var statusObserver: NSObjectProtocol?

    init(coordinator: Coordinator) {
        self.coordinator = coordinator
        statusObserver = NotificationCenter.default.addObserver(
            forName: Coordinator.statusDidChangeNotification,
            object: coordinator,
            queue: .main
        ) { [weak self] _ in
            self?.statusChanged()
        }
    }

    deinit {
        if let statusObserver { NotificationCenter.default.removeObserver(statusObserver) }
        feedbackReset?.cancel()
    }

    // MARK: Feed (main thread)

    /// Starts accepting frames and returns the handler to install as
    /// `Coordinator.previewHandler`. The handler is called on the capture queue; it only
    /// hands the buffer to the renderer (which drops frames while busy) and returns.
    func activate() -> (CVPixelBuffer, TrackingSnapshot) -> Void {
        isActive = true
        generation += 1
        let token = generation
        let renderer = self.renderer
        return { [weak self] pixelBuffer, snapshot in
            renderer.render(pixelBuffer) { image in
                guard let image else { return }
                DispatchQueue.main.async {
                    guard let self = self else { return }
                    self.publish(image, snapshot, token: token)
                }
            }
        }
    }

    /// Stops accepting frames (frames already being converted are dropped).
    func deactivate() {
        isActive = false
        generation += 1
    }

    /// Removes the picture so the placeholder shows.
    func clear() {
        if image != nil { image = nil }
        if snapshot != nil { snapshot = nil }
    }

    private func publish(_ image: CGImage, _ snapshot: TrackingSnapshot, token: Int) {
        guard isActive, token == generation else { return }
        if suppressUntilCapturing {
            guard case .capturing = coordinator.status else { return }
            suppressUntilCapturing = false
        }
        self.image = image
        self.snapshot = snapshot
    }

    private func statusChanged() {
        if case .capturing = coordinator.status {
            suppressUntilCapturing = false
        } else {
            suppressUntilCapturing = true
            clear()
        }
    }

    // MARK: Interaction (main thread)

    /// The face candidate whose box contains `point` (normalized, bottom-left origin);
    /// the smallest one if boxes overlap.
    func face(at point: CGPoint) -> FaceCandidate? {
        PreviewGeometry.face(at: point, in: snapshot?.candidates ?? [])
    }

    /// "This is her".
    func selectTarget(at point: CGPoint) {
        coordinator.selectTarget(at: point)
        showFeedback("Locked on — learning her face")
    }

    /// "Ignore this face (that's me)".
    func ignoreFace(at point: CGPoint) {
        coordinator.ignoreFace(at: point)
        showFeedback("Ignoring that face")
    }

    /// A click that didn't land on any face box.
    func reportMiss() {
        showFeedback("Click directly on a face box")
    }

    private func showFeedback(_ text: String) {
        feedbackReset?.cancel()
        feedback = text
        let reset = DispatchWorkItem { [weak self] in self?.feedback = nil }
        feedbackReset = reset
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8, execute: reset)
    }
}

// MARK: - Frame conversion

/// Converts captured frames to small CGImages on its own queue, reusing one CIContext.
/// Thread-safe: `render` may be called from any thread. Drops frames while busy.
final class PreviewRenderer {
    /// Frames are downscaled to at most this width before conversion.
    static let maxWidth: CGFloat = 640

    private let queue = DispatchQueue(label: "FaceFloat.preview.render", qos: .userInitiated)
    private let context = CIContext(options: [.cacheIntermediates: false])
    private let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    private let lock = NSLock()
    private var busy = false

    /// Converts `pixelBuffer` on the render queue and calls `completion` there.
    /// Does nothing (completion not called) if the previous frame is still converting.
    func render(_ pixelBuffer: CVPixelBuffer, completion: @escaping (CGImage?) -> Void) {
        lock.lock()
        if busy {
            lock.unlock()
            return
        }
        busy = true
        lock.unlock()

        queue.async { [self] in
            let image = autoreleasepool { makeImage(pixelBuffer) }
            lock.lock()
            busy = false
            lock.unlock()
            completion(image)
        }
    }

    private func makeImage(_ pixelBuffer: CVPixelBuffer) -> CGImage? {
        var image = CIImage(cvPixelBuffer: pixelBuffer)
        let extent = image.extent
        guard extent.width >= 2, extent.height >= 2 else { return nil }

        // Move to (0,0) and scale down so the conversion stays cheap.
        image = image.transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
        let scale = min(1, Self.maxWidth / extent.width)
        if scale < 1 {
            image = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        }
        let output = CGRect(x: 0, y: 0,
                            width: max(1, (extent.width * scale).rounded(.down)),
                            height: max(1, (extent.height * scale).rounded(.down)))
        return context.createCGImage(image, from: output, format: .RGBA8, colorSpace: colorSpace)
    }
}

// MARK: - Geometry

/// Shared math for drawing and hit-testing the preview, so both agree exactly.
enum PreviewGeometry {
    /// The aspect-fit rectangle of `content` centered in `bounds` (letterboxed).
    static func fittedRect(content: CGSize, in bounds: CGRect) -> CGRect {
        guard content.width > 0, content.height > 0, bounds.width > 0, bounds.height > 0 else {
            return .zero
        }
        let scale = min(bounds.width / content.width, bounds.height / content.height)
        let size = CGSize(width: content.width * scale, height: content.height * scale)
        return CGRect(x: bounds.midX - size.width / 2,
                      y: bounds.midY - size.height / 2,
                      width: size.width,
                      height: size.height)
    }

    /// Smallest candidate whose box (slightly enlarged) contains `point`.
    /// Both are normalized with a bottom-left origin.
    static func face(at point: CGPoint, in candidates: [FaceCandidate]) -> FaceCandidate? {
        candidates
            .filter { $0.box.insetBy(dx: -0.01, dy: -0.01).contains(point) }
            .min { $0.box.width * $0.box.height < $1.box.width * $1.box.height }
    }
}
