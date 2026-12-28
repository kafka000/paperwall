import AVFoundation
import CryptoKit
import Foundation

extension Library {
    static let imageTypes: Set = ["png", "jpg", "jpeg", "webp", "heic", "avif", "tiff"]
    /// The formats macOS plays by itself.
    static let videoTypes: Set = ["mp4", "mov", "m4v"]

    /// What a file is shown as, or nil when it doesn't belong on the wall.
    public static func kind(ofType type: String) -> ItemKind? {
        let type = type.lowercased()
        if pageTypes.contains(type) { return .page }
        if imageTypes.contains(type) { return .image }
        if type == "gif" { return .gif }
        return videoTypes.contains(type) ? .video : nil
    }

    /// Identifies a file by its content, so copies are recognized whatever they are called.
    /// Large videos are sampled at the start, middle and end, because reading gigabytes would hold up a scan.
    static func fingerprint(_ url: URL, kind: ItemKind) throws -> String {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        let part = 4 << 20
        guard kind == .video, data.count > part * 8 else { return hex(SHA256.hash(data: data)) }
        var hash = SHA256()
        for start in [0, data.count / 2, data.count - part] { hash.update(data: data[start..<(start + part)]) }
        return "video:\(data.count):" + hex(hash.finalize())
    }

    /// Seconds of video, or 0 when it can't be read.
    @concurrent
    static func duration(of url: URL) async -> Double {
        let time = try? await AVURLAsset(url: url).load(.duration)
        return time.flatMap { $0.seconds.isFinite ? $0.seconds : nil } ?? 0
    }

    /// Frames spread over a video, in order.
    @concurrent
    static func frames(of url: URL, at places: [Double], maxPixels: Int) async -> [CGImage] {
        let asset = AVURLAsset(url: url)
        guard let length = try? await asset.load(.duration).seconds, length.isFinite else { return [] }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxPixels, height: maxPixels)
        // Close enough is fine, and much faster than decoding the exact frame.
        generator.requestedTimeToleranceBefore = CMTime(seconds: 1, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 1, preferredTimescale: 600)
        var frames: [CGImage] = []
        for place in places {
            if Task.isCancelled { break }
            if let frame = try? await generator.image(at: CMTime(seconds: length * place, preferredTimescale: 600)).image { frames.append(frame) }
        }
        return frames
    }

    /// An early frame with something in it. Many videos open on black or a plain title card.
    @concurrent
    static func poster(of url: URL) async -> CGImage? {
        var first: CGImage?
        for place in [0.04, 0.15, 0.35, 0.6] {
            guard let frame = await frames(of: url, at: [place], maxPixels: 1000).first else { continue }
            if !isPlain(frame) { return frame }
            first = first ?? frame
        }
        return first
    }

    /// Whether an image is close to a single color.
    static func isPlain(_ image: CGImage) -> Bool {
        let side = 24
        var pixels = [UInt8](repeating: 0, count: side * side)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side,
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drawn else { return false }
        let mean = pixels.reduce(0.0) { $0 + Double($1) } / Double(pixels.count)
        return pixels.reduce(0.0) { $0 + abs(Double($1) - mean) } / Double(pixels.count) < 5
    }
}
