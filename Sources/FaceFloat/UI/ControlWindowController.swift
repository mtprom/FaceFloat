import AppKit
import SwiftUI

/// The app's main window: live preview on the left, settings sidebar on the right.
///
/// Activation policy: FaceFloat normally runs as an `.accessory` app (no Dock icon), which
/// the floating head needs to appear over other apps' fullscreen Spaces. While this window
/// is open the app switches to `.regular` (Dock icon, app menu, ⌘-Tab) and back to
/// `.accessory` when the window closes.
///
/// The preview feed (`Coordinator.previewHandler`) is installed only while the window is
/// actually visible on screen: not when closed, minimized or fully covered.
///
/// Main-thread only.
final class ControlWindowController: NSWindowController, NSWindowDelegate {
    private let coordinator: Coordinator
    private let model: ControlViewModel
    private let preview: PreviewModel
    private var previewFeedOn = false

    private static let autosaveName = "FaceFloatControlWindow"
    private static let defaultSize = NSSize(width: 860, height: 560)
    private static let minimumSize = NSSize(width: 760, height: 480)

    init(coordinator: Coordinator, head: FloatingHeadController) {
        self.coordinator = coordinator
        self.model = ControlViewModel(coordinator: coordinator, head: head)
        self.preview = PreviewModel(coordinator: coordinator)

        let window = NSWindow(contentRect: NSRect(origin: .zero, size: Self.defaultSize),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered,
                              defer: true)
        window.title = "FaceFloat"
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.contentMinSize = Self.minimumSize

        let hosting = NSHostingController(rootView: ControlRootView(model: model, preview: preview))
        // Let SwiftUI set only the minimum size; the user controls the rest.
        hosting.sizingOptions = [.minSize]
        window.contentViewController = hosting
        // Assigning the content view controller can resize the window to the view's size.
        window.setContentSize(Self.defaultSize)

        super.init(window: window)
        window.delegate = self

        window.center()
        window.setFrameAutosaveName(Self.autosaveName)
        _ = window.setFrameUsingName(Self.autosaveName)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    // MARK: Showing

    /// Shows the window (restoring it if minimized), makes the app a regular Dock app and
    /// brings it to the front.
    func show() {
        guard let window else { return }
        enterRegularMode()
        if window.isMiniaturized { window.deminiaturize(nil) }
        showWindow(nil)
        window.makeKeyAndOrderFront(nil)
        activateApp()
        model.setLiveUpdates(true)
        updatePreviewFeed()
        // Occlusion state is updated asynchronously after ordering front; check again.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            self?.updatePreviewFeed()
        }
    }

    var isWindowOpen: Bool {
        guard let window else { return false }
        return window.isVisible || window.isMiniaturized
    }

    // MARK: Activation policy

    private func enterRegularMode() {
        guard NSApp.activationPolicy() != .regular else { return }
        NSApp.setActivationPolicy(.regular)
    }

    private func activateApp() {
        NSApp.activate(ignoringOtherApps: true)
        // Right after leaving .accessory the first activation is sometimes ignored
        // (menu bar not switched); retry once on the next run loop pass.
        DispatchQueue.main.async {
            if !NSApp.isActive { NSApp.activate(ignoringOtherApps: true) }
        }
    }

    private func leaveRegularMode() {
        guard !isWindowOpen, NSApp.activationPolicy() != .accessory else { return }
        NSApp.setActivationPolicy(.accessory)
    }

    // MARK: Preview feed

    private func updatePreviewFeed() {
        guard let window else { return }
        let onScreen = window.isVisible
            && !window.isMiniaturized
            && window.occlusionState.contains(.visible)
        setPreviewFeed(onScreen)
    }

    private func setPreviewFeed(_ on: Bool) {
        guard on != previewFeedOn else { return }
        previewFeedOn = on
        if on {
            coordinator.previewHandler = preview.activate()
        } else {
            coordinator.previewHandler = nil
            preview.deactivate()
        }
    }

    // MARK: NSWindowDelegate

    func windowWillClose(_ notification: Notification) {
        setPreviewFeed(false)
        preview.clear()
        model.setLiveUpdates(false)
        // The window is still visible during this callback; switch once it's gone.
        DispatchQueue.main.async { [weak self] in
            self?.leaveRegularMode()
        }
    }

    func windowDidMiniaturize(_ notification: Notification) {
        setPreviewFeed(false)
    }

    func windowDidDeminiaturize(_ notification: Notification) {
        updatePreviewFeed()
    }

    func windowDidChangeOcclusionState(_ notification: Notification) {
        updatePreviewFeed()
    }
}

// MARK: - Root view

/// Preview on the left (flexible), sidebar on the right (fixed width).
struct ControlRootView: View {
    @ObservedObject var model: ControlViewModel
    let preview: PreviewModel

    var body: some View {
        HStack(spacing: 0) {
            PreviewPane(preview: preview,
                        statusTitle: model.statusTitle,
                        statusDetail: model.statusDetail,
                        statusSymbol: model.statusSymbol,
                        needsPermission: model.needsPermission,
                        openPermissionSettings: { model.openScreenRecordingSettings() })
                .padding(16)
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider()

            ControlSidebar(model: model)
                .frame(width: 300)
                .frame(maxHeight: .infinity)
        }
        .frame(minWidth: 760, minHeight: 480)
    }
}
