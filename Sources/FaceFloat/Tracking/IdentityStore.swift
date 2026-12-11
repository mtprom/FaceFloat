import Foundation
import Vision

/// Her face samples and the "ignore this face" samples, as Vision feature prints, persisted to
/// `~/Library/Application Support/FaceFloat/identity.dat`.
///
/// Thread-safe: every method may be called from any thread. Saving is debounced and runs on a
/// background utility queue; `clear()` cancels pending saves and deletes the file.
///
/// Feature prints from different request revisions can't be compared (and differ in scale), so the
/// file stores the revision and is ignored when it doesn't match the running request's revision.
final class IdentityStore {
    /// Max samples of her face; beyond this the oldest one is replaced.
    static let herCapacity = 12
    /// Max samples of ignored faces (usually your own self-view).
    static let ignoreCapacity = 6
    /// Saves wait this long after the last change so bursts of changes write once.
    private static let saveDelay: TimeInterval = 1.0

    private let revision: Int
    private let fileURL: URL?
    private let lock = NSLock()
    private let saveQueue = DispatchQueue(label: "FaceFloat.IdentityStore.save", qos: .utility)
    private var her: [VNFeaturePrintObservation] = []
    private var ignored: [VNFeaturePrintObservation] = []
    /// Bumped on every change; a scheduled save only writes if it is still the latest.
    private var generation = 0

    init(revision: Int) {
        self.revision = revision
        fileURL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("FaceFloat", isDirectory: true)
            .appendingPathComponent("identity.dat")
        load()
    }

    var herCount: Int { lock.lock(); defer { lock.unlock() }; return her.count }
    var ignoredCount: Int { lock.lock(); defer { lock.unlock() }; return ignored.count }

    /// Smallest raw distance from `print` to her samples and to the ignored samples
    /// (nil when that gallery is empty).
    func distances(to print: VNFeaturePrintObservation) -> (her: Float?, ignored: Float?) {
        lock.lock(); defer { lock.unlock() }
        return (Self.minDistance(print, her), Self.minDistance(print, ignored))
    }

    /// Adds a sample of her face only if it differs from every stored one by more than
    /// `minSpacing` (distance relative to the print's length), keeping the gallery diverse.
    @discardableResult
    func addSample(_ print: VNFeaturePrintObservation, minSpacing: Float) -> Bool {
        var added = false
        mutate {
            if let d = Self.minDistance(print, her), d / Self.norm(of: print) <= minSpacing { return false }
            her.append(print)
            if her.count > Self.herCapacity { her.removeFirst(her.count - Self.herCapacity) }
            added = true
            return true
        }
        return added
    }

    /// "This is her": replaces all samples of her with this one.
    func replaceHer(with print: VNFeaturePrintObservation) {
        mutate { her = [print]; return true }
    }

    func addIgnored(_ print: VNFeaturePrintObservation) {
        mutate {
            ignored.append(print)
            if ignored.count > Self.ignoreCapacity { ignored.removeFirst(ignored.count - Self.ignoreCapacity) }
            return true
        }
    }

    /// Removes her samples within `within` (relative distance) of `print`.
    func removeHer(near print: VNFeaturePrintObservation, within: Float) {
        mutate { Self.remove(near: print, within: within, from: &her) }
    }

    /// Removes ignored samples within `within` (relative distance) of `print`.
    func removeIgnored(near print: VNFeaturePrintObservation, within: Float) {
        mutate { Self.remove(near: print, within: within, from: &ignored) }
    }

    /// Wipes both galleries and deletes the saved file (after any save already in progress).
    func clear() {
        lock.lock()
        her.removeAll()
        ignored.removeAll()
        generation += 1
        lock.unlock()
        guard let url = fileURL else { return }
        saveQueue.async { _ = try? FileManager.default.removeItem(at: url) }
    }

    // MARK: Feature-print math

    /// Raw Vision distance, or nil if the prints can't be compared (e.g. different revisions).
    static func distance(_ a: VNFeaturePrintObservation, _ b: VNFeaturePrintObservation) -> Float? {
        var d: Float = 0
        do { try a.computeDistance(&d, to: b) } catch { return nil }
        return d
    }

    /// Euclidean length of the print's vector. Dividing distances by it makes thresholds
    /// independent of the revision's scale (revision 2 prints are unit length, revision 1 are not).
    static func norm(of print: VNFeaturePrintObservation) -> Float {
        let count = print.elementCount
        let isDouble = print.elementType == .double
        guard print.elementType == .float || isDouble else { return 1 }
        let size = isDouble ? 8 : 4
        let data = print.data
        guard count > 0, data.count >= count * size else { return 1 }
        var sum: Double = 0
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            for i in 0..<count {
                let x = isDouble ? raw.loadUnaligned(fromByteOffset: i * 8, as: Double.self)
                                 : Double(raw.loadUnaligned(fromByteOffset: i * 4, as: Float.self))
                sum += x * x
            }
        }
        let n = Float(sum.squareRoot())
        return n > 1e-6 ? n : 1
    }

    private static func minDistance(_ print: VNFeaturePrintObservation,
                                    _ gallery: [VNFeaturePrintObservation]) -> Float? {
        gallery.compactMap { distance(print, $0) }.min()
    }

    private static func remove(near print: VNFeaturePrintObservation, within: Float,
                               from gallery: inout [VNFeaturePrintObservation]) -> Bool {
        let n = norm(of: print)
        let before = gallery.count
        gallery.removeAll { sample in distance(print, sample).map { $0 / n <= within } ?? false }
        return gallery.count != before
    }

    // MARK: Persistence

    /// Runs `body` under the lock; if it reports a change, schedules a debounced save.
    private func mutate(_ body: () -> Bool) {
        lock.lock()
        let changed = body()
        if changed { generation += 1 }
        let current = generation
        lock.unlock()
        guard changed else { return }
        saveQueue.asyncAfter(deadline: .now() + Self.saveDelay) { [weak self] in
            self?.save(ifGeneration: current)
        }
    }

    private func save(ifGeneration expected: Int) {
        lock.lock()
        guard expected == generation, let url = fileURL else { lock.unlock(); return }
        let root: NSDictionary = [
            "revision": NSNumber(value: revision),
            "her": her as NSArray,
            "ignored": ignored as NSArray,
        ]
        lock.unlock()
        do {
            let data = try NSKeyedArchiver.archivedData(withRootObject: root, requiringSecureCoding: true)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
        } catch {
            NSLog("FaceFloat: could not save identity: \(error.localizedDescription)")
        }
    }

    private func load() {
        guard let url = fileURL, let data = try? Data(contentsOf: url) else { return }
        let classes: [AnyClass] = [NSDictionary.self, NSArray.self, NSString.self, NSNumber.self,
                                   NSData.self, NSUUID.self, NSValue.self, VNFeaturePrintObservation.self]
        guard let root = (try? NSKeyedUnarchiver.unarchivedObject(ofClasses: classes, from: data)) as? NSDictionary,
              (root["revision"] as? NSNumber)?.intValue == revision else { return }
        let rev = revision
        let matches: (Any?) -> [VNFeaturePrintObservation] = { value in
            ((value as? [VNFeaturePrintObservation]) ?? []).filter { $0.requestRevision == rev }
        }
        lock.lock()
        her = Array(matches(root["her"]).suffix(Self.herCapacity))
        ignored = Array(matches(root["ignored"]).suffix(Self.ignoreCapacity))
        lock.unlock()
    }
}
