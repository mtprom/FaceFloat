import AppKit
import CoreImage
import CoreVideo
import Metal
import QuartzCore

/// Draws the floating head: a small borderless panel that floats above every app,
/// including other apps' fullscreen Spaces (fullscreen Safari/Chrome video, QuickTime, TV).
///
/// Two looks, picked by `Settings.cutoutEnabled`:
/// - framed: the cropped video clipped to a circle or rounded square with a thin border;
/// - cutout ("PNG mode"): the background is removed by `PersonCutout`, only her silhouette
///   is drawn with a soft shadow, no frame at all.
///
/// Threading: `show(pixelBuffer:crop:)` and `showPlaceholder(_:)` may be called from any
/// thread. Everything else (init, `setVisible`, `isVisible`, `menuProvider`) is main-thread only.
final class FloatingHeadController: NSObject, HeadDisplay {

    /// Supplies the context menu shown on right-click / control-click.
    /// The status menu controller sets this so both menus are identical.
    var menuProvider: (() -> NSMenu?)?

    private let panel: HeadPanel
    private let headView: HeadContentView

    // MARK: Rendering state

    private let renderQueue = DispatchQueue(label: "FaceFloat.overlay.render", qos: .userInteractive)
    /// Reused for every frame; Metal-backed when a GPU is available. Only used on `renderQueue`.
    private let ciContext: CIContext
    private let outputColorSpace: CGColorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    /// Background removal. Not thread-safe: only touched on `renderQueue`.
    private let cutout = PersonCutout()

    /// Guards the fields below, which are shared between the caller's thread,
    /// the render queue and the main thread.
    private let stateLock = NSLock()
    private var renderInFlight = false
    /// Side of the rendered image in pixels (diameter * backing scale).
    private var targetPixelSide: CGFloat = 440
    /// Bumped whenever what is on screen must not be overwritten by a frame that was
    /// started earlier (placeholder shown, look changed). Stale frames are dropped.
    private var contentEpoch = 0
    /// False while the panel is hidden, so we don't spend GPU time on invisible frames.
    private var acceptsFrames = false
    /// Mirror of `Settings.cutoutEnabled`, readable from the render queue.
    private var cutoutMode = false

    // MARK: Main-thread state

    private var isHovering = false
    private var hoverMonitors: [Any] = []
    private var observers: [NSObjectProtocol] = []
    private var pendingOriginSave: DispatchWorkItem?
    private var appliedCutoutMode: Bool?

    // MARK: Init

    /// Must be created on the main thread.
    override init() {
        let side = CGFloat(Settings.shared.overlayDiameter)
        let rect = NSRect(x: 0, y: 0, width: side, height: side)
        panel = HeadPanel(contentRect: rect,
                          styleMask: [.borderless, .nonactivatingPanel],
                          backing: .buffered,
                          defer: false)
        headView = HeadContentView(frame: rect)
        ciContext = FloatingHeadController.makeCIContext()
        super.init()

        configurePanel()
        wireInteraction()
        observeNotifications()

        panel.setFrame(initialFrame(side: side), display: false)
        applySettings()
        updateTargetPixelSize()
        headView.showPlaceholder("Starting…")
    }

    deinit {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        for monitor in hoverMonitors { NSEvent.removeMonitor(monitor) }
        pendingOriginSave?.cancel()
    }

    private static func makeCIContext() -> CIContext {
        let options: [CIContextOption: Any] = [.cacheIntermediates: false]
        if let device = MTLCreateSystemDefaultDevice() {
            return CIContext(mtlDevice: device, options: options)
        }
        return CIContext(options: options)
    }

    private func configurePanel() {
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        // .statusBar sits above other apps' fullscreen windows (which are at normal level
        // inside their own Space) and above the auto-hiding menu bar.
        panel.level = .statusBar
        // canJoinAllSpaces + fullScreenAuxiliary let the panel appear on fullscreen Spaces;
        // this only works because the app uses the .accessory activation policy (main.swift).
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.isFloatingPanel = true
        panel.becomesKeyOnlyIfNeeded = true
        panel.worksWhenModal = true
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        // The content view does its own dragging (so we reliably get mouseUp to save the
        // position and can tell clicks from drags); it reports mouseDownCanMoveWindow = false,
        // so this flag never starts a second, competing window drag.
        panel.isMovableByWindowBackground = true
        panel.contentView = headView
    }

    private func wireInteraction() {
        headView.onDoubleClick = {
            let settings = Settings.shared
            if settings.cutoutEnabled {
                settings.cutoutOutline.toggle()
            } else {
                settings.shape = settings.shape == .circle ? .roundedSquare : .circle
            }
        }
        headView.onMoveEnded = { [weak self] in self?.saveOrigin() }
        headView.onResizeBy = { [weak self] delta in
            guard let self else { return }
            self.userResize(to: self.panel.frame.width + delta)
        }
        headView.onMagnify = { [weak self] magnification in
            guard let self else { return }
            self.userResize(to: self.panel.frame.width * (1 + magnification))
        }
        headView.onContextMenu = { [weak self] event in
            guard let self, let menu = self.menuProvider?() else { return }
            NSMenu.popUpContextMenu(menu, with: event, for: self.headView)
        }
        headView.onHoverChanged = { [weak self] hovering in self?.setHovering(hovering) }
    }

    private func observeNotifications() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: Settings.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.applySettings()
        })
        observers.append(center.addObserver(forName: NSWindow.didChangeBackingPropertiesNotification, object: panel, queue: .main) { [weak self] _ in
            self?.updateTargetPixelSize()
        })
        observers.append(center.addObserver(forName: NSWindow.didChangeScreenNotification, object: panel, queue: .main) { [weak self] _ in
            self?.updateTargetPixelSize()
        })
        observers.append(center.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            self?.ensureOnScreen()
        })
    }

    // MARK: Visibility (main thread)

    var isVisible: Bool { panel.isVisible }

    func setVisible(_ visible: Bool) {
        stateLock.lock()
        acceptsFrames = visible
        stateLock.unlock()

        if visible {
            ensureOnScreen()
            // orderFrontRegardless: we are an accessory app and never become active.
            panel.orderFrontRegardless()
        } else {
            panel.orderOut(nil)
            setHovering(false)
        }
    }

    func toggleVisible() {
        setVisible(!isVisible)
    }

    // MARK: HeadDisplay

    func show(pixelBuffer: CVPixelBuffer, crop: FaceTrackResult) {
        stateLock.lock()
        // Drop the frame if the previous one is still being rendered or nobody can see it.
        if renderInFlight || !acceptsFrames {
            stateLock.unlock()
            return
        }
        renderInFlight = true
        let epoch = contentEpoch
        let side = targetPixelSide
        let useCutout = cutoutMode
        stateLock.unlock()

        let cropRect = crop.cropRect
        renderQueue.async { [weak self] in
            guard let self else { return }
            let image: CGImage? = autoreleasepool {
                self.render(pixelBuffer, crop: cropRect, side: side, cutout: useCutout)
            }
            DispatchQueue.main.async {
                if let image, self.isCurrent(epoch) {
                    self.headView.showVideo(image)
                }
                self.stateLock.lock()
                self.renderInFlight = false
                self.stateLock.unlock()
            }
        }
    }

    func showPlaceholder(_ message: String) {
        bumpEpoch()
        renderQueue.async { [cutout] in cutout.reset() }
        onMain { [weak self] in
            self?.headView.showPlaceholder(message)
        }
    }

    // MARK: Rendering (render queue)

    private func render(_ pixelBuffer: CVPixelBuffer, crop: CGRect, side: CGFloat, cutout useCutout: Bool) -> CGImage? {
        let source = CIImage(cvPixelBuffer: pixelBuffer)
        let extent = source.extent
        guard extent.width >= 2, extent.height >= 2 else { return nil }

        // The crop is normalized with a bottom-left origin, which is also Core Image's
        // convention, so no vertical flip is needed.
        var rect = CGRect(x: extent.minX + crop.minX * extent.width,
                          y: extent.minY + crop.minY * extent.height,
                          width: crop.width * extent.width,
                          height: crop.height * extent.height)
            .integral
            .intersection(extent)
        if rect.isNull || rect.width < 2 || rect.height < 2 {
            // Defensive fallback: centered square of the whole frame.
            let s = min(extent.width, extent.height)
            rect = CGRect(x: extent.midX - s / 2, y: extent.midY - s / 2, width: s, height: s).integral
        }

        var image = source
            .cropped(to: rect)
            .transformed(by: CGAffineTransform(translationX: -rect.minX, y: -rect.minY))
        var outputSize = rect.size

        // Scale down to exactly what the layer shows; never scale up (the layer does that for free).
        let scale = side / min(rect.width, rect.height)
        if scale < 0.999 {
            image = image.applyingFilter("CILanczosScaleTransform", parameters: [
                kCIInputScaleKey: scale,
                kCIInputAspectRatioKey: 1.0,
            ])
            outputSize = CGSize(width: max(1, (rect.width * scale).rounded(.down)),
                                height: max(1, (rect.height * scale).rounded(.down)))
        }
        let outputRect = CGRect(origin: .zero, size: outputSize)
        // Lanczos can leave soft partial pixels at the edges; crop to whole pixels at (0,0).
        image = image.cropped(to: outputRect)

        // Background removal runs after scaling: much cheaper, and the extent stays nearly
        // constant from frame to frame, which lets PersonCutout reuse its previous mask.
        if useCutout, let personOnly = cutout.cutout(image) {
            image = personOnly
        }

        // RGBA8 + sRGB gives a premultiplied-alpha CGImage, so cutout transparency survives.
        return ciContext.createCGImage(image, from: outputRect, format: .RGBA8, colorSpace: outputColorSpace)
    }

    // MARK: Settings (main thread)

    private func applySettings() {
        let settings = Settings.shared

        let diameter = CGFloat(settings.overlayDiameter)
        if abs(panel.frame.width - diameter) > 0.5 {
            resize(to: diameter)
        }

        let cutoutEnabled = settings.cutoutEnabled
        if appliedCutoutMode != cutoutEnabled {
            let isFirstApply = appliedCutoutMode == nil
            appliedCutoutMode = cutoutEnabled
            stateLock.lock()
            cutoutMode = cutoutEnabled
            stateLock.unlock()
            if !isFirstApply {
                // Frames already in flight were rendered with the other look.
                bumpEpoch()
                renderQueue.async { [cutout] in cutout.reset() }
            }
            // The window shadow is computed from the window's alpha once, so it can't follow
            // a moving silhouette; cutout mode uses a CALayer shadow on the video instead.
            panel.hasShadow = !cutoutEnabled
        }
        headView.setLook(cutout: cutoutEnabled, shape: settings.shape)
        if panel.hasShadow { panel.invalidateShadow() }

        if panel.ignoresMouseEvents != settings.clickThrough {
            panel.ignoresMouseEvents = settings.clickThrough
            // Hover state from the old mode can be stale; start fresh.
            setHovering(false)
            updateHoverMonitoring()
        } else if hoverMonitors.isEmpty && settings.clickThrough {
            updateHoverMonitoring()
        }

        if isHovering {
            panel.alphaValue = CGFloat(settings.hoverOpacity)
        }
    }

    // MARK: Size and position (main thread)

    /// Resize from a user gesture: keep the center fixed and persist the new size.
    private func userResize(to diameter: CGFloat) {
        let clamped = Self.clampDiameter(diameter)
        guard abs(clamped - panel.frame.width) > 0.01 else { return }
        resize(to: clamped)
        // Our notification handler will see the size already matches and do nothing.
        Settings.shared.overlayDiameter = Double(clamped)
    }

    /// Resizes around the current center.
    private func resize(to diameter: CGFloat) {
        let d = Self.clampDiameter(diameter)
        let old = panel.frame
        let frame = NSRect(x: (old.midX - d / 2).rounded(), y: (old.midY - d / 2).rounded(), width: d, height: d)
        panel.setFrame(frame, display: true)
        if panel.hasShadow { panel.invalidateShadow() }
        updateTargetPixelSize()
        // Resizing around the center moves the origin; remember it (debounced, since
        // scroll and pinch deliver many small steps).
        scheduleOriginSave()
    }

    private static func clampDiameter(_ d: CGFloat) -> CGFloat {
        min(max(d, 80), 600)
    }

    private func updateTargetPixelSize() {
        let scale = panel.backingScaleFactor > 0 ? panel.backingScaleFactor : (NSScreen.main?.backingScaleFactor ?? 2)
        let side = (panel.frame.width * scale).rounded()
        stateLock.lock()
        targetPixelSide = max(side, 16)
        stateLock.unlock()
        headView.setBackingScale(scale)
    }

    /// Saved position if it is still on a connected screen, otherwise bottom-right of the main screen.
    private func initialFrame(side: CGFloat) -> NSRect {
        if let origin = Settings.shared.overlayOrigin {
            let frame = NSRect(origin: origin, size: NSSize(width: side, height: side))
            if Self.isOnSomeScreen(frame) { return frame }
        }
        return defaultFrame(side: side)
    }

    private func defaultFrame(side: CGFloat) -> NSRect {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else {
            return NSRect(x: 100, y: 100, width: side, height: side)
        }
        let visible = screen.visibleFrame
        let margin: CGFloat = 24
        return NSRect(x: visible.maxX - side - margin, y: visible.minY + margin, width: side, height: side)
    }

    private static func isOnSomeScreen(_ frame: NSRect) -> Bool {
        let center = NSPoint(x: frame.midX, y: frame.midY)
        return NSScreen.screens.contains { $0.frame.contains(center) }
    }

    /// Brings the panel back if a display was disconnected or rearranged under it.
    private func ensureOnScreen() {
        guard !Self.isOnSomeScreen(panel.frame) else { return }
        panel.setFrame(defaultFrame(side: panel.frame.width), display: true)
        updateTargetPixelSize()
    }

    private func scheduleOriginSave() {
        pendingOriginSave?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.saveOrigin() }
        pendingOriginSave = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: item)
    }

    private func saveOrigin() {
        pendingOriginSave?.cancel()
        pendingOriginSave = nil
        let origin = panel.frame.origin
        if Settings.shared.overlayOrigin != origin {
            Settings.shared.overlayOrigin = origin
        }
    }

    // MARK: Hover fade (main thread)

    private func setHovering(_ hovering: Bool) {
        guard hovering != isHovering else { return }
        isHovering = hovering
        let target = hovering ? CGFloat(Settings.shared.hoverOpacity) : 1
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.2
            self.panel.animator().alphaValue = target
        }
    }

    /// In click-through mode the panel gets no mouse events at all, so tracking areas stay
    /// silent. Watch mouse movement instead (mouse monitors need no Accessibility permission)
    /// so the head still fades while the pointer is over it.
    private func updateHoverMonitoring() {
        for monitor in hoverMonitors { NSEvent.removeMonitor(monitor) }
        hoverMonitors.removeAll()
        guard panel.ignoresMouseEvents else { return }

        let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .rightMouseDragged]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] _ in
            self?.updateHoverFromMouseLocation()
        }) {
            hoverMonitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] event in
            self?.updateHoverFromMouseLocation()
            return event
        }) {
            hoverMonitors.append(local)
        }
    }

    private func updateHoverFromMouseLocation() {
        setHovering(panel.isVisible && panel.frame.contains(NSEvent.mouseLocation))
    }

    // MARK: Helpers

    private func bumpEpoch() {
        stateLock.lock()
        contentEpoch &+= 1
        stateLock.unlock()
    }

    private func isCurrent(_ epoch: Int) -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return epoch == contentEpoch
    }

    private func onMain(_ block: @escaping () -> Void) {
        if Thread.isMainThread { block() } else { DispatchQueue.main.async(execute: block) }
    }
}

// MARK: - Panel

/// Never becomes key or main, so it never steals focus from the movie or FaceTime.
private final class HeadPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

// MARK: - Content view

/// Root view of the panel: hosts the video, shows the placeholder and handles all mouse
/// interaction (its hitTest claims every point, so subviews never receive events).
private final class HeadContentView: NSView {
    var onDoubleClick: (() -> Void)?
    var onMoveEnded: (() -> Void)?
    /// Positive = grow, in points.
    var onResizeBy: ((CGFloat) -> Void)?
    var onMagnify: ((CGFloat) -> Void)?
    var onContextMenu: ((NSEvent) -> Void)?
    var onHoverChanged: ((Bool) -> Void)?

    private let videoView = VideoHostView(frame: .zero)
    /// Dark rounded backing for the message in cutout mode; transparent in framed mode
    /// (there the whole circle is darkened instead).
    private let pill = NSView(frame: .zero)
    private let label = NSTextField(wrappingLabelWithString: "")

    private var cutoutLook = false
    private var trackingArea: NSTrackingArea?
    private var dragStartMouse: NSPoint?
    private var dragStartOrigin: NSPoint = .zero
    private var didDrag = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor

        videoView.frame = bounds
        videoView.autoresizingMask = [.width, .height]
        addSubview(videoView)

        pill.wantsLayer = true
        pill.translatesAutoresizingMaskIntoConstraints = false
        addSubview(pill)

        label.textColor = .white
        label.alignment = .center
        label.isSelectable = false
        label.drawsBackground = false
        label.maximumNumberOfLines = 4
        label.lineBreakMode = .byWordWrapping
        label.translatesAutoresizingMaskIntoConstraints = false
        pill.addSubview(label)

        NSLayoutConstraint.activate([
            pill.centerXAnchor.constraint(equalTo: centerXAnchor),
            pill.centerYAnchor.constraint(equalTo: centerYAnchor),
            pill.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, multiplier: 0.82),
            label.leadingAnchor.constraint(equalTo: pill.leadingAnchor, constant: 10),
            label.trailingAnchor.constraint(equalTo: pill.trailingAnchor, constant: -10),
            label.topAnchor.constraint(equalTo: pill.topAnchor, constant: 6),
            label.bottomAnchor.constraint(equalTo: pill.bottomAnchor, constant: -6),
        ])
        updateLabelMetrics()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    // MARK: Content

    func showVideo(_ image: CGImage) {
        videoView.setImage(image)
        if !pill.isHidden {
            pill.isHidden = true
            videoView.setPlaceholderBackground(false)
        }
    }

    func showPlaceholder(_ message: String) {
        videoView.setImage(nil)
        label.stringValue = message
        pill.isHidden = false
        videoView.setPlaceholderBackground(true)
    }

    func setLook(cutout: Bool, shape: OverlayShape) {
        cutoutLook = cutout
        videoView.setLook(cutout: cutout, shape: shape)
        pill.layer?.backgroundColor = cutout ? NSColor(white: 0, alpha: 0.65).cgColor : NSColor.clear.cgColor
        updateLabelMetrics()
    }

    func setBackingScale(_ scale: CGFloat) {
        videoView.setBackingScale(scale)
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        updateLabelMetrics()
    }

    private func updateLabelMetrics() {
        let side = min(bounds.width, bounds.height)
        let fontSize = max(10, min(15, side * 0.065))
        label.font = .systemFont(ofSize: fontSize, weight: .medium)
        label.preferredMaxLayoutWidth = max(40, side * 0.82 - 20)
        pill.layer?.cornerRadius = cutoutLook ? fontSize * 0.9 + 6 : 0
    }

    // MARK: Mouse

    override func hitTest(_ point: NSPoint) -> NSView? {
        // `point` is in the superview's coordinate system.
        return frame.contains(point) ? self : nil
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// We drag the window ourselves in mouseDragged.
    override var mouseDownCanMoveWindow: Bool { false }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) {
            dragStartMouse = nil
            onContextMenu?(event)
            return
        }
        if event.clickCount == 2 {
            dragStartMouse = nil
            onDoubleClick?()
            return
        }
        // Screen coordinates, so moving the window doesn't feed back into the delta.
        dragStartMouse = NSEvent.mouseLocation
        dragStartOrigin = window?.frame.origin ?? .zero
        didDrag = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = dragStartMouse, let window = window else { return }
        let now = NSEvent.mouseLocation
        window.setFrameOrigin(NSPoint(x: (dragStartOrigin.x + now.x - start.x).rounded(),
                                      y: (dragStartOrigin.y + now.y - start.y).rounded()))
        didDrag = true
    }

    override func mouseUp(with event: NSEvent) {
        if didDrag { onMoveEnded?() }
        dragStartMouse = nil
        didDrag = false
    }

    override func rightMouseDown(with event: NSEvent) {
        onContextMenu?(event)
    }

    override func scrollWheel(with event: NSEvent) {
        // Ignore inertial scrolling so the size doesn't keep drifting after the fingers lift.
        guard event.momentumPhase.isEmpty else { return }
        var delta = event.scrollingDeltaY
        if !event.hasPreciseScrollingDeltas { delta *= 10 }   // mouse wheel: lines, not points
        // Make "fingers/wheel up = bigger" regardless of the natural-scrolling preference.
        if event.isDirectionInvertedFromDevice { delta = -delta }
        if delta != 0 { onResizeBy?(delta) }
    }

    override func magnify(with event: NSEvent) {
        onMagnify?(event.magnification)
    }

    // MARK: Hover

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea = trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: .zero,
                                  options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self,
                                  userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) { onHoverChanged?(true) }
    override func mouseExited(with event: NSEvent) { onHoverChanged?(false) }
}

// MARK: - Video view

/// Layer-hosting view (we own its layer, so AppKit never resets masking or corner radius).
/// Framed mode: the root layer clips to a circle / rounded square with a thin border.
/// Cutout mode: nothing is clipped, the video layer carries a soft shadow that follows
/// the silhouette's alpha.
private final class VideoHostView: NSView {
    private let rootLayer = CALayer()
    private let videoLayer = CALayer()
    private var cutoutLook = false
    private var shape: OverlayShape = .circle
    private var showingPlaceholder = true

    private static let placeholderColor = CGColor(gray: 0, alpha: 0.6)
    private static let videoBackground = CGColor(gray: 0, alpha: 1)
    private static let borderColor = CGColor(gray: 1, alpha: 0.35)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        // No implicit animations: frames must swap instantly.
        let noActions: [String: CAAction] = [
            "contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "frame": NSNull(),
            "cornerRadius": NSNull(), "borderWidth": NSNull(), "backgroundColor": NSNull(),
            "shadowOpacity": NSNull(), "contentsGravity": NSNull(),
        ]
        rootLayer.actions = noActions
        videoLayer.actions = noActions
        videoLayer.contentsGravity = .resizeAspectFill
        rootLayer.addSublayer(videoLayer)

        // Assigning the layer before wantsLayer makes this a layer-hosting view.
        layer = rootLayer
        wantsLayer = true
        applyLook()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        applyLook()
    }

    func setImage(_ image: CGImage?) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        videoLayer.contents = image
        CATransaction.commit()
    }

    func setPlaceholderBackground(_ on: Bool) {
        showingPlaceholder = on
        applyLook()
    }

    func setLook(cutout: Bool, shape: OverlayShape) {
        cutoutLook = cutout
        self.shape = shape
        applyLook()
    }

    func setBackingScale(_ scale: CGFloat) {
        rootLayer.contentsScale = scale
        videoLayer.contentsScale = scale
    }

    private func applyLook() {
        let side = min(bounds.width, bounds.height)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        rootLayer.frame = bounds
        videoLayer.frame = rootLayer.bounds

        if cutoutLook {
            rootLayer.masksToBounds = false
            rootLayer.cornerRadius = 0
            rootLayer.borderWidth = 0
            rootLayer.backgroundColor = nil
            // Square image in a square layer, so aspect-fit never letterboxes, and it
            // can't overflow the bounds now that nothing clips.
            videoLayer.contentsGravity = .resizeAspect
            videoLayer.masksToBounds = false   // a clipped layer can't draw its shadow
            videoLayer.shadowColor = CGColor(gray: 0, alpha: 1)
            videoLayer.shadowOpacity = 0.35
            videoLayer.shadowRadius = 8
            videoLayer.shadowOffset = CGSize(width: 0, height: -2)
            videoLayer.shadowPath = nil        // follow the contents' alpha
        } else {
            rootLayer.masksToBounds = true
            rootLayer.cornerRadius = shape == .circle ? side / 2 : side * 0.18
            rootLayer.borderWidth = 1.5
            rootLayer.borderColor = Self.borderColor
            rootLayer.backgroundColor = showingPlaceholder ? Self.placeholderColor : Self.videoBackground
            videoLayer.contentsGravity = .resizeAspectFill
            videoLayer.masksToBounds = true
            videoLayer.shadowOpacity = 0
        }
        CATransaction.commit()
    }
}
