import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation
import ScreenCaptureKit

/// Finds the largest window of a target app (FaceTime by default) and streams it with
/// ScreenCaptureKit. A watchdog loop keeps the stream pointed at the right window: it
/// rebuilds after errors, window changes (new call) and stalls, and waits for permission.
final class WindowCapture: NSObject, FrameSource {
    // MARK: Lock-protected state (touched from the sample queue, delegate and control task)

    private let lock = NSLock()
    private var _onFrame: ((CVPixelBuffer) -> Void)?
    private var _onStatus: ((CaptureStatus) -> Void)?
    private var lastStatus: CaptureStatus = .stopped
    private var isRunning = false
    private var controlTask: Task<Void, Never>?
    private var currentStream: SCStream?
    private var streamFailed = false
    private var lastFrameTime: TimeInterval = 0
    /// True once the current stream has delivered at least one real frame.
    private var gotFrameSinceRebuild = false

    // MARK: Control-task-only state (only the watchdog task, or stop() after awaiting it, touches these)

    private var currentWindowID: CGWindowID?
    private var currentSize = (width: 0, height: 0)
    private var lastStallRebuild: TimeInterval = 0
    private var didRequestPermission = false
    /// The window that last actually delivered video. We stick with it even when it goes
    /// off screen (e.g. behind a fullscreen movie on another Space).
    private var lastGoodWindowID: CGWindowID?
    /// Windows that produced no frames at all (FaceTime keeps hidden leftover windows around).
    /// Skipped for a while so we try the next candidate. Value = when it was marked.
    private var deadWindows: [CGWindowID: TimeInterval] = [:]
    private static let deadWindowRetry: TimeInterval = 60

    private let sampleQueue = DispatchQueue(label: "FaceFloat.WindowCapture.samples", qos: .userInteractive)

    private static let pollInterval: UInt64 = 2_000_000_000 // ns
    private static let stallTimeout: TimeInterval = 5
    private static let maxPixelSide: CGFloat = 1920

    var onFrame: ((CVPixelBuffer) -> Void)? {
        get { locked { _onFrame } }
        set { locked { _onFrame = newValue } }
    }

    var onStatus: ((CaptureStatus) -> Void)? {
        get { locked { _onStatus } }
        set { locked { _onStatus = newValue } }
    }

    override init() {
        super.init()
    }

    // MARK: FrameSource

    func start() async throws {
        locked {
            guard !isRunning else { return }
            isRunning = true
            // Chain after any previous (cancelled) loop so two loops never touch the stream at once.
            let previous = controlTask
            controlTask = Task { [weak self] in
                await previous?.value
                await self?.runLoop()
            }
        }
    }

    func stop() async {
        let task: Task<Void, Never>? = locked {
            isRunning = false
            return controlTask
        }
        task?.cancel()
        await task?.value // the loop tears the stream down on its way out
        if !locked({ isRunning }) { setStatus(.stopped) }
    }

    // MARK: Watchdog

    private func runLoop() async {
        while !Task.isCancelled {
            await tick()
            try? await Task.sleep(nanoseconds: Self.pollInterval)
        }
        await teardown()
    }

    private func tick() async {
        // Note: macOS often keeps reporting "denied" until the app is relaunched after granting.
        guard CGPreflightScreenCaptureAccess() else {
            if !didRequestPermission {
                didRequestPermission = true
                _ = CGRequestScreenCaptureAccess()
            }
            await teardown()
            setStatus(.permissionDenied)
            return
        }

        let content: SCShareableContent
        do {
            // Include off-screen windows: a FaceTime window on another Space (behind a
            // fullscreen movie) is "off screen" but can still be captured.
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        } catch {
            if Self.isPermissionError(error) {
                await teardown()
                setStatus(.permissionDenied)
            } else if locked({ currentStream }) == nil {
                setStatus(.error("Can't list windows: \(error.localizedDescription)"))
            }
            return
        }
        guard !Task.isCancelled else { return }

        let now = Self.now()
        deadWindows = deadWindows.filter { now - $0.value < Self.deadWindowRetry }
        let (gotFrames, lastFrameSoFar) = locked { (gotFrameSinceRebuild, lastFrameTime) }
        if gotFrames, now - lastFrameSoFar < Self.stallTimeout, let id = currentWindowID {
            lastGoodWindowID = id
        }

        guard let window = Self.bestWindow(in: content.windows,
                                           preferring: lastGoodWindowID,
                                           excluding: Set(deadWindows.keys)) else {
            await teardown()
            setStatus(.searching)
            return
        }

        let (hasStream, failed, lastFrame) = locked { (currentStream != nil, streamFailed, lastFrameTime) }
        if !hasStream || failed || window.windowID != currentWindowID {
            await rebuild(for: window)
            return
        }

        if now - lastFrame > Self.stallTimeout {
            if !gotFrames && window.windowID != lastGoodWindowID {
                // This window never sent a single frame: probably one of FaceTime's hidden
                // leftover windows. Skip it and try the next candidate on the next tick.
                deadWindows[window.windowID] = now
                await teardown()
                setStatus(.searching)
                return
            }
            if !window.isOnScreen {
                // Most likely minimized: minimized windows produce no frames. Keep the stream;
                // frames resume when the window is restored.
                setStatus(.searching)
                return
            }
            // Visible but silent. A static window legitimately sends no new frames, so only
            // restart occasionally in case the stream is wedged.
            if now - lastStallRebuild > 30 {
                lastStallRebuild = now
                await rebuild(for: window)
                return
            }
        }

        await resizeIfNeeded(for: window)
        setStatus(.capturing(windowTitle: Self.title(of: window)))
    }

    // MARK: Stream management

    private func rebuild(for window: SCWindow) async {
        await teardown()
        guard !Task.isCancelled else { return }
        do {
            // A desktop-independent single-window filter captures only this window's own
            // pixels, so our floating overlay (or anything else on top of it) never appears.
            let filter = SCContentFilter(desktopIndependentWindow: window)
            let config = Self.makeConfiguration(for: window)
            let stream = SCStream(filter: filter, configuration: config, delegate: self)
            try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: sampleQueue)
            locked {
                currentStream = stream
                streamFailed = false
                gotFrameSinceRebuild = false
                lastFrameTime = Self.now() // stall timer starts now
            }
            currentWindowID = window.windowID
            currentSize = (config.width, config.height)
            try await stream.startCapture()
            setStatus(.capturing(windowTitle: Self.title(of: window)))
        } catch {
            await teardown()
            setStatus(Self.isPermissionError(error)
                      ? .permissionDenied
                      : .error("Capture failed: \(error.localizedDescription)"))
        }
    }

    private func resizeIfNeeded(for window: SCWindow) async {
        let config = Self.makeConfiguration(for: window)
        guard let stream = locked({ currentStream }) else { return }
        func changed(_ new: Int, _ old: Int) -> Bool { abs(new - old) > max(16, old / 20) }
        guard changed(config.width, currentSize.width) || changed(config.height, currentSize.height) else { return }
        do {
            try await stream.updateConfiguration(config)
            currentSize = (config.width, config.height)
        } catch {
            await rebuild(for: window)
        }
    }

    private func teardown() async {
        let stream: SCStream? = locked {
            let s = currentStream
            currentStream = nil
            streamFailed = false
            return s
        }
        currentWindowID = nil
        currentSize = (0, 0)
        guard let stream else { return }
        try? stream.removeStreamOutput(self, type: .screen)
        try? await stream.stopCapture() // throws if it already stopped; that's fine
    }

    // MARK: Helpers

    /// Picks the window to capture:
    /// 1. the window that last delivered video, if it still exists (even off screen);
    /// 2. otherwise the largest on-screen window of the target app;
    /// 3. otherwise the largest off-screen one (e.g. call window already behind a fullscreen movie).
    /// Windows in `excluding` (sent no frames recently) are skipped.
    private static func bestWindow(in windows: [SCWindow],
                                   preferring preferred: CGWindowID?,
                                   excluding dead: Set<CGWindowID>) -> SCWindow? {
        let targets = Set(Settings.shared.targetBundleIDs)
        let candidates = windows.filter { w in
            guard let bundleID = w.owningApplication?.bundleIdentifier, targets.contains(bundleID) else { return false }
            return w.windowLayer == 0 && w.frame.width >= 200 && w.frame.height >= 150
                && !dead.contains(w.windowID)
        }
        if let preferred, let w = candidates.first(where: { $0.windowID == preferred }) {
            return w
        }
        func area(_ w: SCWindow) -> CGFloat { w.frame.width * w.frame.height }
        let onScreen = candidates.filter { $0.isOnScreen }
        return (onScreen.isEmpty ? candidates : onScreen).max { area($0) < area($1) }
    }

    private static func title(of window: SCWindow) -> String {
        if let t = window.title, !t.isEmpty { return t }
        return window.owningApplication?.applicationName ?? "FaceTime"
    }

    private static func makeConfiguration(for window: SCWindow) -> SCStreamConfiguration {
        let scale = backingScale(for: window.frame)
        var width = window.frame.width * scale
        var height = window.frame.height * scale
        let longest = max(width, height)
        if longest > maxPixelSide {
            let k = maxPixelSide / longest
            width *= k
            height *= k
        }
        let config = SCStreamConfiguration()
        config.width = max(2, Int(width.rounded()))
        config.height = max(2, Int(height.rounded()))
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.minimumFrameInterval = CMTime(value: 1, timescale: 30)
        config.showsCursor = false
        config.queueDepth = 4
        config.capturesAudio = false
        // Between our resize checks the window may change size; scale it into the buffer.
        config.scalesToFit = true
        if #available(macOS 14.0, *) {
            config.preservesAspectRatio = true
            config.ignoreShadowsSingleWindow = true
        }
        return config
    }

    /// Pixel/point ratio of the display that contains most of `frame` (global CG coordinates,
    /// same space as SCWindow.frame). Uses CoreGraphics so it is safe off the main thread.
    private static func backingScale(for frame: CGRect) -> CGFloat {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        guard CGGetDisplaysWithRect(frame, UInt32(ids.count), &ids, &count) == .success, count > 0 else { return 2.0 }
        func overlap(_ id: CGDirectDisplayID) -> CGFloat {
            let r = CGDisplayBounds(id).intersection(frame)
            return r.isNull ? 0 : r.width * r.height
        }
        guard let display = ids.prefix(Int(count)).max(by: { overlap($0) < overlap($1) }),
              let mode = CGDisplayCopyDisplayMode(display), mode.width > 0 else { return 2.0 }
        let scale = CGFloat(mode.pixelWidth) / CGFloat(mode.width)
        return scale >= 1 ? scale : 2.0
    }

    private static func isPermissionError(_ error: Error) -> Bool {
        if let scError = error as? SCStreamError, scError.code == .userDeclined { return true }
        let ns = error as NSError
        return ns.domain == SCStreamErrorDomain && ns.code == SCStreamError.Code.userDeclined.rawValue
    }

    private static func now() -> TimeInterval { ProcessInfo.processInfo.systemUptime }

    private func setStatus(_ status: CaptureStatus) {
        let callback: ((CaptureStatus) -> Void)? = locked {
            guard status != lastStatus else { return nil }
            lastStatus = status
            return _onStatus
        }
        callback?(status)
    }

    @discardableResult
    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
}

// MARK: - SCStreamOutput / SCStreamDelegate

extension WindowCapture: SCStreamOutput, SCStreamDelegate {
    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sampleBuffer.isValid else { return }
        // Only .complete frames carry new pixels; .idle/.blank/etc. are skipped.
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]],
              let rawStatus = attachments.first?[.status] as? Int,
              SCFrameStatus(rawValue: rawStatus) == .complete,
              let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

        let handler: ((CVPixelBuffer) -> Void)? = locked {
            guard currentStream === stream else { return nil } // late frame from an old stream
            lastFrameTime = Self.now()
            gotFrameSinceRebuild = true
            return _onFrame
        }
        handler?(pixelBuffer)
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        // Window closed, display change, permission revoked... The watchdog rebuilds on its next tick.
        locked {
            if currentStream === stream { streamFailed = true }
        }
    }
}
