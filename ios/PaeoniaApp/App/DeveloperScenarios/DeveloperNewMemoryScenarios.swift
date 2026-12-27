#if DEBUG
  import ImageIO
  import SwiftUI
  import UniformTypeIdentifiers

  /// The steps of a new memory, and the page after the camera button, in the real sheet over the
  /// real view model. The photos are drawn, with the day and the spot a phone would write in them.
  nonisolated extension DeveloperScenario {
    static let newMemory: [DeveloperScenario] = [
      memoryEditor, memoryEditorPictures, memoryEditorWords, memoryEditorPlace, memoryEditorTogether, memoryCamera,
      memoryCameraUnreadable,
    ]

    static let memoryEditor = scenario("memory-editor", "photos, none yet", "The first step before any photo is picked")
    static let memoryEditorPictures = scenario("memory-editor-pictures", "photos, three", "The first step with photos")
    static let memoryEditorWords = scenario("memory-editor-words", "title and note", "The second step with photos")
    static let memoryEditorPlace = scenario(
      "memory-editor-place", "day and place", "The last step with photos taken in Bergen"
    )
    static let memoryEditorTogether = scenario(
      "memory-editor-no-photos", "title and note, no photos", "The second step without photos, where a note is required"
    )
    static let memoryCamera = scenario("memory-camera", "from the camera", "The page right after taking a photo")
    static let memoryCameraUnreadable = scenario(
      "memory-camera-unreadable", "camera photo that can't be opened", "What the camera button opens before the next photo"
    )

    private static func scenario(_ id: String, _ title: String, _ detail: String) -> DeveloperScenario {
      DeveloperScenario(id, "New memory · \(title)", detail, .memories) { DeveloperNewMemoryScenarioView(scenario: $0) }
    }
  }

  private struct DeveloperNewMemoryScenarioView: View {
    let scenario: DeveloperScenario

    @State private var viewModel = MemoriesViewModel(
      memoryService: DeveloperScenarioMemoryDataService(records: DeveloperMemoriesMapFixture.records(withPlaces: true)),
      operationProvider: DeveloperScenarioOperationProvider(),
      mediaImageCache: nil,
      draftStore: DeveloperLocalFlowMemoryDraftStore()
    )
    @State private var bannerCenter = PaeoniaBannerCenter()
    @State private var isOpen = false

    private var step: NewMemoryStep {
      switch scenario {
      case .memoryEditorWords, .memoryEditorTogether: .words
      case .memoryEditorPlace: .dayAndPlace
      default: .pictures
      }
    }

    var body: some View {
      Color.paeoniaBackgroundSecondary
        .ignoresSafeArea()
        .sheet(isPresented: $isOpen) {
          if scenario == .memoryCamera {
            CameraMemoryEditor(viewModel: viewModel)
          } else {
            NewMemoryEditor(
              viewModel: viewModel, offersCameraCopy: scenario == .memoryCameraUnreadable, opensAt: step
            )
          }
        }
        .environment(bannerCenter)
        .task {
          await viewModel.configure(
            currentUserID: DeveloperScenarioFixture.currentUserID, coupleID: DeveloperScenarioFixture.coupleID
          )
          switch scenario {
          case .memoryCamera:
            viewModel.startCameraDraft(photo: DeveloperMemoryDrawing.camera)
          case .memoryCameraUnreadable:
            viewModel.cameraCopy = .unreadable(MemoryDraft(title: "An evening by the water"))
          case .memoryEditorPictures, .memoryEditorWords, .memoryEditorPlace:
            var media = MemoryDraftMedia.photos(DeveloperMemoryDrawing.bergen)
            // `-paeonia-scenario-live-photo YES` makes the first one a Live Photo.
            if UserDefaults.standard.bool(forKey: "paeonia-scenario-live-photo"), let photo = media[0].photoData,
               let still = UIImage(data: photo)?.cgImage,
               let clip = await DeveloperLivePhotoFixture.motion(of: still) {
              media[0] = MemoryDraftMedia(content: .livePhoto(photo, motion: clip))
            }
            viewModel.updateDraft(MemoryDraft(media: media))
          default: break
          }
          isOpen = true
        }
    }
  }

  extension MemoryCamera {
    /// Stands in for the camera on a simulator, which has none or shows the Mac's webcam.
    /// `-paeonia-scenario-camera denied` turns camera access off.
    static let drawn = MemoryCamera(
      isAvailable: { true },
      requestAccess: { UserDefaults.standard.string(forKey: "paeonia-scenario-camera") != "denied" },
      viewfinder: { AnyView(DeveloperViewfinder(onCapture: $0)) }
    )
  }

  private struct DeveloperViewfinder: View {
    let onCapture: (Data) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
      Color.black
        .overlay {
          if let image = UIImage(data: DeveloperMemoryDrawing.camera) {
            Image(uiImage: image).resizable().scaledToFit().accessibilityHidden(true)
          }
        }
        .overlay(alignment: .bottom) {
          ZStack {
            Button {
              onCapture(DeveloperMemoryDrawing.camera)
              dismiss()
            } label: {
              Circle().fill(.white).frame(width: 64, height: 64)
                .padding(6)
                .overlay { Circle().stroke(.white, lineWidth: 4) }
            }
            .accessibilityLabel(Text(.memoriesEditorTakePhoto))
            .accessibilityIdentifier("scenario.camera.shutter")
            Button { dismiss() } label: { Text(.commonCancel) }
              .foregroundStyle(.white)
              .frame(maxWidth: .infinity, alignment: .leading)
              .accessibilityIdentifier("scenario.camera.cancel")
          }
          .padding(.horizontal, 24)
          .padding(.bottom, 48)
        }
    }
  }

  /// Drawn evenings, so no scenario shows a real photo of anyone.
  enum DeveloperMemoryDrawing {
    private struct Palette {
      let sky: [UIColor]
      let far: UIColor
      let near: UIColor
    }

    private static let sunset = Palette(
      sky: [color(0xF6AE87), color(0xB586B4)], far: color(0x465084), near: color(0x26305C)
    )
    private static let day = Palette(
      sky: [color(0x93BEE8), color(0xD5D9DF)], far: color(0x598463), near: color(0x2F5744)
    )
    private static let dusk = Palette(
      sky: [color(0x5B478C), color(0xC87684)], far: color(0x493459), near: color(0x261B3C)
    )

    /// What the camera button takes. Like the real one, it carries no day and no spot.
    static let camera = jpeg(sunset, size: CGSize(width: 900, height: 1_200), sunHeight: 0.36, properties: [:])

    /// Two from Bryggen and one from Fløyen, on the first Saturday of December.
    static let bergen = [
      photo(sunset, taken: "2026:12:05 15:20:00", latitude: 60.3975, longitude: 5.3245),
      photo(day, taken: "2026:12:05 12:05:00", latitude: 60.3944, longitude: 5.3433),
      photo(dusk, taken: "2026:12:05 16:40:00", latitude: 60.3975, longitude: 5.3245),
    ]

    private static func photo(_ palette: Palette, taken: String, latitude: Double, longitude: Double) -> Data {
      jpeg(palette, size: CGSize(width: 1_200, height: 1_200), properties: [
        kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: taken],
        kCGImagePropertyGPSDictionary: [
          kCGImagePropertyGPSLatitude: latitude, kCGImagePropertyGPSLatitudeRef: "N",
          kCGImagePropertyGPSLongitude: longitude, kCGImagePropertyGPSLongitudeRef: "E",
        ] as [CFString: Any],
      ])
    }

    private static func jpeg(
      _ palette: Palette, size: CGSize, sunHeight: Double = 0.22, properties: [CFString: Any]
    ) -> Data {
      let format = UIGraphicsImageRendererFormat()
      format.scale = 1
      let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
        draw(palette, size: size, sunHeight: sunHeight, in: context.cgContext)
      }
      let output = NSMutableData()
      guard let drawing = image.cgImage,
            let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil)
      else { return Data() }
      CGImageDestinationAddImage(destination, drawing, properties as CFDictionary)
      return CGImageDestinationFinalize(destination) ? output as Data : Data()
    }

    private static func draw(_ palette: Palette, size: CGSize, sunHeight: Double, in context: CGContext) {
      let sky = CGGradient(
        colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: palette.sky.map(\.cgColor) as CFArray, locations: [0, 1]
      )
      if let sky {
        context.drawLinearGradient(sky, start: .zero, end: CGPoint(x: 0, y: size.height), options: [])
      }
      context.setFillColor(color(0xFFEAC8).cgColor)
      let sun = size.width * 0.16
      context.fillEllipse(in: CGRect(x: size.width * 0.6, y: size.height * sunHeight, width: sun, height: sun))
      hill(palette.far, heights: [0.62, 0.72, 0.5], size: size, in: context)
      hill(palette.near, heights: [0.8, 0.64, 0.8], size: size, in: context)
    }

    /// `heights` are where the ridge starts, dips and ends, from the top.
    private static func hill(
      _ color: UIColor, heights: [Double], size: CGSize, in context: CGContext
    ) {
      context.setFillColor(color.cgColor)
      context.move(to: CGPoint(x: 0, y: size.height))
      context.addLine(to: CGPoint(x: 0, y: size.height * heights[0]))
      context.addCurve(
        to: CGPoint(x: size.width, y: size.height * heights[2]),
        control1: CGPoint(x: size.width * 0.35, y: size.height * heights[1]),
        control2: CGPoint(x: size.width * 0.65, y: size.height * (heights[1] - 0.2))
      )
      context.addLine(to: CGPoint(x: size.width, y: size.height))
      context.closePath()
      context.fillPath()
    }

    private static func color(_ hex: Int) -> UIColor {
      UIColor(
        red: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255, blue: Double(hex & 0xFF) / 255,
        alpha: 1
      )
    }
  }
#endif
