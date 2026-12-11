import AppKit

// Starts as an accessory app (menu-bar icon, no Dock icon). The .accessory activation
// policy is what lets the floating panel join other apps' fullscreen Spaces, so the head
// stays visible over a fullscreen movie. ControlWindowController switches the app to
// .regular (Dock icon + app menu) while its window is open, and back afterwards.
let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
