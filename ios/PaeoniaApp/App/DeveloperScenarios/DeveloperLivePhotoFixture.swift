#if DEBUG
  import CoreImage
  @preconcurrency import LiveKitWebRTC
  import SwiftUI
  import UIKit

  /// A Live Photo clip made from a still photo, which zooms slowly in to a rising tone, written by
  /// the app's own `CallMotion` as a call's would be. Local flows and scenarios have no video to film.
  nonisolated enum DeveloperLivePhotoFixture {
    static let frameCount = 45

    /// The clip of one picture the shape of the picture.
    static func motion(of image: CGImage) async -> PreparedVideo? {
      let size = CGSize(width: image.width, height: image.height)
      let whole = CallPhotoLayout.Tile(
        video: .partner(.first), frame: CGRect(origin: .zero, size: size), cornerRadius: 0)
      return await motion(layout: CallPhotoLayout(size: size, tiles: [whole]), images: [.partner(.first): image])
    }

    /// The clip of `layout`, where the big video zooms slowly in and the others stand still.
    @concurrent
    static func motion(layout: CallPhotoLayout, images: [CallStageVideo: CGImage]) async -> PreparedVideo? {
      let sides = layout.tiles.enumerated().compactMap { index, tile -> (CallStageVideo, CallMotion.Side)? in
        guard let image = images[tile.video] else { return nil }
        let frames = index > 0
          ? [frame(image, zoom: 1, at: 0)].compactMap { $0 }
          : (0..<frameCount).compactMap { step in
            frame(image, zoom: 1 + 0.1 * CGFloat(step) / CGFloat(frameCount - 1), at: Double(step) / 15)
          }
        return (tile.video, CallMotion.Side(frames: frames, isMirrored: false))
      }
      return await CallMotion.make(
        layout: layout,
        sides: Dictionary(uniqueKeysWithValues: sides),
        moment: 0...(Double(frameCount - 1) / 15),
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
        if let still, let clip = await DeveloperLivePhotoFixture.motion(of: still) {
          await VideoFileCache.shared?.store(
            clip.fileURL,
            for: DeveloperMemoryGalleryFixture.firstPhotoMotionID, context: .init(.memory),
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

  nonisolated extension DeveloperCallFixture {
    /// The notice right after a photo of `layout` of the call `session`, with the scenarios' stills for
    /// each picture.
    @MainActor static func takenPhoto(_ layout: CallPhotoLayout, in session: CallSession?) -> CallPhotoNotice {
      let images = layout.tiles.compactMap { tile in
        DeveloperCallStills.image(for: tile.video, in: session)?.cgImage.map { (tile.video, $0) }
      }
      let thumbnail = CallPhoto.image(layout: layout, images: Dictionary(uniqueKeysWithValues: images), scale: 1)
        .flatMap(CallPhoto.thumbnail(of:))
      return .taken(id: UUID(), thumbnail: thumbnail ?? Data(), memoryID: UUID())
    }

    /// The notice after a photo of the call as it comes up with `session`, on the stage its first
    /// arrangement gives: Robin's camera big and Alex's in the corner.
    /// Scenarios build their sessions on the main actor.
    static func takenPhoto(of session: CallSession) -> CallPhotoNotice {
      let layout = CallPhotoLayout(
        stage: CallStageOrder().stage(for: session), session: session, corner: .initial, turn: .none,
        screen: CGSize(width: 393, height: 852))
      return MainActor.assumeIsolated { layout.map { takenPhoto($0, in: session) } ?? .failed }
    }
  }

  extension DeveloperCallEngine {
    func takePhoto(_ layout: CallPhotoLayout, scale _: CGFloat) {
      center?.session?.photoNotice = DeveloperCallFixture.takenPhoto(layout, in: center?.session)
    }
  }
#endif
