#if DEBUG
  import SwiftUI
  import UIKit

  /// The moment a new memory is saved, in the real tabs. Each one opens the form with a memory that only needs Next
  /// and Save, or the camera. The three styles take turns. In the launch arguments,
  /// `-paeonia.memories.lastMoment.v1 develop` makes the next one the print, `print` the page, and `page` the
  /// developing photo.
  nonisolated extension DeveloperScenario {
    static let memoryMoments: [DeveloperScenario] = [
      memoryMoment, memoryMomentSeveral, memoryMomentWords, memoryMomentLongNote, memoryMomentCamera,
    ]

    static let memoryMoment = moment("memory-moment", "one photo", "Press Next and Save, and the memory arrives")
    static let memoryMomentSeveral = moment(
      "memory-moment-several", "three photos", "The first is sideways, so its screen shows it whole"
    )
    static let memoryMomentWords = moment("memory-moment-words", "no photo", "The words arrive instead")
    static let memoryMomentLongNote = moment(
      "memory-moment-long-note", "no photo, long note", "The note goes on below the screen"
    )
    /// `-paeonia-scenario-camera-picture <path>` is what the camera takes.
    static let memoryMomentCamera = moment(
      "memory-moment-camera", "from the camera", "Send the picture to Memories alone, and the memory arrives"
    )

    private static func moment(_ id: String, _ title: String, _ detail: String) -> DeveloperScenario {
      DeveloperScenario(id, "Saved memory · \(title)", detail, .memories) { DeveloperPairedScenarioHost(scenario: $0) }
    }
  }

  /// Holds the photos a scenario saves, since it has no keys to store them under.
  actor DeveloperMemoryMomentPhotos: MemoryMediaImageProviding, MemoryMediaImageCacheWriting {
    static let shared = DeveloperMemoryMomentPhotos()
    private var saved: [UUID: Data] = [:]

    func cacheImageData(_ data: Data, for mediaAssetID: UUID, context _: MediaReadContext) {
      saved[mediaAssetID] = data
    }

    func imageData(for mediaAssetID: UUID?, context _: MediaReadContext) -> Data? {
      mediaAssetID.flatMap { saved[$0] }
    }
  }

  /// Opens the form in the scenarios above, and changes nothing in the others.
  struct DeveloperMemoryMomentForm: ViewModifier {
    let scenario: DeveloperScenario
    let viewModel: MemoriesViewModel

    func body(content: Content) -> some View {
      if DeveloperScenario.memoryMoments.contains(scenario) {
        content
          .environment(\.attachmentImageProvider, DeveloperMemoryMomentPhotos.shared)
          .task {
            guard scenario != .memoryMomentCamera else { return }
            while !viewModel.hasLoadedOnce, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(100)) }
            viewModel.updateDraft(DeveloperMemoryMomentFixture.draft(for: scenario))
            viewModel.isNewMemoryRequested = true
          }
      } else {
        content
      }
    }
  }

  enum DeveloperMemoryMomentFixture {
    static func viewModel(for scenario: DeveloperScenario, records: [MemoryRecord]) -> MemoriesViewModel? {
      guard DeveloperScenario.memoryMoments.contains(scenario) else { return nil }
      return MemoriesViewModel(
        memoryService: DeveloperScenarioMemoryDataService(records: records),
        operationProvider: DeveloperScenarioOperationProvider(),
        mediaImageCache: DeveloperMemoryMomentPhotos.shared, draftStore: DeveloperLocalFlowMemoryDraftStore()
      )
    }

    static func draft(for scenario: DeveloperScenario) -> MemoryDraft {
      let photos: [Data?] = switch scenario {
      case .memoryMomentWords, .memoryMomentLongNote: []
      case .memoryMomentSeveral: [photo("guess-lake"), photo("guess-harbor"), photo("oslo-cafe")]
      default: [upright("guess-lake")]
      }
      var draft = MemoryDraft(media: MemoryDraftMedia.photos(photos.compactMap(\.self)))
      if photos.isEmpty {
        let note = "Du ringte bare for å si god natt, og så ble vi sittende og snakke til klokka to. "
          + "Jeg husker ikke hva vi lo av, bare at jeg ikke ville legge på."
        draft.title = "Bare en tirsdag"
        draft.note = scenario == .memoryMomentLongNote
          ? Array(repeating: note, count: 9).joined(separator: "\n\n") : note
      } else {
        draft.title = "Hytta ved vannet"
        draft.note = "Kaffe på brygga før noen andre var våkne. Du hadde på deg genseren min."
        draft.place = MemoryPlace(
          name: "Tyrifjorden", latitude: 60.03, longitude: 10.13, city: "Hole", countryCode: "NO"
        )
      }
      draft.date = MemoryTimeline.pickerDate(forLocalDate: "2026-12-12") ?? Date()
      draft.isDateChosen = true
      return draft
    }

    private static func photo(_ name: String) -> Data? {
      Bundle.main.url(forResource: "scenario-memory-\(name)", withExtension: "jpg")
        .flatMap { try? Data(contentsOf: $0) }
    }

    /// The upright part of a sideways photo, as a phone held upright would have taken it.
    private static func upright(_ name: String) -> Data? {
      guard let image = photo(name).flatMap(UIImage.init(data:))?.cgImage else { return nil }
      let width = image.height * 3 / 4
      let frame = CGRect(x: image.width - width - 60, y: 0, width: width, height: image.height)
      return image.cropping(to: frame).flatMap { UIImage(cgImage: $0).jpegData(compressionQuality: 0.95) }
    }
  }
#endif
