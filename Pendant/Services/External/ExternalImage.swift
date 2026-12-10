import CoreGraphics
import Foundation
import ImageIO

/// A picture an external app uploaded for the capsule: PNG, or a GIF (animated or not). Decoded once into frames and the time each
/// one stays, so playing it costs nothing but picking a frame.
struct ExternalImage: Sendable {
    /// Upload limits: the image only has to fit a wing of the capsule.
    static let maxBytes = 256 * 1024
    static let maxSide = 64
    static let maxFrames = 120

    let frames: [CGImage]
    /// Seconds each frame is shown (same count as `frames`).
    let durations: [Double]

    var isAnimated: Bool { frames.count > 1 }
    /// Width over height of the (first) frame.
    var aspect: CGFloat {
        guard let first = frames.first, first.height > 0 else { return 1 }
        return CGFloat(first.width) / CGFloat(first.height)
    }
    var totalDuration: Double { durations.reduce(0, +) }

    enum Failure: Error, Equatable { case tooLarge, notAnImage, tooBig(side: Int), tooManyFrames }

    static func decode(_ data: Data) -> Result<ExternalImage, Failure> {
        guard data.count <= maxBytes else { return .failure(.tooLarge) }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return .failure(.notAnImage) }
        let count = CGImageSourceGetCount(source)
        guard count > 0 else { return .failure(.notAnImage) }
        guard count <= maxFrames else { return .failure(.tooManyFrames) }
        var frames: [CGImage] = []
        var durations: [Double] = []
        for index in 0..<count {
            guard let frame = CGImageSourceCreateImageAtIndex(source, index, nil) else { return .failure(.notAnImage) }
            let side = max(frame.width, frame.height)
            guard side <= maxSide else { return .failure(.tooBig(side: side)) }
            frames.append(frame)
            durations.append(delay(source, index))
        }
        return .success(ExternalImage(frames: frames, durations: durations))
    }

    /// The frame to show `time` seconds after the start (loops).
    func frame(at time: Double) -> CGImage {
        guard frames.count > 1, totalDuration > 0 else { return frames[0] }
        var remaining = time.truncatingRemainder(dividingBy: totalDuration)
        if remaining < 0 { remaining += totalDuration }
        for (index, duration) in durations.enumerated() {
            if remaining < duration { return frames[index] }
            remaining -= duration
        }
        return frames[frames.count - 1]
    }

    /// GIF frame delay (the unclamped value when there is one); browsers treat 0 or 0.01 s as 0.1 s, so do we.
    private static func delay(_ source: CGImageSource, _ index: Int) -> Double {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any],
              let gif = properties[kCGImagePropertyGIFDictionary] as? [CFString: Any] else { return 0.1 }
        let raw = (gif[kCGImagePropertyGIFUnclampedDelayTime] as? Double) ?? (gif[kCGImagePropertyGIFDelayTime] as? Double) ?? 0.1
        return raw < 0.02 ? 0.1 : raw
    }
}
