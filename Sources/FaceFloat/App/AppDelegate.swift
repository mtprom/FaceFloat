import AppKit
import Carbon.HIToolbox

/// Builds the app: overlay, capture/tracking coordinator, control window, menu-bar menu,
/// main menu and global hotkey.
final class AppDelegate: NSObject, NSApplicationDelegate {
    // Held strongly here: Coordinator only keeps a weak reference to its display.
    private var head: FloatingHeadController?
    private var coordinator: Coordinator?
    private var controlWindow: ControlWindowController?
    private var statusMenu: StatusMenuController?
    private var hotKey: HotKey?

    func applicationDidFinishLaunching(_ notification: Notification) {
        buildMainMenu()

        let head = FloatingHeadController()
        let coordinator = Coordinator(display: head)
        let controlWindow = ControlWindowController(coordinator: coordinator, head: head)
        let statusMenu = StatusMenuController(coordinator: coordinator, head: head) { [weak controlWindow] in
            controlWindow?.show()
        }

        // Right-click on the head shows the same menu as the menu-bar icon.
        head.menuProvider = { [weak statusMenu] in statusMenu?.makeMenu() }
        // Delivered on the main queue by Coordinator.
        coordinator.onStatusChange = { [weak statusMenu] status in
            statusMenu?.update(status: status)
        }

        // ⌃⌥F toggles the floating head from anywhere, even over a fullscreen movie.
        hotKey = HotKey(keyCode: UInt32(kVK_ANSI_F),
                        carbonModifiers: UInt32(controlKey | optionKey)) { [weak head] in
            head?.toggleVisible()
        }

        self.head = head
        self.coordinator = coordinator
        self.controlWindow = controlWindow
        self.statusMenu = statusMenu

        head.setVisible(true)
        coordinator.start()

        if Settings.shared.showControlWindowAtLaunch {
            controlWindow.show()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        coordinator?.stop()
    }

    /// Opening the app again (Finder, Spotlight, Dock) shows the control window.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        controlWindow?.show()
        return false
    }

    /// Closing the control window leaves the app running in the menu bar.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    // MARK: Main menu

    /// Only visible while the control window is open (the app is `.regular` then).
    /// Built in code because there is no storyboard.
    private func buildMainMenu() {
        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem()
        mainMenu.addItem(appMenuItem)
        let appMenu = NSMenu(title: "FaceFloat")
        appMenu.addItem(withTitle: "About FaceFloat",
                        action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)),
                        keyEquivalent: "")
        appMenu.addItem(.separator())
        let settingsItem = appMenu.addItem(withTitle: "Settings…",
                                           action: #selector(showControlWindow(_:)),
                                           keyEquivalent: ",")
        settingsItem.target = self
        appMenu.addItem(.separator())
        // Not NSApp.hide: that would also hide the floating head. Hiding the app here
        // means putting the window away; the head and menu-bar icon stay.
        let hideItem = appMenu.addItem(withTitle: "Hide FaceFloat",
                                       action: #selector(hideControlWindow(_:)),
                                       keyEquivalent: "h")
        hideItem.target = self
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit FaceFloat",
                        action: #selector(NSApplication.terminate(_:)),
                        keyEquivalent: "q")
        appMenuItem.submenu = appMenu

        let windowMenuItem = NSMenuItem()
        mainMenu.addItem(windowMenuItem)
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(withTitle: "Minimize",
                           action: #selector(NSWindow.performMiniaturize(_:)),
                           keyEquivalent: "m")
        windowMenu.addItem(withTitle: "Close",
                           action: #selector(NSWindow.performClose(_:)),
                           keyEquivalent: "w")
        windowMenuItem.submenu = windowMenu

        NSApp.mainMenu = mainMenu
        NSApp.windowsMenu = windowMenu
    }

    @objc private func showControlWindow(_ sender: Any?) {
        controlWindow?.show()
    }

    @objc private func hideControlWindow(_ sender: Any?) {
        controlWindow?.window?.performClose(sender)
    }
}
