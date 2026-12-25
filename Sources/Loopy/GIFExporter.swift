import AVFoundation
import AppKit
import ImageIO
import UniformTypeIdentifiers

enum GIFExportError: LocalizedError {
    case invalidVideo
    case cannotCreateDestination
    case noFrames

    var errorDescription: String? {
        switch self {
        case .invalidVideo: "The video has no usable duration."
        case .cannotCreateDestination: "Could not create the GIF file."
        case .noFrames: "No frames could be read from this part of the video."
        }
    }
}

enum GIFExporter {
    static func export(
        videoURL: URL,
        outputURL: URL,
        start: Double,
        duration: Double,
        progress: @escaping (Double) -> Void
    ) async throws -> URL {
        let asset = AVURLAsset(url: videoURL)
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        guard let track = videoTracks.first else { throw GIFExportError.invalidVideo }
        let naturalSize = try await track.load(.naturalSize)
        let transform = try await track.load(.preferredTransform)
        let orientedSize = naturalSize.applying(transform)
        let sourceWidth = abs(orientedSize.width)
        let sourceHeight = abs(orientedSize.height)
        guard sourceWidth > 0, sourceHeight > 0 else { throw GIFExportError.invalidVideo }

        // Favor sharp, smooth results for short clips; automatically trade detail and
        // frame rate for a more shareable file as duration grows.
        let targetFPS: Double = duration > 8 ? 8 : duration > 4 ? 10 : 15
        let maxEdge: CGFloat = duration > 8 ? 480 : duration > 4 ? 560 : 720
        let scale = min(1, maxEdge / max(sourceWidth, sourceHeight))
        let outputSize = CGSize(width: max(1, floor(sourceWidth * scale)), height: max(1, floor(sourceHeight * scale)))
        let frameCount = max(2, min(600, Int(ceil(duration * targetFPS))))
        let delay = duration / Double(frameCount)

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = outputSize
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = CMTime(value: 1, timescale: 30)

        guard let destination = CGImageDestinationCreateWithURL(
            outputURL as CFURL,
            UTType.gif.identifier as CFString,
            frameCount,
            nil
        ) else { throw GIFExportError.cannotCreateDestination }

        let fileProperties: [CFString: Any] = [
            kCGImagePropertyGIFDictionary: [
                kCGImagePropertyGIFLoopCount: 0,
                kCGImagePropertyGIFHasGlobalColorMap: true
            ]
        ]
        CGImageDestinationSetProperties(destination, fileProperties as CFDictionary)

        for index in 0..<frameCount {
            try Task.checkCancellation()
            let seconds = start + (Double(index) / Double(frameCount)) * duration
            let time = CMTime(seconds: seconds, preferredTimescale: 600)
            let cgImage = try await generator.image(at: time).image
            let frameProperties: [CFString: Any] = [
                kCGImagePropertyGIFDictionary: [
                    kCGImagePropertyGIFDelayTime: delay,
                    kCGImagePropertyGIFUnclampedDelayTime: delay
                ]
            ]
            CGImageDestinationAddImage(destination, cgImage, frameProperties as CFDictionary)
            progress(Double(index + 1) / Double(frameCount))
        }

        guard CGImageDestinationFinalize(destination) else { throw GIFExportError.cannotCreateDestination }
        return outputURL
    }
}
