import CoreVideo
import Foundation

/// Wires capture -> face tracking -> overlay, and feeds the control window's live preview.
final class Coordinator {
    private let source: FrameSource
    private let tracker: FaceTracking
    private weak var display: HeadDisplay?

    private let lock = NSLock()
    private var _isRunning = false
    private var _previewHandler: ((CVPixelBuffer, TrackingSnapshot) -> Void)?
    private var lastPreviewTime: TimeInterval = 0
    private static let previewInterval: TimeInterval = 1.0 / 12   // preview at ~12 fps

    var isRunning: Bool {
        lock.lock(); defer { lock.unlock() }
        return _isRunning
    }

    /// Called on the main queue whenever capture status changes.
    var onStatusChange: ((CaptureStatus) -> Void)?
    private(set) var status: CaptureStatus = .stopped

    /// Set while the control window's preview is visible; nil otherwise (saves CPU).
    /// Called on the capture queue at ~12 fps with the full captured frame and what the
    /// tracker saw in it. The handler must not hold on to the pixel buffer for long.
    var previewHandler: ((CVPixelBuffer, TrackingSnapshot) -> Void)? {
        get { lock.lock(); defer { lock.unlock() }; return _previewHandler }
        set { lock.lock(); _previewHandler = newValue; lock.unlock() }
    }

    init(display: HeadDisplay,
         source: FrameSource = WindowCapture(),
         tracker: FaceTracking = FaceTracker()) {
        self.display = display
        self.source = source
        self.tracker = tracker

        source.onFrame = { [weak self] pixelBuffer in
            guard let self, self.isRunning else { return }
            let result = self.tracker.process(pixelBuffer)
            self.display?.show(pixelBuffer: pixelBuffer, crop: result)
            self.feedPreview(pixelBuffer)
        }

        source.onStatus = { [weak self] status in
            DispatchQueue.main.async { self?.handle(status) }
        }
    }

    // MARK: Identity passthrough (thread-safe; called from the UI)

    /// "This is her": point is normalized with a bottom-left origin in the captured frame.
    func selectTarget(at point: CGPoint) { tracker.selectTarget(at: point) }
    /// "Ignore this face" (e.g. your own self-view).
    func ignoreFace(at point: CGPoint) { tracker.ignoreFace(at: point) }
    func clearIdentity() { tracker.clearIdentity() }
    var latestSnapshot: TrackingSnapshot? { tracker.latestSnapshot }

    // MARK: Start / stop

    func start() {
        lock.lock()
        guard !_isRunning else { lock.unlock(); return }
        _isRunning = true
        lock.unlock()

        tracker.reset()
        handle(.searching)
        let source = self.source
        Task { [weak self] in
            do {
                try await source.start()
            } catch {
                let message = error.localizedDescription
                DispatchQueue.main.async { self?.handle(.error(message)) }
            }
        }
    }

    func stop() {
        lock.lock()
        _isRunning = false
        lock.unlock()

        let source = self.source
        Task { await source.stop() }
        handle(.stopped)
    }

    // MARK: Private

    private func feedPreview(_ pixelBuffer: CVPixelBuffer) {
        let now = ProcessInfo.processInfo.systemUptime
        lock.lock()
        guard let handler = _previewHandler, now - lastPreviewTime >= Self.previewInterval else {
            lock.unlock(); return
        }
        lastPreviewTime = now
        lock.unlock()
        if let snapshot = tracker.latestSnapshot {
            handler(pixelBuffer, snapshot)
        }
    }

    private func handle(_ newStatus: CaptureStatus) {
        status = newStatus
        switch newStatus {
        case .searching:
            tracker.reset()
            display?.showPlaceholder("Waiting for FaceTime…")
        case .permissionDenied:
            display?.showPlaceholder("Allow Screen Recording in System Settings")
        case .stopped:
            display?.showPlaceholder("Paused")
        case .error(let message):
            display?.showPlaceholder(message)
        case .capturing:
            break
        }
        onStatusChange?(newStatus)
        NotificationCenter.default.post(name: Coordinator.statusDidChangeNotification, object: self)
    }

    /// Posted on the main queue after every status change (for the control window).
    static let statusDidChangeNotification = Notification.Name("FaceFloatStatusDidChange")
}
