import AppKit

/// Menu-bar icon and menu. "Open FaceFloat…" at the top shows the control window.
/// The same menu (built by `makeMenu()`) is also used as the
/// floating head's right-click menu.
/// Main-thread only.
final class StatusMenuController: NSObject, NSMenuDelegate {
    private let coordinator: Coordinator
    private let head: FloatingHeadController
    /// Shows the control window ("Open FaceFloat…").
    private let openControlWindow: () -> Void
    private let statusItem: NSStatusItem
    private let statusMenu = NSMenu()
    private var status: CaptureStatus
    /// Status line of the menu-bar menu, updated live if the menu is open when status changes.
    private weak var liveStatusLine: NSMenuItem?

    private static let sizePresets: [(title: String, value: Double)] = [
        ("Small", 150), ("Medium", 220), ("Large", 320), ("X-Large", 440),
    ]
    private static let framingPresets: [(title: String, value: Double)] = [
        ("Tight face", 1.6), ("Head", 2.2), ("Head & shoulders", 3.0),
    ]
    private static let shapeOptions: [(title: String, shape: OverlayShape)] = [
        ("Circle", .circle), ("Rounded square", .roundedSquare),
    ]
    private static let screenRecordingSettingsURL =
        URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")

    init(coordinator: Coordinator, head: FloatingHeadController, openControlWindow: @escaping () -> Void) {
        self.coordinator = coordinator
        self.head = head
        self.openControlWindow = openControlWindow
        self.status = coordinator.status
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()

        statusMenu.delegate = self
        statusMenu.autoenablesItems = false
        populate(statusMenu, isStatusMenu: true)
        statusItem.menu = statusMenu
        updateButton()
    }

    // MARK: Public

    /// A fresh, fully populated copy of the menu (used for the overlay's context menu).
    func makeMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        populate(menu, isStatusMenu: false)
        return menu
    }

    func update(status: CaptureStatus) {
        self.status = status
        updateButton()
        liveStatusLine?.title = Self.describe(status)
    }

    // MARK: NSMenuDelegate

    /// Rebuild right before the menu opens so titles and checkmarks are current
    /// (size and position change from gestures on the overlay, not only from this menu).
    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === statusMenu else { return }
        populate(menu, isStatusMenu: true)
    }

    // MARK: Building

    private func populate(_ menu: NSMenu, isStatusMenu: Bool) {
        let settings = Settings.shared
        menu.removeAllItems()

        menu.addItem(actionItem("Open FaceFloat…", #selector(openWindow)))
        menu.addItem(.separator())

        let statusLine = NSMenuItem(title: Self.describe(status), action: nil, keyEquivalent: "")
        statusLine.isEnabled = false
        menu.addItem(statusLine)
        if isStatusMenu { liveStatusLine = statusLine }

        menu.addItem(.separator())

        menu.addItem(actionItem(coordinator.isRunning ? "Pause tracking" : "Start tracking",
                                #selector(toggleTracking)))

        let headItem = actionItem(head.isVisible ? "Hide floating head" : "Show floating head",
                                  #selector(toggleHead))
        // Shows ⌃⌥F next to the item; the global hotkey itself is registered in HotKey.swift.
        headItem.keyEquivalent = "f"
        headItem.keyEquivalentModifierMask = [.control, .option]
        menu.addItem(headItem)

        menu.addItem(.separator())

        // Look
        let cutoutItem = actionItem("Cut out background (PNG mode)", #selector(toggleCutout))
        cutoutItem.state = settings.cutoutEnabled ? .on : .off
        menu.addItem(cutoutItem)

        let outlineItem = actionItem("Sticker outline", #selector(toggleOutline))
        outlineItem.state = settings.cutoutOutline ? .on : .off
        outlineItem.isEnabled = settings.cutoutEnabled
        menu.addItem(outlineItem)

        menu.addItem(submenuItem("Size", makeSizeMenu()))
        menu.addItem(submenuItem("Framing", makeFramingMenu()))

        let shapeItem = submenuItem("Shape", makeShapeMenu())
        shapeItem.isEnabled = !settings.cutoutEnabled   // no frame to shape in cutout mode
        menu.addItem(shapeItem)

        let clickThroughItem = actionItem("Click-through", #selector(toggleClickThrough))
        clickThroughItem.state = settings.clickThrough ? .on : .off
        clickThroughItem.toolTip = "Clicks pass through the head to the movie. Use this menu to turn it off again."
        menu.addItem(clickThroughItem)

        menu.addItem(.separator())

        menu.addItem(actionItem("Open Screen Recording settings…", #selector(openScreenRecordingSettings)))

        menu.addItem(.separator())

        let quitItem = actionItem("Quit FaceFloat", #selector(quit))
        quitItem.keyEquivalent = "q"
        menu.addItem(quitItem)
    }

    private func makeSizeMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let current = Settings.shared.overlayDiameter
        var matched = false
        for preset in Self.sizePresets {
            let item = actionItem(preset.title, #selector(selectSize(_:)))
            item.representedObject = preset.value
            if abs(current - preset.value) < 0.5 {
                item.state = .on
                matched = true
            }
            menu.addItem(item)
        }
        if !matched {
            // Size was changed by scrolling/pinching on the head.
            let custom = NSMenuItem(title: "Custom (\(Int(current.rounded())) pt)", action: nil, keyEquivalent: "")
            custom.state = .on
            custom.isEnabled = false
            menu.addItem(custom)
        }
        menu.addItem(.separator())
        let hint = NSMenuItem(title: "Tip: scroll or pinch on the head to resize", action: nil, keyEquivalent: "")
        hint.isEnabled = false
        menu.addItem(hint)
        return menu
    }

    private func makeFramingMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let current = Settings.shared.headPadding
        for preset in Self.framingPresets {
            let item = actionItem(preset.title, #selector(selectFraming(_:)))
            item.representedObject = preset.value
            item.state = abs(current - preset.value) < 0.05 ? .on : .off
            menu.addItem(item)
        }
        return menu
    }

    private func makeShapeMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let current = Settings.shared.shape
        for option in Self.shapeOptions {
            let item = actionItem(option.title, #selector(selectShape(_:)))
            item.representedObject = option.shape.rawValue
            item.state = option.shape == current ? .on : .off
            menu.addItem(item)
        }
        return menu
    }

    private func actionItem(_ title: String, _ action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        item.isEnabled = true
        return item
    }

    private func submenuItem(_ title: String, _ submenu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.submenu = submenu
        item.isEnabled = true
        return item
    }

    // MARK: Status presentation

    static func describe(_ status: CaptureStatus) -> String {
        switch status {
        case .searching:
            return "Waiting for FaceTime…"
        case .capturing(let windowTitle):
            let title = windowTitle.isEmpty ? "FaceTime" : windowTitle
            return "Following: \(truncate(title, to: 40))"
        case .permissionDenied:
            return "Screen Recording permission needed"
        case .stopped:
            return "Paused"
        case .error(let message):
            return "Error: \(truncate(message, to: 60))"
        }
    }

    private static func truncate(_ text: String, to length: Int) -> String {
        text.count > length ? String(text.prefix(length - 1)) + "…" : text
    }

    private func updateButton() {
        guard let button = statusItem.button else { return }
        let symbolName: String
        switch status {
        case .capturing:
            symbolName = "person.crop.circle.fill"
        case .permissionDenied, .error:
            symbolName = "person.crop.circle.badge.exclamationmark"
        case .searching, .stopped:
            symbolName = "person.crop.circle"
        }
        let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: "FaceFloat")
            ?? NSImage(systemSymbolName: "person.crop.circle", accessibilityDescription: "FaceFloat")
        if let image = image {
            image.isTemplate = true
            button.image = image
            button.title = ""
        } else {
            button.image = nil
            button.title = "FF"
        }
        button.toolTip = "FaceFloat — \(Self.describe(status))"
    }

    // MARK: Actions

    @objc private func openWindow() {
        openControlWindow()
    }

    @objc private func toggleTracking() {
        if coordinator.isRunning {
            coordinator.stop()
        } else {
            coordinator.start()
        }
    }

    @objc private func toggleHead() {
        head.toggleVisible()
    }

    @objc private func toggleCutout() {
        Settings.shared.cutoutEnabled.toggle()
    }

    @objc private func toggleOutline() {
        Settings.shared.cutoutOutline.toggle()
    }

    @objc private func selectSize(_ sender: NSMenuItem) {
        guard let value = sender.representedObject as? Double else { return }
        Settings.shared.overlayDiameter = value
    }

    @objc private func selectFraming(_ sender: NSMenuItem) {
        guard let value = sender.representedObject as? Double else { return }
        Settings.shared.headPadding = value
    }

    @objc private func selectShape(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let shape = OverlayShape(rawValue: raw) else { return }
        Settings.shared.shape = shape
    }

    @objc private func toggleClickThrough() {
        Settings.shared.clickThrough.toggle()
    }

    @objc private func openScreenRecordingSettings() {
        guard let url = Self.screenRecordingSettingsURL else { return }
        NSWorkspace.shared.open(url)
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }
}
