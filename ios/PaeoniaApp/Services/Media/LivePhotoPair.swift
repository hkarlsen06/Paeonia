import AVFoundation
import ImageIO
import UniformTypeIdentifiers

/// A photo and its clip written so the Photos app keeps them as one Live Photo. Photos pairs them
/// by an identifier in both files: in the photo's Apple maker note, and in the clip's QuickTime
/// metadata with a marker for the moment the photo shows. The memory keeps a plain JPEG and mp4,
/// so the pair is written only when someone saves it. The files go in a folder of their own in the
/// temporary folder, which `remove()` deletes.
nonisolated struct LivePhotoPair: Sendable {
    let photoURL: URL
    let clipURL: URL

    /// The maker note key Photos reads the pairing identifier from.
    private static let makerNoteIdentifierKey = "17"
    private static let stillImageTimeIdentifier = "mdta/com.apple.quicktime.still-image-time"

    /// Writing reads and copies files, so it runs off the main actor.
    @concurrent
    static func write(photo: Data, clip: URL) async throws -> LivePhotoPair {
        let identifier = UUID().uuidString
        let folder = try PrivateMediaWorkspace.directory().appendingPathComponent(identifier, isDirectory: true)
        try FileManager.default.createDirectory(
            at: folder, withIntermediateDirectories: true, attributes: [.protectionKey: FileProtectionType.complete]
        )
        let pair = LivePhotoPair(
            photoURL: folder.appendingPathComponent("photo.jpg"),
            clipURL: folder.appendingPathComponent("clip.mov")
        )
        do {
            try writePhoto(photo, identifier: identifier, to: pair.photoURL)
            try PrivateMediaWorkspace.protect(pair.photoURL)
            try await writeClip(clip, identifier: identifier, to: pair.clipURL)
            try PrivateMediaWorkspace.protect(pair.clipURL)
        } catch {
            pair.remove()
            throw error
        }
        return pair
    }

    func remove() {
        try? FileManager.default.removeItem(at: photoURL.deletingLastPathComponent())
    }

    private static func writePhoto(_ photo: Data, identifier: String, to url: URL) throws {
        guard let source = CGImageSourceCreateWithData(photo as CFData, nil),
              let destination = CGImageDestinationCreateWithURL(
                  url as CFURL, UTType.jpeg.identifier as CFString, 1, nil
              )
        else { throw LivePhotoPairError.unreadable }
        var properties = (CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]) ?? [:]
        properties[kCGImagePropertyMakerAppleDictionary] = [makerNoteIdentifierKey: identifier]
        CGImageDestinationAddImageFromSource(destination, source, 0, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw LivePhotoPairError.unreadable }
    }

    /// Copies the clip's video and sound as they are into a QuickTime file, with the identifier
    /// and a marker halfway through, where the shutter was.
    private static func writeClip(_ clip: URL, identifier: String, to url: URL) async throws {
        let asset = AVURLAsset(url: clip)
        let source = try await SourceClip(asset)
        let reader = try AVAssetReader(asset: asset)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        writer.metadata = [identifierItem(identifier)]

        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: source.format)
        videoInput.transform = source.transform
        let video = try copier(of: source.track, from: reader, to: videoInput, in: writer)
        let sound = try source.sound.map { try copier(of: $0.track, from: reader, to: AVAssetWriterInput(
            mediaType: .audio, outputSettings: nil, sourceFormatHint: $0.format
        ), in: writer) }
        let markerInput = try stillImageTimeInput()
        guard writer.canAdd(markerInput) else { throw LivePhotoPairError.unreadable }
        let marker = writer.inputMetadataReceiver(for: markerInput)

        try start(reader, writer)

        do {
            let shutter = CMTimeMultiplyByRatio(source.duration, multiplier: 1, divisor: 2)
            try await marker.append(stillImageTime(at: shutter))
            marker.finish()
            // At once, because the writer interleaves the tracks and waits for the one behind.
            async let soundCopied = sound?.copy()
            let frames = try await video.copy()
            _ = try await soundCopied
            guard frames > 0 else { throw LivePhotoPairError.unreadable }
        } catch {
            writer.cancelWriting()
            reader.cancelReading()
            throw error
        }
        await writer.finishWriting()
        guard reader.status == .completed, writer.status == .completed else {
            throw writer.error ?? reader.error ?? LivePhotoPairError.unreadable
        }
    }

    /// Asking for a provider or a receiver adds the output or the input.
    private static func copier(
        of track: AVAssetTrack, from reader: AVAssetReader, to input: AVAssetWriterInput, in writer: AVAssetWriter
    ) throws -> TrackCopy {
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        guard reader.canAdd(output), writer.canAdd(input) else { throw LivePhotoPairError.unreadable }
        return TrackCopy(samples: reader.outputProvider(for: output), receiver: writer.inputReceiver(for: input))
    }

    /// Unchecked, because each copy runs in one task only.
    private struct TrackCopy: @unchecked Sendable {
        let samples: AVAssetReaderOutput.Provider<CMReadySampleBuffer<CMSampleBuffer.DynamicContent>>
        let receiver: AVAssetWriterInput.SampleBufferReceiver

        /// Returns how many samples it copied.
        func copy() async throws -> Int {
            var count = 0
            while let sample = try await samples.next() {
                try await receiver.append(sample)
                count += 1
            }
            receiver.finish()
            return count
        }
    }

    private struct SourceClip {
        let track: AVAssetTrack
        let duration: CMTime
        let format: CMFormatDescription?
        let transform: CGAffineTransform
        let sound: (track: AVAssetTrack, format: CMFormatDescription?)?

        init(_ asset: AVURLAsset) async throws {
            guard let track = try await asset.loadTracks(withMediaType: .video).first else {
                throw LivePhotoPairError.unreadable
            }
            let (duration, formats, transform) = try await (
                asset.load(.duration), track.load(.formatDescriptions), track.load(.preferredTransform)
            )
            guard duration.isNumeric, duration > .zero else { throw LivePhotoPairError.unreadable }
            (self.track, self.duration, format, self.transform) = (track, duration, formats.first, transform)
            if let soundTrack = try await asset.loadTracks(withMediaType: .audio).first {
                sound = (soundTrack, try await soundTrack.load(.formatDescriptions).first)
            } else {
                sound = nil
            }
        }
    }

    private static func start(_ reader: AVAssetReader, _ writer: AVAssetWriter) throws {
        try reader.start()
        do {
            try writer.start()
        } catch {
            reader.cancelReading()
            throw error
        }
        writer.startSession(atSourceTime: .zero)
    }

    private static func identifierItem(_ identifier: String) -> AVMetadataItem {
        let item = AVMutableMetadataItem()
        item.keySpace = .quickTimeMetadata
        item.key = AVMetadataKey.quickTimeMetadataKeyContentIdentifier as NSString
        item.value = identifier as NSString
        item.dataType = kCMMetadataBaseDataType_UTF8 as String
        return item
    }

    private static func stillImageTime(at time: CMTime) -> AVTimedMetadataGroup {
        let item = AVMutableMetadataItem()
        item.key = "com.apple.quicktime.still-image-time" as NSString
        item.keySpace = AVMetadataKeySpace(rawValue: "mdta")
        item.value = 0 as NSNumber
        item.dataType = kCMMetadataBaseDataType_SInt8 as String
        let range = CMTimeRange(start: time, duration: CMTime(value: 1, timescale: 100))
        return AVTimedMetadataGroup(items: [item], timeRange: range)
    }

    private static func stillImageTimeInput() throws -> AVAssetWriterInput {
        let specification: [String: Any] = [
            kCMMetadataFormatDescriptionMetadataSpecificationKey_Identifier as String: stillImageTimeIdentifier,
            kCMMetadataFormatDescriptionMetadataSpecificationKey_DataType as String:
                kCMMetadataBaseDataType_SInt8 as String,
        ]
        var format: CMFormatDescription?
        CMMetadataFormatDescriptionCreateWithMetadataSpecifications(
            allocator: kCFAllocatorDefault,
            metadataType: kCMMetadataFormatType_Boxed,
            metadataSpecifications: [specification] as CFArray,
            formatDescriptionOut: &format
        )
        guard let format else { throw LivePhotoPairError.unreadable }
        return AVAssetWriterInput(mediaType: .metadata, outputSettings: nil, sourceFormatHint: format)
    }
}

nonisolated enum LivePhotoPairError: Error {
    case unreadable
}
