#if DEBUG
  import CoreImage
  @preconcurrency import LiveKitWebRTC
  import SwiftUI
  import UIKit

  /// A Live Photo clip made from a still photo, which zooms slowly in to a rising tone, written by
  /// the app's own `CallMotion` as a call's would be. Local flows and scenarios have no video to film.
  nonisolated enum DeveloperLivePhotoFixture {
    static let frameCount = 45

    @concurrent
    static func motion(
      partner: CGImage, own: CGImage?, corner: CallPreviewCorner = .initial
    ) async -> PreparedVideo? {
      let partnerFrames = (0..<frameCount).compactMap { index in
        frame(partner, zoom: 1 + 0.1 * CGFloat(index) / CGFloat(frameCount - 1), at: Double(index) / 15)
      }
      let ownFrames = own.flatMap { frame($0, zoom: 1, at: 0) }.map { [$0] }
      return await CallMotion.make(
        partner: CallMotion.Side(frames: partnerFrames, isMirrored: false),
        own: ownFrames.map { CallMotion.Side(frames: $0, isMirrored: false) },
        corner: corner,
        sound: tone,
        within: CallMotion.writingLimit
      )
    }

    /// A soft rising tone for the clip's sound, starting with the first frame.
    private static var tone: CallSoundHistory.Piece {
      let rate = CallSoundHistory.sampleRate
      let count = Int(Double(frameCount) / 15 * rate)
      let samples = (0..<count).map { index -> Float in
        let time = Double(index) / rate
        let fade = min(1, time / 0.2, (Double(count) / rate - time) / 0.2)
        return Float(0.2 * fade * sin(2 * .pi * (330 + 40 * time) * time))
      }
      return CallSoundHistory.Piece(start: 0, samples: samples)
    }

    private static func frame(_ image: CGImage, zoom: CGFloat, at time: TimeInterval) -> CallFrameHistory.Frame? {
      let scale = min(1, CGFloat(CallMotion.longerSide) / CGFloat(max(image.width, image.height)))
      let width = Int(CGFloat(image.width) * scale) & ~1
      let height = Int(CGFloat(image.height) * scale) & ~1
      var buffer: CVPixelBuffer?
      let attributes = [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary
      CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, attributes, &buffer)
      guard let buffer else { return nil }
      let picture = CIImage(cgImage: image).transformed(by: CGAffineTransform(scaleX: scale * zoom, y: scale * zoom))
      let centred = picture.transformed(by: CGAffineTransform(
        translationX: (CGFloat(width) - picture.extent.width) / 2,
        y: (CGFloat(height) - picture.extent.height) / 2
      ))
      CIContext().render(centred, to: buffer)
      return CallFrameHistory.Frame(time: time, buffer: buffer, rotation: ._0)
    }
  }

  /// The memory's screen with its first photo a Live Photo, whose clip plays once as it shows.
  @MainActor
  struct DeveloperLivePhotoScenarioView: View {
    @State private var isReady = false

    var body: some View {
      Group {
        if isReady {
          DeveloperMemoryDetailScenarioView(livePhotoMotionID: DeveloperMemoryGalleryFixture.firstPhotoMotionID)
        } else {
          Color.paeoniaSurfacePrimary.ignoresSafeArea()
        }
      }
      .task {
        let still = Bundle.main.url(forResource: "scenario-memory-bergen-bryggen", withExtension: "jpg")
          .flatMap { UIImage(contentsOfFile: $0.path)?.cgImage }
        if let still, let clip = await DeveloperLivePhotoFixture.motion(partner: still, own: nil) {
          await VideoFileCache.shared?.store(
            clip.fileURL,
            for: DeveloperMemoryGalleryFixture.firstPhotoMotionID,
            privacyGeneration: VideoFileCache.shared?.privacyGeneration ?? 0
          )
          try? FileManager.default.removeItem(at: clip.fileURL)
        }
        isReady = true
      }
    }
  }

  nonisolated extension DeveloperScenario {
    static let memoryLivePhoto = DeveloperScenario(
      "memory-live-photo", "Memory · Live Photo from a call",
      "A memory whose first photo moves: the Live badge, a play as it shows, and press and hold", .memories
    ) { _ in DeveloperLivePhotoScenarioView() }
  }
#endif
