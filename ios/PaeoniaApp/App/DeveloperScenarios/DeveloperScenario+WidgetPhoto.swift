#if DEBUG
  import SwiftUI
  import UIKit

  /// The photo screen: nothing on either widget, a photo on both, and a send that fails. Each opens
  /// the real `WidgetPhotoView` with an in-memory gateway, so nothing reaches the server.
  nonisolated extension DeveloperScenario {
    static let widgetPhotos: [DeveloperScenario] = [widgetPhotoEmpty, widgetPhotoBoth, widgetPhotoSendFailed]

    static let widgetPhotoEmpty = DeveloperScenario(
      "widget-photo-empty", "Widget photo · none", "Neither partner has put a photo on the other's widget", .widget
    ) { _ in DeveloperWidgetPhotoScreen(fixture: .empty) }
    static let widgetPhotoBoth = DeveloperScenario(
      "widget-photo-both", "Widget photo · both", "A photo on each partner's widget", .widget
    ) { _ in DeveloperWidgetPhotoScreen(fixture: .both) }
    static let widgetPhotoSendFailed = DeveloperScenario(
      "widget-photo-send-failed", "Widget photo · send failed",
      "Send a chosen photo: the send fails and the photo stays with a retry", .widget
    ) { _ in DeveloperWidgetPhotoScreen(fixture: .sendFails) }
  }

  enum DeveloperWidgetPhotoFixture {
    case empty
    case both
    /// Nothing sent yet, a photo already chosen, and every send fails.
    case sendFails

    static let mineAssetID = UUID(uuidString: "77777777-7777-7777-7777-777777777701") ?? UUID()
    static let theirsAssetID = UUID(uuidString: "77777777-7777-7777-7777-777777777702") ?? UUID()

    var photos: RemoteWidgetPhotos {
      guard self == .both else { return RemoteWidgetPhotos() }
      let sentAt = Date(timeIntervalSince1970: 1_795_000_000)
      return RemoteWidgetPhotos(
        fromPartner: RemoteWidgetPhoto(
          id: UUID(), mediaAssetID: Self.theirsAssetID, width: 1_200, height: 1_200, sentAt: sentAt, senderName: "Robin"
        ),
        fromMe: RemoteWidgetPhoto(
          id: UUID(), mediaAssetID: Self.mineAssetID, width: 1_200, height: 1_200, sentAt: sentAt, senderName: "Alex"
        )
      )
    }

    /// A generated picture in two tones, so the scenarios need no bundled image.
    static func photoData(top: UIColor, bottom: UIColor) -> Data {
      let side: CGFloat = 900
      let format = UIGraphicsImageRendererFormat()
      format.scale = 1
      format.opaque = true
      let image = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { context in
        top.setFill()
        context.fill(CGRect(x: 0, y: 0, width: side, height: side))
        bottom.setFill()
        context.fill(CGRect(x: 0, y: side * 0.6, width: side, height: side * 0.4))
        UIColor.white.withAlphaComponent(0.85).setFill()
        context.cgContext.fillEllipse(in: CGRect(x: side * 0.62, y: side * 0.14, width: side * 0.2, height: side * 0.2))
      }
      return image.jpegData(compressionQuality: 0.85) ?? Data()
    }
  }

  @MainActor
  struct DeveloperWidgetPhotoScreen: View {
    let fixture: DeveloperWidgetPhotoFixture
    @State private var viewModel: WidgetPhotoViewModel?

    var body: some View {
      NavigationStack {
        if let viewModel {
          WidgetPhotoView(
            viewModel: viewModel,
            partnerName: "Robin",
            partnerUserID: DeveloperScenarioFixture.partnerUserID,
            // As when it opens from the Us tab's button.
            offersHidingHomeButton: true
          )
        }
      }
      .environment(\.widgetPhotoImageProvider, DeveloperWidgetPhotoImages())
      .task {
        guard viewModel == nil else { return }
        let model = WidgetPhotoViewModel(
          ownerUserID: DeveloperScenarioFixture.currentUserID,
          coupleID: DeveloperScenarioFixture.coupleID,
          gateway: DeveloperWidgetPhotoGateway(photos: fixture.photos, sendFails: fixture == .sendFails),
          cache: DeveloperWidgetPhotoCache(),
          operations: DeveloperScenarioOperationProvider()
        )
        if fixture == .sendFails {
          let data = DeveloperWidgetPhotoFixture.photoData(top: .systemTeal, bottom: .systemGreen)
          await model.choose { data }
          await model.send()
        }
        viewModel = model
      }
    }
  }

  private struct DeveloperWidgetPhotoImages: MemoryMediaImageProviding {
    func imageData(for mediaAssetID: UUID?, context: MediaReadContext) async -> Data? {
      switch mediaAssetID {
      case DeveloperWidgetPhotoFixture.mineAssetID?:
        await MainActor.run { DeveloperWidgetPhotoFixture.photoData(top: .systemOrange, bottom: .systemBrown) }
      case DeveloperWidgetPhotoFixture.theirsAssetID?:
        await MainActor.run { DeveloperWidgetPhotoFixture.photoData(top: .systemIndigo, bottom: .systemPink) }
      default:
        nil
      }
    }
  }

  /// Keeps the photos in memory. A send puts the photo on the partner's widget, unless it fails.
  private actor DeveloperWidgetPhotoGateway: WidgetPhotoGatewaying {
    private var current: RemoteWidgetPhotos
    private let sendFails: Bool

    init(photos: RemoteWidgetPhotos, sendFails: Bool) {
      current = photos
      self.sendFails = sendFails
    }

    func photos() -> RemoteWidgetPhotos {
      current
    }

    func send(_ photo: CleanPhoto, coupleID _: UUID, attempt _: WidgetPhotoSendAttempt) throws -> UUID {
      if sendFails { throw URLError(.timedOut) }
      let assetID = UUID()
      current.fromMe = RemoteWidgetPhoto(
        id: UUID(), mediaAssetID: assetID, width: photo.width, height: photo.height, sentAt: .now, senderName: "Alex"
      )
      return assetID
    }

    func remove(operation _: SyncClientOperation) {
      current.fromMe = nil
    }
  }

  private actor DeveloperWidgetPhotoCache: WidgetPhotoCaching {
    private var stored: [UUID: RemoteWidgetPhotos] = [:]

    func photos(ownerUserID: UUID) -> RemoteWidgetPhotos? { stored[ownerUserID] }
    func save(_ photos: RemoteWidgetPhotos, ownerUserID: UUID) { stored[ownerUserID] = photos }
    func beginFetch() -> Int { 0 }
    func saveFetched(_ photos: RemoteWidgetPhotos, ownerUserID: UUID, ticket _: Int) -> Bool {
      stored[ownerUserID] = photos
      return true
    }
    func clearAll() { stored = [:] }
  }
#endif
