import AVFoundation
import Foundation
#if canImport(PencilKit)
import PencilKit
#endif

/// Authentication establishes who supplied the file. Check the actual stream too,
/// before a player or renderer uses its dimensions or allocates a large buffer.
package nonisolated enum EncryptedMediaPlayback {
    package static func validateVoice(_ data: Data, durationMs: Int?) throws {
        guard let durationMs, let audio = try? AVAudioPlayer(data: data, fileTypeHint: AVFileType.m4a.rawValue),
              (1...2).contains(audio.numberOfChannels), (8_000...96_000).contains(audio.format.sampleRate),
              audio.duration > 0, audio.duration <= 61.5,
              abs(audio.duration * 1_000 - Double(durationMs)) <= 500 else {
            throw ContentProtectionError.malformed
        }
    }

    package static func validateVideo(
        at url: URL, metadata: EncryptedMediaMetadata, for item: MediaFileIdentity
    ) async throws {
        let asset = AVURLAsset(url: url)
        guard let width = metadata.width, let height = metadata.height, let durationMs = metadata.durationMs,
              try await asset.load(.isPlayable), !(try await asset.load(.hasProtectedContent)) else {
            throw ContentProtectionError.malformed
        }
        let duration = try await asset.load(.duration).seconds
        let video = try await asset.loadTracks(withMediaType: .video)
        // Container rounding may disagree with the descriptor, but cannot extend the playback limit.
        let maximum = Double(EncryptedMediaMetadata.videoDurationLimitMs(for: item))
        guard duration > 0, duration * 1_000 <= maximum, abs(duration * 1_000 - Double(durationMs)) <= 500,
              video.count == 1, let track = video.first,
              try await asset.loadTracks(withMediaType: .audio).count <= 1 else {
            throw ContentProtectionError.malformed
        }
        let formats = try await track.load(.formatDescriptions)
        let frameRate = try await track.load(.nominalFrameRate)
        let size = try await track.load(.naturalSize)
        guard (0...240).contains(frameRate), size.width == CGFloat(width), size.height == CGFloat(height),
              !formats.isEmpty, formats.count <= 4 else { throw ContentProtectionError.malformed }
        for format in formats {
            let codec = CMFormatDescriptionGetMediaSubType(format)
            let dimensions = CMVideoFormatDescriptionGetDimensions(format)
            guard codec == kCMVideoCodecType_HEVC || codec == kCMVideoCodecType_H264,
                  Int(dimensions.width) == width, Int(dimensions.height) == height else {
                throw ContentProtectionError.malformed
            }
        }
        try Task.checkCancellation()
    }

    package static func validateDrawing(_ data: Data) throws {
        #if canImport(PencilKit)
        let drawing = try PKDrawing(data: data)
        let strokes = drawing.strokes
        if strokes.isEmpty { return }
        guard strokes.count <= 5_000 else { throw ContentProtectionError.malformed }
        var remaining = 200_000
        for stroke in strokes {
            guard stroke.path.count <= remaining else { throw ContentProtectionError.malformed }
            remaining -= stroke.path.count
            let box = stroke.renderBounds
            guard [box.minX, box.minY, box.maxX, box.maxY].allSatisfy({ $0.isFinite && abs($0) <= 65_536 })
            else { throw ContentProtectionError.malformed }
        }
        #endif
    }
}
