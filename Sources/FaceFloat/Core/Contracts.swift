import CoreGraphics
import CoreImage
import CoreVideo
import Foundation

// Shared contracts between the three modules. Do not change these signatures
// without updating every module that uses them.
//
//   Capture/   -> WindowCapture: FrameSource      (finds the FaceTime window, streams frames)
//   Tracking/  -> FaceTracker:   FaceTracking     (finds her face, returns a smoothed square crop)
//   Overlay/   -> FloatingHeadController: HeadDisplay (draws the floating head)
//   Core/Coordinator wires them together.

/// State of the window capture, reported to the menu bar and overlay.
enum CaptureStatus: Equatable {
    /// No matching FaceTime window yet (app closed, no call, or minimized).
    case searching
    /// Streaming frames from a window.
    case capturing(windowTitle: String)
    /// Screen Recording permission not granted.
    case permissionDenied
    case stopped
    case error(String)
}

/// Delivers frames from the target app window.
protocol FrameSource: AnyObject {
    /// Called on a background queue for every new frame (32BGRA pixel buffer).
    var onFrame: ((CVPixelBuffer) -> Void)? { get set }
    /// Called on any queue when the status changes. Only fire on actual changes.
    var onStatus: ((CaptureStatus) -> Void)? { get set }
    /// Starts looking for the window and streaming. Keeps retrying on its own if the
    /// window disappears or isn't there yet; only throws for unrecoverable setup errors.
    func start() async throws
    func stop() async
}

/// Result of tracking one frame.
struct FaceTrackResult {
    /// Region of the frame to show in the overlay.
    /// Normalized 0...1 with origin at the BOTTOM-LEFT (Vision / Core Image convention).
    /// It is square in pixel space: cropRect.width * frameWidth == cropRect.height * frameHeight.
    /// Always fully inside 0...1.
    var cropRect: CGRect
    /// False when no face was seen recently and cropRect is a fallback.
    var faceFound: Bool
}

/// One face candidate seen in the latest analyzed frame, for the preview UI.
struct FaceCandidate {
    enum Verdict: Equatable {
        /// The face being followed (her).
        case target
        /// Passed every check but isn't the one being followed (or not confirmed yet).
        case candidate
        /// Detection confidence / facial-feature check failed (blankets, patterns, posters).
        case rejectedNotAFace
        /// Box doesn't overlap a person in the person-segmentation mask.
        case rejectedNoPerson
        /// Inside the self-view zone (your own tile) or matches an ignored face.
        case rejectedSelfView
        /// A real face, but its identity doesn't match the enrolled "her".
        case rejectedNotHer
    }
    /// Normalized 0...1, origin bottom-left, like FaceTrackResult.cropRect.
    var box: CGRect
    var verdict: Verdict
    /// Vision detection confidence 0...1.
    var confidence: Float
    /// Feature-print distance to the enrolled identity (lower = more alike), nil if not computed.
    var identityDistance: Float?
}

/// What the tracker saw on its latest analyzed frame. Read by the UI preview.
struct TrackingSnapshot {
    var frameSize: CGSize
    var candidates: [FaceCandidate]
    var crop: FaceTrackResult
    /// Number of stored samples of her face (0 = nobody enrolled yet).
    var identitySamples: Int
    /// Number of stored "ignore this face" samples (e.g. your own face).
    var ignoredSamples: Int
    /// The self-view zone currently applied, normalized bottom-left, or nil if none.
    var selfViewZone: CGRect?
}

protocol FaceTracking: AnyObject {
    /// Synchronous. Called on the capture queue, one frame at a time.
    func process(_ pixelBuffer: CVPixelBuffer) -> FaceTrackResult
    /// Forget the current lock (e.g. new call / restarted capture). Keeps the enrolled identity.
    func reset()

    /// Latest snapshot for the UI. Thread-safe; may be nil before the first frame.
    var latestSnapshot: TrackingSnapshot? { get }
    /// "This is her": on the next analyzed frame, the face whose box contains `point`
    /// (normalized, bottom-left origin) becomes the enrolled identity (replacing the old one)
    /// and the lock moves to it. Thread-safe.
    func selectTarget(at point: CGPoint)
    /// "Ignore this face" (e.g. that's me): the face under `point` is added to the ignore list.
    /// Thread-safe.
    func ignoreFace(at point: CGPoint)
    /// Forget her enrolled identity and the ignore list (also deletes the saved copy). Thread-safe.
    func clearIdentity()
}

/// Cuts the person out of the background ("PNG sticker" look).
protocol BackgroundRemoving: AnyObject {
    /// Input: the already-cropped frame, translated so its extent starts at (0,0).
    /// Returns an image with the SAME extent where everything except the person is
    /// fully transparent (premultiplied alpha), or nil if segmentation failed
    /// (caller then shows the plain crop). Called on the overlay's render queue.
    func cutout(_ image: CIImage) -> CIImage?
    func reset()
}

protocol HeadDisplay: AnyObject {
    /// Safe to call from any thread at ~30 fps. The implementation crops,
    /// renders and drops frames if it is still busy with the previous one.
    func show(pixelBuffer: CVPixelBuffer, crop: FaceTrackResult)
    /// Show a message instead of video (e.g. "Waiting for FaceTime…"). Any thread.
    func showPlaceholder(_ message: String)
}
