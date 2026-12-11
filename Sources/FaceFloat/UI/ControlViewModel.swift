import AppKit
import Combine
import SwiftUI

/// State and actions for the control window's sidebar.
///
/// Settings are mirrored in `@Published` properties: the controls write through to
/// `Settings.shared` on change, and the mirror reloads on `Settings.didChangeNotification`
/// (the floating head changes settings too, e.g. scroll-to-resize).
/// Status comes from `Coordinator.statusDidChangeNotification`; head visibility and the
/// enrollment counts are polled every 0.5 s while the window is open (the hotkey can
/// toggle the head at any time).
///
/// Main-thread only.
final class ControlViewModel: ObservableObject {

    // MARK: Live state

    @Published private(set) var status: CaptureStatus = .stopped
    @Published private(set) var isRunning = false
    @Published private(set) var isHeadVisible = false
    /// Samples of her face, or nil before the tracker has analyzed a frame.
    @Published private(set) var identitySamples: Int?
    /// "Ignore this face" samples, or nil before the tracker has analyzed a frame.
    @Published private(set) var ignoredSamples: Int?

    // MARK: Settings mirror

    @Published var strictness: Double = 0.6 { didSet { write { $0.strictness = self.strictness } } }
    @Published var selfViewZone: SelfViewZone = .auto { didSet { write { $0.selfViewZone = self.selfViewZone } } }
    @Published var smoothing: Double = 0.25 { didSet { write { $0.smoothing = self.smoothing } } }
    @Published var headPadding: Double = 2.2 { didSet { write { $0.headPadding = self.headPadding } } }
    @Published var overlayDiameter: Double = 220 { didSet { write { $0.overlayDiameter = self.overlayDiameter } } }
    @Published var cutoutEnabled = true { didSet { write { $0.cutoutEnabled = self.cutoutEnabled } } }
    @Published var cutoutOutline = false { didSet { write { $0.cutoutOutline = self.cutoutOutline } } }
    @Published var shape: OverlayShape = .circle { didSet { write { $0.shape = self.shape } } }
    @Published var hoverOpacity: Double = 0.35 { didSet { write { $0.hoverOpacity = self.hoverOpacity } } }
    @Published var clickThrough = false { didSet { write { $0.clickThrough = self.clickThrough } } }
    @Published var showWindowAtLaunch = true { didSet { write { $0.showControlWindowAtLaunch = self.showWindowAtLaunch } } }

    private let coordinator: Coordinator
    private let head: FloatingHeadController
    private var isLoading = false
    private var observers: [NSObjectProtocol] = []
    private var pollTimer: Timer?

    static let screenRecordingSettingsURL =
        URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")

    init(coordinator: Coordinator, head: FloatingHeadController) {
        self.coordinator = coordinator
        self.head = head
        reloadSettings()
        refreshStatus()
        refreshLiveState()

        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: Settings.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.reloadSettings()
        })
        observers.append(center.addObserver(forName: Coordinator.statusDidChangeNotification, object: coordinator, queue: .main) { [weak self] _ in
            self?.refreshStatus()
        })
    }

    deinit {
        pollTimer?.invalidate()
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
    }

    // MARK: Refreshing

    /// Polls head visibility and enrollment counts every 0.5 s while `enabled`.
    func setLiveUpdates(_ enabled: Bool) {
        pollTimer?.invalidate()
        pollTimer = nil
        guard enabled else { return }
        refreshStatus()
        refreshLiveState()
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            self?.refreshLiveState()
        }
        // .common so it keeps firing while a slider is being dragged.
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer
    }

    private func refreshStatus() {
        let newStatus = coordinator.status
        if status != newStatus { status = newStatus }
        let running = coordinator.isRunning
        if isRunning != running { isRunning = running }
    }

    private func refreshLiveState() {
        let visible = head.isVisible
        if isHeadVisible != visible { isHeadVisible = visible }
        let running = coordinator.isRunning
        if isRunning != running { isRunning = running }
        let snapshot = coordinator.latestSnapshot
        let samples = snapshot?.identitySamples
        let ignored = snapshot?.ignoredSamples
        if identitySamples != samples { identitySamples = samples }
        if ignoredSamples != ignored { ignoredSamples = ignored }
    }

    private func reloadSettings() {
        let s = Settings.shared
        isLoading = true
        defer { isLoading = false }
        sync(\.strictness, s.strictness)
        sync(\.selfViewZone, s.selfViewZone)
        sync(\.smoothing, s.smoothing)
        sync(\.headPadding, s.headPadding)
        sync(\.overlayDiameter, s.overlayDiameter)
        sync(\.cutoutEnabled, s.cutoutEnabled)
        sync(\.cutoutOutline, s.cutoutOutline)
        sync(\.shape, s.shape)
        sync(\.hoverOpacity, s.hoverOpacity)
        sync(\.clickThrough, s.clickThrough)
        sync(\.showWindowAtLaunch, s.showControlWindowAtLaunch)
    }

    /// Assigns only real changes, so SwiftUI isn't invalidated for nothing.
    private func sync<T: Equatable>(_ keyPath: ReferenceWritableKeyPath<ControlViewModel, T>, _ value: T) {
        if self[keyPath: keyPath] != value { self[keyPath: keyPath] = value }
    }

    /// Writes a control change to Settings (skipped while mirroring Settings into the model).
    private func write(_ apply: (Settings) -> Void) {
        guard !isLoading else { return }
        apply(Settings.shared)
    }

    // MARK: Actions

    func toggleRunning() {
        if coordinator.isRunning {
            coordinator.stop()
        } else {
            coordinator.start()
        }
        refreshStatus()
    }

    func setHeadVisible(_ visible: Bool) {
        head.setVisible(visible)
        refreshLiveState()
    }

    func forgetHerFace() {
        coordinator.clearIdentity()
        refreshLiveState()
    }

    func openScreenRecordingSettings() {
        guard let url = Self.screenRecordingSettingsURL else { return }
        NSWorkspace.shared.open(url)
    }

    // MARK: Status presentation

    var statusTitle: String {
        switch status {
        case .capturing(let windowTitle):
            return "Following \(windowTitle.isEmpty ? "FaceTime" : windowTitle)"
        case .searching:
            return "Waiting for FaceTime"
        case .permissionDenied:
            return "Screen Recording permission needed"
        case .stopped:
            return "Paused"
        case .error(let message):
            return "Error: \(message)"
        }
    }

    /// Longer explanation for the preview placeholder.
    var statusDetail: String {
        switch status {
        case .capturing:
            return "Waiting for the first frame…"
        case .searching:
            return "Start or join a FaceTime call. Keep the FaceTime window open (not minimized); it can be behind other windows."
        case .permissionDenied:
            return "Turn on FaceFloat in System Settings › Privacy & Security › Screen Recording, then quit and reopen FaceFloat."
        case .stopped:
            return "Tracking is paused. Press Start to follow the call again."
        case .error:
            return "Something went wrong while capturing. Try Pause and Start again."
        }
    }

    var statusSymbol: String {
        switch status {
        case .capturing: return "video.fill"
        case .searching: return "hourglass"
        case .permissionDenied: return "lock.shield"
        case .stopped: return "pause.circle"
        case .error: return "exclamationmark.triangle"
        }
    }

    var statusColor: Color {
        switch status {
        case .capturing: return .green
        case .searching: return .orange
        case .permissionDenied, .error: return .red
        case .stopped: return .gray
        }
    }

    var needsPermission: Bool {
        status == .permissionDenied
    }
}
