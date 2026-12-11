import CoreGraphics
import Foundation

enum OverlayShape: String, CaseIterable {
    case circle
    case roundedSquare
}

/// Where your own self-view tile sits in the FaceTime window. Faces inside it are ignored.
enum SelfViewZone: String, CaseIterable {
    /// Guess: small faces tucked into any corner are treated as the self-view.
    case auto
    case topLeft, topRight, bottomLeft, bottomRight
    /// No zone; rely on identity matching only.
    case none

    var label: String {
        switch self {
        case .auto: return "Auto (any corner)"
        case .topLeft: return "Top left"
        case .topRight: return "Top right"
        case .bottomLeft: return "Bottom left"
        case .bottomRight: return "Bottom right"
        case .none: return "None"
        }
    }
}

/// UserDefaults-backed settings shared by every module.
/// Every setter posts `Settings.didChangeNotification` on the main queue.
final class Settings {
    static let shared = Settings()
    static let didChangeNotification = Notification.Name("FaceFloatSettingsDidChange")

    private let defaults = UserDefaults.standard

    private init() {
        defaults.register(defaults: [
            Keys.overlayDiameter: 220.0,
            Keys.shape: OverlayShape.circle.rawValue,
            Keys.headPadding: 2.2,
            Keys.smoothing: 0.25,
            Keys.clickThrough: false,
            Keys.hoverOpacity: 0.35,
            Keys.targetBundleIDs: ["com.apple.FaceTime"],
            Keys.cutoutEnabled: true,
            Keys.cutoutOutline: false,
            Keys.strictness: 0.6,
            Keys.selfViewZone: SelfViewZone.auto.rawValue,
            Keys.showControlWindowAtLaunch: true,
        ])
    }

    private enum Keys {
        static let overlayDiameter = "overlayDiameter"
        static let shape = "shape"
        static let headPadding = "headPadding"
        static let smoothing = "smoothing"
        static let clickThrough = "clickThrough"
        static let hoverOpacity = "hoverOpacity"
        static let overlayOrigin = "overlayOrigin"
        static let targetBundleIDs = "targetBundleIDs"
        static let cutoutEnabled = "cutoutEnabled"
        static let cutoutOutline = "cutoutOutline"
        static let strictness = "strictness"
        static let selfViewZone = "selfViewZone"
        static let showControlWindowAtLaunch = "showControlWindowAtLaunch"
    }

    /// Size of the floating head in points (80...600).
    var overlayDiameter: Double {
        get { defaults.double(forKey: Keys.overlayDiameter) }
        set { set(min(max(newValue, 80), 600), Keys.overlayDiameter) }
    }

    var shape: OverlayShape {
        get { OverlayShape(rawValue: defaults.string(forKey: Keys.shape) ?? "") ?? .circle }
        set { set(newValue.rawValue, Keys.shape) }
    }

    /// Crop side length as a multiple of the detected face box size.
    /// ~1.6 = tight face, 2.2 = head and some hair, 3.0 = head and shoulders.
    var headPadding: Double {
        get { defaults.double(forKey: Keys.headPadding) }
        set { set(min(max(newValue, 1.2), 4.0), Keys.headPadding) }
    }

    /// Weight of the newest measurement in the crop smoothing filter (0.05...1).
    /// Lower = steadier but laggier.
    var smoothing: Double {
        get { defaults.double(forKey: Keys.smoothing) }
        set { set(min(max(newValue, 0.05), 1.0), Keys.smoothing) }
    }

    /// When true the overlay ignores the mouse so clicks pass through to the movie.
    var clickThrough: Bool {
        get { defaults.bool(forKey: Keys.clickThrough) }
        set { set(newValue, Keys.clickThrough) }
    }

    /// Overlay opacity while the mouse hovers over it (so you can see what's behind).
    var hoverOpacity: Double {
        get { defaults.double(forKey: Keys.hoverOpacity) }
        set { set(min(max(newValue, 0.1), 1.0), Keys.hoverOpacity) }
    }

    /// Saved screen position of the overlay's bottom-left corner, or nil for default placement.
    var overlayOrigin: CGPoint? {
        get {
            guard let s = defaults.string(forKey: Keys.overlayOrigin) else { return nil }
            let p = NSCoder_cgPoint(from: s)
            return p
        }
        set {
            if let p = newValue { set("\(p.x),\(p.y)", Keys.overlayOrigin) }
            else { defaults.removeObject(forKey: Keys.overlayOrigin); notify() }
        }
    }

    /// Apps whose windows we capture. FaceTime by default.
    var targetBundleIDs: [String] {
        get { defaults.stringArray(forKey: Keys.targetBundleIDs) ?? ["com.apple.FaceTime"] }
        set { set(newValue, Keys.targetBundleIDs) }
    }

    /// "PNG mode": remove the background so only she is drawn, with no circle or frame.
    var cutoutEnabled: Bool {
        get { defaults.bool(forKey: Keys.cutoutEnabled) }
        set { set(newValue, Keys.cutoutEnabled) }
    }

    /// In cutout mode, draw a thin white sticker-style outline around her silhouette.
    var cutoutOutline: Bool {
        get { defaults.bool(forKey: Keys.cutoutOutline) }
        set { set(newValue, Keys.cutoutOutline) }
    }

    /// How picky face detection is, 0...1. Higher rejects more false faces (blankets,
    /// posters) but may drop her briefly in bad light. Also tightens identity matching.
    var strictness: Double {
        get { defaults.double(forKey: Keys.strictness) }
        set { set(min(max(newValue, 0), 1), Keys.strictness) }
    }

    var selfViewZone: SelfViewZone {
        get { SelfViewZone(rawValue: defaults.string(forKey: Keys.selfViewZone) ?? "") ?? .auto }
        set { set(newValue.rawValue, Keys.selfViewZone) }
    }

    var showControlWindowAtLaunch: Bool {
        get { defaults.bool(forKey: Keys.showControlWindowAtLaunch) }
        set { set(newValue, Keys.showControlWindowAtLaunch) }
    }

    private func set(_ value: Any, _ key: String) {
        defaults.set(value, forKey: key)
        notify()
    }

    private func notify() {
        if Thread.isMainThread {
            NotificationCenter.default.post(name: Settings.didChangeNotification, object: self)
        } else {
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: Settings.didChangeNotification, object: self)
            }
        }
    }
}

private func NSCoder_cgPoint(from s: String) -> CGPoint? {
    let parts = s.split(separator: ",").compactMap { Double($0) }
    guard parts.count == 2 else { return nil }
    return CGPoint(x: parts[0], y: parts[1])
}
