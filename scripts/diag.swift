// Lists every window (no Screen Recording permission needed) so we can see how FaceTime's call window appears.
import AppKit
import CoreGraphics
let info = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
var out = "owner | bundleID | layer | onscreen | bounds | windowID\n"
for w in info {
    let pid = w[kCGWindowOwnerPID as String] as? pid_t ?? 0
    let owner = w[kCGWindowOwnerName as String] as? String ?? "?"
    let bundle = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier ?? "?"
    let layer = w[kCGWindowLayer as String] as? Int ?? -1
    let on = w[kCGWindowIsOnscreen as String] as? Bool ?? false
    let b = w[kCGWindowBounds as String] as? [String: Any] ?? [:]
    let width = b["Width"] as? Double ?? 0, height = b["Height"] as? Double ?? 0
    if width < 100 || height < 100 { continue }
    let id = w[kCGWindowNumber as String] as? Int ?? 0
    out += "\(owner) | \(bundle) | \(layer) | \(on) | \(Int(width))x\(Int(height)) | \(id)\n"
}
let path = (CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "diag.txt")
try? out.write(toFile: path, atomically: true, encoding: .utf8)
print(out)
