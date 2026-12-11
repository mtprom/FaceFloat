import CoreGraphics
import CoreVideo
import Foundation
import QuartzCore
import Vision

/// Finds HER face (the remote caller) in captured FaceTime frames and returns a smoothed square
/// crop around her head. Each detected face goes through a chain of checks; the first one that
/// fails sets its verdict in the preview snapshot:
/// 1. Detection: Vision face rectangles; tiny boxes are dropped, low-confidence ones rejected.
/// 2. Facial features: landmarks must be found with enough confidence and include both eyes
///    and a nose. Blanket patterns, posters and textures rarely pass this. (`.rejectedNotAFace`)
/// 3. Person: the box must lie on a person in Vision's person-segmentation mask. (`.rejectedNoPerson`)
/// 4. Self-view zone: your own tile in a corner of the FaceTime window. (`.rejectedSelfView`)
/// 5. Identity: a feature print of the face is compared with stored samples of her and of
///    ignored faces (`IdentityStore`). (`.rejectedNotHer` / `.rejectedSelfView`)
/// A new lock needs 3 passing frames within 0.6 s. Once locked, the face nearest the previous
/// target is followed (a slightly worse identity match is tolerated there). If no face passes,
/// the crop holds for 1.5 s, may follow an upper-body box near the old target, then eases to a
/// centered fallback. Geometry is in pixels, bottom-left origin (Vision's convention).
final class FaceTracker: FaceTracking {
    // MARK: Tunables

    /// Faces shorter than this fraction of the frame height are noise and silently dropped.
    private let minFaceHeightFraction: CGFloat = 0.06
    /// Detection confidence needed: 0.5 + 0.4 * strictness (0.74 at the default 0.6).
    private let detectionConfidenceBase: Float = 0.5, detectionConfidenceSpan: Float = 0.4
    /// Landmark confidence needed: 0.3 + 0.4 * strictness (0.54 at the default 0.6).
    private let landmarkConfidenceBase: Float = 0.3, landmarkConfidenceSpan: Float = 0.4
    /// Person check: at least 35% of an 8x8 grid of points in the face box must be "person"
    /// (> 128) in the mask. The mask is refreshed every 3rd analyzed frame.
    private let personGrid = 8, minPersonCoverage: Float = 0.35, personMaskInterval = 3
    /// Self-view zone: corner rect of 30% x 35% of the frame. In auto mode a face counts as the
    /// self-view only when it is entirely inside a corner and < 35% of the largest face's area.
    private let zoneWidthFraction: CGFloat = 0.30, zoneHeightFraction: CGFloat = 0.35
    private let autoZoneAreaRatio: CGFloat = 0.35
    /// Identity crops are square, 1.3x the face box. While locked a print is reused for up to
    /// 3 analyzed frames per face.
    private let printCropScale: CGFloat = 1.3, printReuseInterval = 3
    /// Identity threshold. Distances are divided by the print's vector length so they are
    /// comparable across Vision revisions, but the typical same-person distance still varies
    /// with the video (lighting, compression, camera). So the threshold is RELATIVE: the median
    /// of recently accepted distances of her face times (1.6 - 0.5 * strictness). It is clamped
    /// to [40% of cap, cap] where cap = 0.95 - 0.25 * strictness: the floor keeps a very steady
    /// video (tiny medians) from rejecting her when she turns her head, the cap stops a slowly
    /// drifting median from accepting anyone. Until 5 distances are known, the cap is used.
    private let relativeBase: Float = 1.6, relativeSpan: Float = 0.5
    private let capBase: Float = 0.95, capSpan: Float = 0.25, floorFraction: Float = 0.4
    private let minStatsForRelative = 5, statsWindow = 31
    /// While locked, the face nearest the target is only dropped when its distance exceeds
    /// 1.5x the threshold ("clearly not her"). Before anyone is enrolled there is nothing to
    /// weigh an ignored face against, so only very close matches (half the threshold) count;
    /// a loose match here could block her forever (she must pass to get auto-enrolled).
    private let clearlyNotHerFactor: Float = 1.5, unenrolledIgnoreFraction: Float = 0.5
    /// New gallery samples must differ by more than 35% of the threshold from existing ones.
    private let diversitySpacingFraction: Float = 0.35
    /// Auto-enroll after 3 s on the same face with detection confidence >= 0.75; afterwards
    /// add a sample at most every 2 s while the match is good.
    private let autoEnrollDelay: CFTimeInterval = 3, enrollMinConfidence: Float = 0.75
    private let sampleInterval: CFTimeInterval = 2
    /// Temporal confirmation: 3 passing frames within 0.6 s, matched by IoU or center distance.
    private let confirmHits = 3, confirmWindow: CFTimeInterval = 0.6, sameFaceIoU: CGFloat = 0.3
    /// Clicks pick the face under the point or the nearest within 8% of the frame's short side.
    private let selectRadiusFraction: CGFloat = 0.08
    /// A face more than 1.5 face sizes from the previous target (per analyzed frame) is a jump.
    private let jumpDistanceInFaceSizes: CGFloat = 1.5
    private let hairShiftFraction: CGFloat = 0.10
    private let holdDuration: CFTimeInterval = 1.5, recentLockWindow: CFTimeInterval = 3
    private let centerDeadZone: CGFloat = 0.015, sizeDeadZone: CGFloat = 0.04

    // MARK: Vision requests (reused; handlers are per frame)

    private let faceRequest = VNDetectFaceRectanglesRequest()
    private let landmarksRequest = VNDetectFaceLandmarksRequest()
    private let featureRequest: VNGenerateImageFeaturePrintRequest
    private let personRequest: VNGeneratePersonSegmentationRequest = {
        let r = VNGeneratePersonSegmentationRequest()
        r.qualityLevel = .fast
        r.outputPixelFormat = kCVPixelFormatType_OneComponent8
        return r
    }()
    private let bodyRequest: VNDetectHumanRectanglesRequest = {
        let r = VNDetectHumanRectanglesRequest()
        r.upperBodyOnly = true
        return r
    }()
    private let store: IdentityStore

    // MARK: State

    private struct Candidate {
        var box: CGRect
        var confidence: Float
        var verdict: FaceCandidate.Verdict? = nil   // nil = passed every check so far
        var print: VNFeaturePrintObservation? = nil
        var printNorm: Float = 1
        var printFrame = -1                         // analyzed frame the print was made on
        var herDistance: Float? = nil               // relative distances (see thresholds)
        var ignoreDistance: Float? = nil
    }
    private struct CachedPrint { var box: CGRect; var print: VNFeaturePrintObservation; var norm: Float; var frame: Int }
    private struct Track { var box: CGRect; var hits: [CFTimeInterval] }
    private struct PersonMask { var width: Int; var height: Int; var bytes: [UInt8] }
    private struct Commands { var select: CGPoint?; var ignore: CGPoint?; var clear = false }

    /// Held for a whole `process` call and by `reset`.
    private let stateLock = NSLock()
    /// Guards the pending UI commands and the published snapshot (never held for long).
    private let sharedLock = NSLock()
    private var pending = Commands()
    private var snapshot: TrackingSnapshot?

    private var frameSize: CGSize = .zero
    private var frameIndex = 0, analyzedIndex = 0, framesSinceMask = 0
    private var targetFace: CGRect?           // non-nil while locked
    private var lastTargetBox: CGRect?        // last locked box, for the upper-body fallback
    private var lastSeen: CFTimeInterval = 0
    private var tracks: [Track] = []
    private var printCache: [CachedPrint] = []
    private var personMask: PersonMask?
    private var appliedZone: CGRect?
    private var acceptedDistances: [Float] = []
    private var enrollSince: CFTimeInterval?
    private var recentTargetPrints: [VNFeaturePrintObservation] = []
    private var lastSampleTime: CFTimeInterval = 0
    private var goalCenter: CGPoint = .zero, goalSide: CGFloat = 0
    private var smoothedCenter: CGPoint?, smoothedSide: CGFloat = 0

    init() {
        let print = VNGenerateImageFeaturePrintRequest()
        featureRequest = print
        store = IdentityStore(revision: print.revision)
        if VNDetectFaceRectanglesRequest.supportedRevisions.contains(VNDetectFaceRectanglesRequestRevision3) {
            faceRequest.revision = VNDetectFaceRectanglesRequestRevision3
        }
        framesSinceMask = personMaskInterval
    }

    // MARK: FaceTracking

    var latestSnapshot: TrackingSnapshot? {
        sharedLock.lock(); defer { sharedLock.unlock() }
        return snapshot
    }

    func selectTarget(at point: CGPoint) {
        sharedLock.lock(); pending.select = point; sharedLock.unlock()
    }

    func ignoreFace(at point: CGPoint) {
        sharedLock.lock(); pending.ignore = point; sharedLock.unlock()
    }

    func clearIdentity() {
        store.clear()
        sharedLock.lock()
        pending.clear = true
        snapshot?.identitySamples = 0
        snapshot?.ignoredSamples = 0
        sharedLock.unlock()
    }

    func reset() {
        stateLock.lock(); defer { stateLock.unlock() }
        resetState()
    }

    func process(_ pixelBuffer: CVPixelBuffer) -> FaceTrackResult {
        stateLock.lock(); defer { stateLock.unlock() }
        let size = CGSize(width: CVPixelBufferGetWidth(pixelBuffer), height: CVPixelBufferGetHeight(pixelBuffer))
        guard size.width > 0, size.height > 0 else {
            return FaceTrackResult(cropRect: CGRect(x: 0, y: 0, width: 1, height: 1), faceFound: false)
        }
        if size != frameSize { resetState(); frameSize = size }
        let now = CACurrentMediaTime()
        frameIndex &+= 1

        sharedLock.lock()
        let commands = pending
        pending = Commands()
        sharedLock.unlock()

        // Analyze every frame while searching, every 2nd while locked (or when the UI asked).
        let hasCommands = commands.select != nil || commands.ignore != nil || commands.clear
        guard targetFace == nil || frameIndex % 2 == 0 || hasCommands else {
            holdOrFallback(now)
            return makeResult()
        }
        return autoreleasepool { analyze(pixelBuffer, commands: commands, now: now) }
    }

    // MARK: Per-frame analysis

    private func analyze(_ pixelBuffer: CVPixelBuffer, commands: Commands, now: CFTimeInterval) -> FaceTrackResult {
        analyzedIndex &+= 1
        let strictness = Float(Settings.shared.strictness)
        if commands.clear { resetIdentityLearning() }
        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .up, options: [:])
        let threshold = matchThreshold(strictness)
        var list = evaluate(handler, strictness: strictness, threshold: threshold)

        if let point = commands.ignore { applyIgnore(point, &list, handler, threshold) }
        let previous = targetFace
        var chosen: Int?
        var selected = false
        if let point = commands.select, let i = applySelect(point, &list, handler, threshold, now) {
            chosen = i
            selected = true
        } else {
            chosen = chooseTarget(list, now: now)
        }

        if let i = chosen {
            let box = list[i].box
            list[i].verdict = .target
            let continuous = !selected && previous.map { distance(center(of: $0), center(of: box)) <= jumpLimit($0) } ?? false
            lock(on: box, now: now, snap: selected || previous == nil)
            tracks.removeAll()
            if !selected { learn(from: list[i], continuous: continuous, threshold: threshold, now: now) }
        } else if !list.contains(where: { $0.verdict == nil }), let head = upperBodyHead(handler, now: now) {
            lock(on: head, now: now, snap: false)
        } else {
            holdOrFallback(now)
        }
        for i in list.indices where list[i].verdict == nil { list[i].verdict = .candidate }
        printCache = list.compactMap { c in
            c.print.map { CachedPrint(box: c.box, print: $0, norm: c.printNorm, frame: c.printFrame) }
        }
        let result = makeResult()
        publish(list, result: result)
        return result
    }

    /// Runs checks 1-5 on every face in the frame.
    private func evaluate(_ handler: VNImageRequestHandler, strictness s: Float, threshold: Float) -> [Candidate] {
        // 1. Detection.
        guard (try? handler.perform([faceRequest])) != nil else { return [] }
        let w = Int(frameSize.width), h = Int(frameSize.height)
        let minConfidence = detectionConfidenceBase + detectionConfidenceSpan * s
        var list: [Candidate] = []
        var observed: [(Int, VNFaceObservation)] = []
        for face in faceRequest.results ?? [] {
            let box = VNImageRectForNormalizedRect(face.boundingBox, w, h)
            guard box.height >= frameSize.height * minFaceHeightFraction else { continue }
            var c = Candidate(box: box, confidence: face.confidence)
            if face.confidence < minConfidence { c.verdict = .rejectedNotAFace } else { observed.append((list.count, face)) }
            list.append(c)
        }

        // 2. Facial features. If the landmarks request itself fails, the check is skipped.
        if !observed.isEmpty {
            landmarksRequest.inputFaceObservations = observed.map { $0.1 }
            if (try? handler.perform([landmarksRequest])) != nil {
                let results = landmarksRequest.results ?? []
                let minLandmarks = landmarkConfidenceBase + landmarkConfidenceSpan * s
                for (i, face) in observed {
                    let match = results.max { iou($0.boundingBox, face.boundingBox) < iou($1.boundingBox, face.boundingBox) }
                    let ok = match.map { m -> Bool in
                        guard iou(m.boundingBox, face.boundingBox) > 0.5, let l = m.landmarks else { return false }
                        return l.confidence >= minLandmarks && l.leftEye != nil && l.rightEye != nil && l.nose != nil
                    } ?? false
                    if !ok { list[i].verdict = .rejectedNotAFace }
                }
            }
        }

        // 3. Person. Segmentation is refreshed at most every 3rd analyzed frame; on failure, skipped.
        framesSinceMask += 1
        if list.contains(where: { $0.verdict == nil }) {
            if framesSinceMask >= personMaskInterval {
                personMask = segmentPeople(handler)
                framesSinceMask = 0
            }
            if let mask = personMask {
                for i in list.indices where list[i].verdict == nil && personCoverage(list[i].box, mask) < minPersonCoverage {
                    list[i].verdict = .rejectedNoPerson
                }
            }
        }

        // 4. Self-view zone.
        let zoneSetting = Settings.shared.selfViewZone
        appliedZone = zoneRect(zoneSetting)
        var referenceArea = list.filter { $0.verdict == nil }.map { area($0.box) }.max() ?? 0
        if let t = targetFace { referenceArea = max(referenceArea, area(t)) }
        for i in list.indices where list[i].verdict == nil {
            let b = list[i].box
            let inZone = appliedZone.map { $0.contains(center(of: b)) }
                ?? (zoneSetting == .auto && isInCorner(b) && area(b) < referenceArea * autoZoneAreaRatio)
            if inZone { list[i].verdict = .rejectedSelfView }
        }

        // 5. Identity. A face that can't be printed passes (nothing to compare).
        for i in list.indices where list[i].verdict == nil {
            attachPrint(&list[i], handler, reuse: targetFace != nil)
            let c = list[i]
            // Closer to an ignored face than to her (or, before enrollment, a close match) = ignored.
            if let ign = c.ignoreDistance, c.herDistance.map({ ign < $0 }) ?? (ign <= threshold * unenrolledIgnoreFraction) {
                list[i].verdict = .rejectedSelfView
            } else if let her = c.herDistance, her > (isNearTarget(c.box) ? threshold * clearlyNotHerFactor : threshold) {
                list[i].verdict = .rejectedNotHer
            }
        }
        return list
    }

    // MARK: Checks

    private func segmentPeople(_ handler: VNImageRequestHandler) -> PersonMask? {
        guard (try? handler.perform([personRequest])) != nil,
              let buffer = personRequest.results?.first?.pixelBuffer else { return nil }
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeight(buffer)
        guard w > 0, h > 0 else { return nil }
        let rowBytes = CVPixelBufferGetBytesPerRow(buffer)
        var bytes = [UInt8](repeating: 0, count: w * h)
        bytes.withUnsafeMutableBytes { dst in
            for y in 0..<h { memcpy(dst.baseAddress! + y * w, base + y * rowBytes, w) }
        }
        return PersonMask(width: w, height: h, bytes: bytes)
    }

    /// Share of grid points inside `box` that are "person" in the mask. Mask rows run top-down.
    private func personCoverage(_ box: CGRect, _ mask: PersonMask) -> Float {
        var hits = 0
        for gy in 0..<personGrid {
            for gx in 0..<personGrid {
                let nx = (box.minX + (CGFloat(gx) + 0.5) / CGFloat(personGrid) * box.width) / frameSize.width
                let ny = (box.minY + (CGFloat(gy) + 0.5) / CGFloat(personGrid) * box.height) / frameSize.height
                let mx = min(max(Int(nx * CGFloat(mask.width)), 0), mask.width - 1)
                let my = min(max(Int((1 - ny) * CGFloat(mask.height)), 0), mask.height - 1)
                if mask.bytes[my * mask.width + mx] > 128 { hits += 1 }
            }
        }
        return Float(hits) / Float(personGrid * personGrid)
    }

    /// The fixed self-view rect in pixels, or nil for `.auto` / `.none`.
    private func zoneRect(_ zone: SelfViewZone) -> CGRect? {
        let zw = frameSize.width * zoneWidthFraction, zh = frameSize.height * zoneHeightFraction
        let right = frameSize.width - zw, top = frameSize.height - zh
        switch zone {
        case .topLeft: return CGRect(x: 0, y: top, width: zw, height: zh)
        case .topRight: return CGRect(x: right, y: top, width: zw, height: zh)
        case .bottomLeft: return CGRect(x: 0, y: 0, width: zw, height: zh)
        case .bottomRight: return CGRect(x: right, y: 0, width: zw, height: zh)
        case .auto, .none: return nil
        }
    }

    private func isInCorner(_ face: CGRect) -> Bool {
        let zw = frameSize.width * zoneWidthFraction, zh = frameSize.height * zoneHeightFraction
        let leftOrRight = face.maxX <= zw || face.minX >= frameSize.width - zw
        let bottomOrTop = face.maxY <= zh || face.minY >= frameSize.height - zh
        return leftOrRight && bottomOrTop
    }

    // MARK: Identity

    /// Gives the candidate a feature print (reused from recent frames while locked, else new)
    /// and its relative distances to both galleries.
    private func attachPrint(_ c: inout Candidate, _ handler: VNImageRequestHandler, reuse: Bool) {
        if reuse, let cached = printCache.first(where: { iou($0.box, c.box) > sameFaceIoU && analyzedIndex - $0.frame < printReuseInterval }) {
            c.print = cached.print
            c.printNorm = cached.norm
            c.printFrame = cached.frame
        } else if let print = featurePrint(around: c.box, handler) {
            c.print = print
            c.printNorm = IdentityStore.norm(of: print)
            c.printFrame = analyzedIndex
        }
        guard let print = c.print else { return }
        let d = store.distances(to: print)
        c.herDistance = d.her.map { $0 / c.printNorm }
        c.ignoreDistance = d.ignored.map { $0 / c.printNorm }
    }

    /// Feature print of a square region 1.3x the face box (Vision crops via regionOfInterest).
    private func featurePrint(around box: CGRect, _ handler: VNImageRequestHandler) -> VNFeaturePrintObservation? {
        let side = min(max(box.width, box.height) * printCropScale, min(frameSize.width, frameSize.height))
        let x = min(max(box.midX - side / 2, 0), frameSize.width - side)
        let y = min(max(box.midY - side / 2, 0), frameSize.height - side)
        featureRequest.regionOfInterest = CGRect(x: x / frameSize.width, y: y / frameSize.height,
                                                 width: side / frameSize.width, height: side / frameSize.height)
            .intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        guard (try? handler.perform([featureRequest])) != nil else { return nil }
        return featureRequest.results?.first
    }

    /// See the threshold notes at the top.
    private func matchThreshold(_ s: Float) -> Float {
        let cap = capBase - capSpan * s
        guard acceptedDistances.count >= minStatsForRelative else { return cap }
        let median = acceptedDistances.sorted()[acceptedDistances.count / 2]
        return min(max(median * (relativeBase - relativeSpan * s), cap * floorFraction), cap)
    }

    private func recordAccepted(_ d: Float) {
        acceptedDistances.append(d)
        if acceptedDistances.count > statsWindow { acceptedDistances.removeFirst() }
    }

    /// Auto-enrollment and gallery upkeep for the face being followed.
    private func learn(from c: Candidate, continuous: Bool, threshold: Float, now: CFTimeInterval) {
        guard let print = c.print else { return }
        let fresh = c.printFrame == analyzedIndex
        let spacing = threshold * diversitySpacingFraction
        if store.herCount == 0 {
            if !continuous || enrollSince == nil { enrollSince = now; recentTargetPrints.removeAll() }
            if fresh {
                // Frame-to-frame distances of the same face seed the relative threshold.
                if let last = recentTargetPrints.last, let d = IdentityStore.distance(last, print), d / c.printNorm <= threshold {
                    recordAccepted(d / c.printNorm)
                }
                recentTargetPrints.append(print)
                if recentTargetPrints.count > 4 { recentTargetPrints.removeFirst() }
            }
            if let since = enrollSince, now - since >= autoEnrollDelay, c.confidence >= enrollMinConfidence {
                for sample in recentTargetPrints { store.addSample(sample, minSpacing: spacing) }
                recentTargetPrints.removeAll()
                enrollSince = nil
                lastSampleTime = now
            }
        } else if fresh, let d = c.herDistance, d <= threshold {
            recordAccepted(d)
            if now - lastSampleTime >= sampleInterval {
                store.addSample(print, minSpacing: spacing)
                lastSampleTime = now
            }
        }
    }

    // MARK: UI commands

    /// Index of the face under `point` (normalized), or the nearest within the select radius.
    private func candidateIndex(at point: CGPoint, in list: [Candidate], where allowed: (Candidate) -> Bool) -> Int? {
        let p = CGPoint(x: point.x * frameSize.width, y: point.y * frameSize.height)
        let radius = selectRadiusFraction * min(frameSize.width, frameSize.height)
        func edgeDistance(_ r: CGRect) -> CGFloat {
            hypot(max(r.minX - p.x, 0, p.x - r.maxX), max(r.minY - p.y, 0, p.y - r.maxY))
        }
        return list.indices.filter { allowed(list[$0]) && edgeDistance(list[$0].box) <= radius }.min {
            let a = list[$0].box, b = list[$1].box
            return (edgeDistance(a), distance(center(of: a), p)) < (edgeDistance(b), distance(center(of: b), p))
        }
    }

    /// "This is her": re-enrolls her from this face and locks onto it.
    private func applySelect(_ point: CGPoint, _ list: inout [Candidate], _ handler: VNImageRequestHandler,
                             _ threshold: Float, _ now: CFTimeInterval) -> Int? {
        guard let i = candidateIndex(at: point, in: list, where: { $0.verdict != .rejectedNotAFace }) else { return nil }
        if list[i].printFrame != analyzedIndex { attachPrint(&list[i], handler, reuse: false) }
        guard let print = list[i].print else { return nil }
        resetIdentityLearning()
        store.replaceHer(with: print)
        store.removeIgnored(near: print, within: threshold)
        list[i].herDistance = 0
        list[i].ignoreDistance = nil
        lastSampleTime = now
        return i
    }

    /// "Ignore this face": stores it in the ignore gallery, removes look-alike samples from her
    /// gallery (in case it was auto-enrolled by mistake) and drops the lock if it was the target.
    private func applyIgnore(_ point: CGPoint, _ list: inout [Candidate], _ handler: VNImageRequestHandler, _ threshold: Float) {
        guard let i = candidateIndex(at: point, in: list, where: { _ in true }) else { return }
        if list[i].print == nil { attachPrint(&list[i], handler, reuse: false) }
        guard let print = list[i].print else { return }
        store.addIgnored(print)
        store.removeHer(near: print, within: threshold)
        let box = list[i].box
        list[i].verdict = .rejectedSelfView
        tracks.removeAll { iou($0.box, box) > sameFaceIoU }
        if let t = targetFace, iou(t, box) > sameFaceIoU {
            targetFace = nil
            lastTargetBox = nil
            enrollSince = nil
            recentTargetPrints.removeAll()
        }
    }

    // MARK: Target selection

    private func chooseTarget(_ list: [Candidate], now: CFTimeInterval) -> Int? {
        let passing = list.indices.filter { list[$0].verdict == nil }
        let enrolled = store.herCount > 0
        let byIdentity: (Int, Int) -> Bool = { (list[$0].herDistance ?? .infinity) < (list[$1].herDistance ?? .infinity) }
        let byArea: (Int, Int) -> Bool = { self.area(list[$0].box) < self.area(list[$1].box) }

        if let previous = targetFace {
            // Locked: follow the face nearest the previous target. If even that one jumped far away,
            // switch only to an identity-verified face; without an identity, hold and let the lock
            // expire so the other face has to pass temporal confirmation like any new face.
            let pc = center(of: previous)
            guard let nearest = passing.min(by: { distance(center(of: list[$0].box), pc) < distance(center(of: list[$1].box), pc) })
            else { return nil }
            guard distance(center(of: list[nearest].box), pc) > jumpLimit(previous) else { return nearest }
            return enrolled ? passing.min(by: byIdentity) : nil
        }

        // Searching: a face must pass on `confirmHits` analyzed frames within `confirmWindow`.
        tracks = tracks.compactMap { t in
            let hits = t.hits.filter { now - $0 <= confirmWindow }
            return hits.isEmpty ? nil : Track(box: t.box, hits: hits)
        }
        var used = Set<Int>()
        var confirmed: [Int] = []
        for i in passing {
            let box = list[i].box
            if let t = tracks.indices.first(where: { !used.contains($0) && isSameFace(tracks[$0].box, box) }) {
                used.insert(t)
                tracks[t].box = box
                tracks[t].hits.append(now)
                if tracks[t].hits.count >= confirmHits { confirmed.append(i) }
            } else {
                tracks.append(Track(box: box, hits: [now]))
                used.insert(tracks.count - 1)
            }
        }
        return enrolled ? confirmed.min(by: byIdentity) : confirmed.max(by: byArea)
    }

    /// Head estimate from an upper-body box, only to keep a current or recent (3 s) lock and only
    /// near the previous target. Never starts a new lock.
    private func upperBodyHead(_ handler: VNImageRequestHandler, now: CFTimeInterval) -> CGRect? {
        guard let previous = lastTargetBox, targetFace != nil || now - lastSeen < recentLockWindow,
              (try? handler.perform([bodyRequest])) != nil else { return nil }
        let w = Int(frameSize.width), h = Int(frameSize.height)
        let near = previous.insetBy(dx: -previous.width * 0.25, dy: -previous.height * 0.25)
        let pc = center(of: previous)
        return (bodyRequest.results ?? [])
            .map { headEstimate(fromUpperBody: VNImageRectForNormalizedRect($0.boundingBox, w, h)) }
            .filter { $0.height >= frameSize.height * minFaceHeightFraction && $0.intersects(near) }
            .min { distance(center(of: $0), pc) < distance(center(of: $1), pc) }
    }

    /// Face-sized box at the top of an upper-body box, pushed down when the body box touches the
    /// top of the frame so the visible part of the head stays centered.
    private func headEstimate(fromUpperBody body: CGRect) -> CGRect {
        let width = body.width * 0.45, height = width * 1.2
        let top = min(body.maxY, frameSize.height)
        return CGRect(x: body.midX - width / 2, y: top - height * 1.05, width: width, height: height)
    }

    // MARK: Crop and smoothing

    private func lock(on box: CGRect, now: CFTimeInterval, snap: Bool) {
        targetFace = box
        lastTargetBox = box
        lastSeen = now
        (goalCenter, goalSide) = crop(for: box)
        ease(snap: snap || smoothedCenter == nil)
    }

    /// No face this frame: hold the goal for `holdDuration`, then drop the lock and ease to a
    /// centered fallback square.
    private func holdOrFallback(_ now: CFTimeInterval) {
        if targetFace != nil, now - lastSeen >= holdDuration {
            targetFace = nil
            enrollSince = nil
            recentTargetPrints.removeAll()
        }
        if targetFace == nil {
            goalCenter = CGPoint(x: frameSize.width / 2, y: frameSize.height / 2)
            goalSide = min(frameSize.width, frameSize.height)
        }
        ease(snap: smoothedCenter == nil)
    }

    /// Square crop (center, side) in pixels for a face box, nudged up for hair.
    private func crop(for face: CGRect) -> (CGPoint, CGFloat) {
        let padding = CGFloat(max(Settings.shared.headPadding, 1.0))
        let side = min(max(face.width, face.height) * padding, min(frameSize.width, frameSize.height))
        let raw = CGPoint(x: face.midX, y: face.midY + face.height * hairShiftFraction)
        return (clampCenter(raw, side: side), side)
    }

    /// Moves the smoothed crop toward the goal with an EMA plus a dead zone against jitter.
    private func ease(snap: Bool) {
        guard !snap, let current = smoothedCenter else {
            smoothedCenter = goalCenter
            smoothedSide = goalSide
            return
        }
        let alpha = CGFloat(min(max(Settings.shared.smoothing, 0.05), 1.0))
        var next = current
        if distance(goalCenter, current) > smoothedSide * centerDeadZone {
            next.x += (goalCenter.x - current.x) * alpha
            next.y += (goalCenter.y - current.y) * alpha
        }
        if abs(goalSide - smoothedSide) > smoothedSide * sizeDeadZone {
            smoothedSide += (goalSide - smoothedSide) * alpha
        }
        smoothedSide = min(smoothedSide, min(frameSize.width, frameSize.height))
        smoothedCenter = clampCenter(next, side: smoothedSide)
    }

    private func clampCenter(_ point: CGPoint, side: CGFloat) -> CGPoint {
        let half = side / 2
        return CGPoint(x: min(max(point.x, half), frameSize.width - half),
                       y: min(max(point.y, half), frameSize.height - half))
    }

    private func makeResult() -> FaceTrackResult {
        let w = frameSize.width, h = frameSize.height
        let side = min(smoothedSide, min(w, h))
        let c = clampCenter(smoothedCenter ?? CGPoint(x: w / 2, y: h / 2), side: side)
        let nw = side / w, nh = side / h
        let nx = min(max((c.x - side / 2) / w, 0), 1 - nw)
        let ny = min(max((c.y - side / 2) / h, 0), 1 - nh)
        return FaceTrackResult(cropRect: CGRect(x: nx, y: ny, width: nw, height: nh), faceFound: targetFace != nil)
    }

    // MARK: Snapshot and state

    private func publish(_ list: [Candidate], result: FaceTrackResult) {
        let unit = CGRect(x: 0, y: 0, width: 1, height: 1)
        let candidates = list.map {
            FaceCandidate(box: normalized($0.box).intersection(unit), verdict: $0.verdict ?? .candidate,
                          confidence: $0.confidence, identityDistance: $0.herDistance)
        }
        let snap = TrackingSnapshot(frameSize: frameSize, candidates: candidates, crop: result,
                                    identitySamples: store.herCount, ignoredSamples: store.ignoredCount,
                                    selfViewZone: appliedZone.map { normalized($0) })
        sharedLock.lock(); snapshot = snap; sharedLock.unlock()
    }

    /// Forgets the lock and per-frame caches; keeps the identity and its distance statistics.
    private func resetState() {
        frameSize = .zero
        frameIndex = 0
        targetFace = nil
        lastTargetBox = nil
        lastSeen = 0
        tracks.removeAll()
        printCache.removeAll()
        personMask = nil
        framesSinceMask = personMaskInterval
        enrollSince = nil
        recentTargetPrints.removeAll()
        goalCenter = .zero
        goalSide = 0
        smoothedCenter = nil
        smoothedSide = 0
    }

    private func resetIdentityLearning() {
        acceptedDistances.removeAll()
        enrollSince = nil
        recentTargetPrints.removeAll()
        printCache.removeAll()
        lastSampleTime = 0
    }

    // MARK: Geometry helpers

    private func jumpLimit(_ box: CGRect) -> CGFloat { max(box.width, box.height) * jumpDistanceInFaceSizes }
    private func isNearTarget(_ box: CGRect) -> Bool {
        guard let t = targetFace else { return false }
        return distance(center(of: box), center(of: t)) <= jumpLimit(t)
    }
    private func isSameFace(_ a: CGRect, _ b: CGRect) -> Bool {
        iou(a, b) > sameFaceIoU || distance(center(of: a), center(of: b)) < max(a.width, a.height) * 0.5
    }
    private func normalized(_ r: CGRect) -> CGRect {
        CGRect(x: r.minX / frameSize.width, y: r.minY / frameSize.height,
               width: r.width / frameSize.width, height: r.height / frameSize.height)
    }
    private func iou(_ a: CGRect, _ b: CGRect) -> CGFloat {
        let i = a.intersection(b)
        guard !i.isNull else { return 0 }
        let inter = area(i)
        let union = area(a) + area(b) - inter
        return union > 0 ? inter / union : 0
    }
    private func area(_ r: CGRect) -> CGFloat { r.width * r.height }
    private func center(of r: CGRect) -> CGPoint { CGPoint(x: r.midX, y: r.midY) }
    private func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat { hypot(a.x - b.x, a.y - b.y) }
}
