import CoreImage
import CoreImage.CIFilterBuiltins
import CoreVideo
import Vision

/// Cuts the person out of the cropped frame ("PNG sticker" look) with Vision person segmentation.
/// Not thread-safe: call from one serial queue (the overlay's render queue).
/// Returns lazy CIImages; the caller renders them with its own CIContext.
final class PersonCutout: BackgroundRemoving {
    /// Reused across frames on purpose: Vision smooths the mask over time when the
    /// same request object is reused, which reduces edge flicker.
    private let request: VNGeneratePersonSegmentationRequest = {
        let r = VNGeneratePersonSegmentationRequest()
        r.qualityLevel = .balanced          // .accurate is too slow for live video
        r.outputPixelFormat = kCVPixelFormatType_OneComponent8
        return r
    }()

    /// Latest and previous Vision masks at Vision's own resolution. Each one is backed directly
    /// by its own pixel buffer, so the lazy filter graph never chains across frames
    /// (a recursive running average of lazy CIImages would grow without bound).
    private var newestMask: CIImage?
    private var previousMask: CIImage?
    private var lastSize: CGSize = .zero
    private var frameIndex = 0

    private let newMaskWeight: Float = 0.6      // 0.6 new / 0.4 old
    private let largeInputSide: CGFloat = 720   // above this, segment only every other frame
    private let sizeTolerance: CGFloat = 0.08   // crop size jitter still counted as "same extent"
    private let bottomFadeFraction: CGFloat = 0.12

    init() {}

    func reset() {
        newestMask = nil
        previousMask = nil
        lastSize = .zero
        frameIndex = 0
    }

    func cutout(_ image: CIImage) -> CIImage? {
        let extent = image.extent
        guard !extent.isInfinite, extent.width >= 2, extent.height >= 2 else { return nil }

        // Old masks only make sense for (roughly) the same crop. The tracker's smoothed crop
        // changes size by a pixel or so per frame, so allow small jitter; reset on real jumps.
        if !sizeMatches(extent.size) { reset() }
        lastSize = extent.size
        frameIndex &+= 1

        let isLarge = max(extent.width, extent.height) > largeInputSide
        let skipSegmentation = isLarge && frameIndex % 2 == 0 && newestMask != nil
        if !skipSegmentation {
            let handler = VNImageRequestHandler(ciImage: image, options: [:])
            do { try handler.perform([request]) } catch { return nil }
            guard let buffer = request.results?.first?.pixelBuffer else { return nil }
            previousMask = newestMask
            // NSNull color space: the mask is data, not a color image; keep values untouched.
            newestMask = CIImage(cvPixelBuffer: buffer, options: [.colorSpace: NSNull()])
        }
        guard let newest = newestMask else { return nil }

        // 1. Temporal blend with the previous Vision mask, both scaled to the input extent.
        var mask = fit(newest, to: extent)
        if let previous = previousMask {
            let dissolve = CIFilter.dissolveTransition()
            dissolve.inputImage = fit(previous, to: extent)   // time 0 = old
            dissolve.targetImage = mask                        // time 1 = new
            dissolve.time = newMaskWeight
            mask = dissolve.outputImage?.cropped(to: extent) ?? mask
        }

        // 2. Clean edges: light blur (clamp first so the border doesn't fade to black),
        //    then a contrast curve so the edge is crisp but still antialiased.
        let unit = max(1, max(extent.width, extent.height) / 480)   // 1 px at a ~480 px display size
        mask = mask.clampedToExtent()
            .applyingGaussianBlur(sigma: Double(1.25 * unit))
            .cropped(to: extent)
        mask = contrast(mask, gain: 2.2)

        // 3. Person over transparent, bottom faded so cut-off shoulders don't end in a hard line.
        let fade = bottomFade(for: extent)
        guard let person = blend(image, mask: multiply(mask, fade), extent: extent) else { return nil }
        guard Settings.shared.cutoutOutline else { return person }

        // 4. Optional sticker outline: white fill under a dilated copy of the mask.
        let dilate = CIFilter.morphologyMaximum()
        dilate.inputImage = mask.clampedToExtent()
        dilate.radius = Float(3.5 * unit)
        guard let dilated = dilate.outputImage?.cropped(to: extent),
              let white = blend(CIImage(color: .white).cropped(to: extent),
                                mask: multiply(dilated, fade), extent: extent)
        else { return person }
        return person.composited(over: white).cropped(to: extent)
    }

    // MARK: - Helpers

    private func sizeMatches(_ size: CGSize) -> Bool {
        guard lastSize.width > 0, lastSize.height > 0 else { return true }
        return abs(size.width - lastSize.width) / lastSize.width <= sizeTolerance
            && abs(size.height - lastSize.height) / lastSize.height <= sizeTolerance
    }

    /// Scales a mask (x and y independently) so it exactly covers `extent`.
    private func fit(_ mask: CIImage, to extent: CGRect) -> CIImage {
        let m = mask.extent
        let t = CGAffineTransform(translationX: extent.minX, y: extent.minY)
            .scaledBy(x: extent.width / m.width, y: extent.height / m.height)
            .translatedBy(x: -m.minX, y: -m.minY)
        return mask.transformed(by: t)
    }

    /// Steepens the mask around 0.5: v -> clamp((v - 0.5) * gain + 0.5, 0, 1).
    private func contrast(_ mask: CIImage, gain k: CGFloat) -> CIImage {
        let bias = 0.5 - 0.5 * k
        let matrix = CIFilter.colorMatrix()
        matrix.inputImage = mask
        matrix.rVector = CIVector(x: k, y: 0, z: 0, w: 0)
        matrix.gVector = CIVector(x: 0, y: k, z: 0, w: 0)
        matrix.bVector = CIVector(x: 0, y: 0, z: k, w: 0)
        matrix.aVector = CIVector(x: 0, y: 0, z: 0, w: 1)
        matrix.biasVector = CIVector(x: bias, y: bias, z: bias, w: 0)
        let clamp = CIFilter.colorClamp()
        clamp.inputImage = matrix.outputImage
        clamp.minComponents = CIVector(x: 0, y: 0, z: 0, w: 0)
        clamp.maxComponents = CIVector(x: 1, y: 1, z: 1, w: 1)
        return clamp.outputImage?.cropped(to: mask.extent) ?? mask
    }

    /// Black at the bottom edge rising to white at `bottomFadeFraction` of the height.
    private func bottomFade(for extent: CGRect) -> CIImage {
        let gradient = CIFilter.linearGradient()
        gradient.point0 = CGPoint(x: extent.minX, y: extent.minY)
        gradient.point1 = CGPoint(x: extent.minX, y: extent.minY + extent.height * bottomFadeFraction)
        gradient.color0 = CIColor.black
        gradient.color1 = CIColor.white
        return (gradient.outputImage ?? CIImage(color: .white)).cropped(to: extent)
    }

    private func multiply(_ mask: CIImage, _ other: CIImage) -> CIImage {
        let f = CIFilter.multiplyCompositing()
        f.inputImage = other
        f.backgroundImage = mask
        return f.outputImage?.cropped(to: mask.extent) ?? mask
    }

    /// `foreground` where the mask is white, fully transparent elsewhere (premultiplied).
    private func blend(_ foreground: CIImage, mask: CIImage, extent: CGRect) -> CIImage? {
        let f = CIFilter.blendWithMask()
        f.inputImage = foreground
        f.backgroundImage = CIImage(color: .clear).cropped(to: extent)
        f.maskImage = mask
        return f.outputImage?.cropped(to: extent)
    }
}
