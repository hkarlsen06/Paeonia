#if DEBUG
  import SwiftUI
  import UIKit

  /// The full-screen viewer open on the memory gallery's photos, or on a video made by
  /// `DeveloperLivePhotoFixture`.
  @MainActor
  struct DeveloperMediaViewerScenarioView: View {
    let opensVideo: Bool

    @State private var selection: PaeoniaImageViewerSelection?

    var body: some View {
      Color.paeoniaSurfacePrimary.ignoresSafeArea()
        .paeoniaImageViewer(selection: $selection)
        .task { await open() }
    }

    private func open() async {
      let opera = Self.bundledPhoto("oslo-opera")
      if opensVideo {
        guard let still = opera?.cgImage,
              let clip = await DeveloperLivePhotoFixture.motion(partner: still, own: nil) else { return }
        let url = clip.fileURL
        let video = PaeoniaImageViewerItem(id: "video") { PaeoniaVideoFile(url: url) }
        selection = PaeoniaImageViewerSelection(items: [video], initialItemID: video.id)
        return
      }
      let items = [("oslo-opera", opera), ("oslo-cafe", Self.bundledPhoto("oslo-cafe"))]
        .compactMap { name, image in image.map { PaeoniaImageViewerItem(id: name, image: $0) } }
      selection = PaeoniaImageViewerSelection(items: items, initialItemID: "oslo-opera")
    }

    private static func bundledPhoto(_ name: String) -> UIImage? {
      Bundle.main.url(forResource: "scenario-memory-\(name)", withExtension: "jpg")
        .flatMap { UIImage(contentsOfFile: $0.path) }
    }
  }

  nonisolated extension DeveloperScenario {
    static let mediaViewerPhoto = DeveloperScenario(
      "media-viewer-photo", "Media viewer · photo", "Two memory photos open full screen", .memories
    ) { _ in DeveloperMediaViewerScenarioView(opensVideo: false) }
    static let mediaViewerVideo = DeveloperScenario(
      "media-viewer-video", "Media viewer · video", "A short video open full screen", .memories
    ) { _ in DeveloperMediaViewerScenarioView(opensVideo: true) }
  }
#endif
