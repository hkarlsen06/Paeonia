#if DEBUG
  import Foundation
  import PencilKit
  import SwiftUI
  import UIKit

  @MainActor
  struct DeveloperWidgetScenarioView: View {
    let scenario: DeveloperScenario
    @State private var historyEditing = MediaAlternativeEditingService(
      pending: InMemoryPendingSyncOperationRepository(),
      cache: MediaAlternativeCacheUpdater(chat: InMemoryThreadChatCache(),
                                          stories: DeveloperAvatarStoriesCache(StoriesSnapshot()),
                                          daily: DeveloperLocalFlowSnapshotCache())
    )

    private var historyContext: ThreadChatContext {
      var context = ThreadChatContext(coupleID: DeveloperScenarioFixture.coupleID)
      context.participants.currentUserID = DeveloperScenarioFixture.currentUserID
      context.operationProvider = DeveloperScenarioOperationProvider()
      return context
    }

    var body: some View {
      switch scenario {
      case .widgetHistoryEmpty:
        WidgetDrawingHistoryView(
          viewModel: WidgetDrawingHistoryViewModel(
            gateway: NoOpWidgetCanvasGateway(),
            identity: WidgetSyncIdentity(
              currentUserID: DeveloperScenarioFixture.currentUserID,
              currentDisplayName: "Alex",
              partnerDisplayName: "Robin"
            )
          ),
          thumbnailLoader: NoOpWidgetRevisionThumbnailLoader()
        )
      case .widgetHistoryPopulated, .widgetHistoryFocused:
        WidgetDrawingHistoryView(
          viewModel: WidgetDrawingHistoryViewModel(
            gateway: DeveloperWidgetHistoryGateway(focused: scenario == .widgetHistoryFocused),
            identity: WidgetSyncIdentity(
              currentUserID: DeveloperScenarioFixture.currentUserID,
              currentDisplayName: "Alex",
              partnerDisplayName: "Robin"
            )
          ),
          thumbnailLoader: NoOpWidgetRevisionThumbnailLoader(),
          initialRevisionID: scenario == .widgetHistoryFocused ? DeveloperWidgetHistoryGateway.focusID : nil
        )
        .environment(\.threadChatContext, historyContext)
        .environment(\.mediaAlternativeEditingService, historyEditing)
      default:
        NavigationStack {
          WidgetDrawingView(
            partnerDisplayName: "Robin",
            viewModel: WidgetDrawingViewModel(
              authorName: "Alex",
              service: DeveloperWidgetCanvasService(
                snapshot: scenario == .widgetDrawingColors ? DeveloperColorfulDrawing.snapshot() : nil
              ),
              uploader: DeveloperWidgetCanvasUploader(),
              live: WidgetLiveDrawing(
                connection: WidgetLiveConnection(
                  coupleID: DeveloperScenarioFixture.coupleID, ticketProvider: { _ in nil }
                ),
                spot: .anyPlace
              )
            ),
            historyViewModel: WidgetDrawingHistoryViewModel(
              gateway: NoOpWidgetCanvasGateway(),
              identity: WidgetSyncIdentity(
                currentUserID: DeveloperScenarioFixture.currentUserID,
                currentDisplayName: "Alex",
                partnerDisplayName: "Robin"
              )
            ),
            historyThumbnailLoader: NoOpWidgetRevisionThumbnailLoader()
          )
        }
      }
    }
  }

  private struct DeveloperWidgetHistoryGateway: WidgetCanvasGateway {
    static let focusID = UUID(uuidString: "11111111-1111-1111-1111-111111111145") ?? UUID()
    var focused = false
    private let canvasID = UUID(uuidString: "99999999-9999-9999-9999-999999999999") ?? UUID()

    func getOrCreateCanvas() throws -> WidgetCanvasReference {
      throw WidgetCanvasGatewayError.emptyResponse
    }
    func reserveDrawingUpload(
      coupleID _: UUID, canvasID _: UUID, revisionID _: UUID,
      operation _: WidgetCanvasClientOperation
    ) throws -> MediaUploadReservation {
      throw WidgetCanvasGatewayError.emptyResponse
    }
    func uploadPayload(reservation _: MediaUploadReservation, data _: Data) throws -> String {
      throw WidgetCanvasGatewayError.emptyResponse
    }
    func finalizeDrawingUpload(
      _: WidgetDrawingFinalizeInput, operation _: WidgetCanvasClientOperation
    ) throws {
      throw WidgetCanvasGatewayError.emptyResponse
    }
    func submitRevision(
      _: WidgetDrawingRevisionSubmission, operation _: WidgetCanvasClientOperation
    ) throws -> WidgetDrawingRevisionResult {
      throw WidgetCanvasGatewayError.emptyResponse
    }
    func getCanvasState() throws -> WidgetCanvasState? {
      WidgetCanvasState(
        canvasID: canvasID,
        activeRevisionID: UUID(),
        activeRevisionAuthorUserID: DeveloperScenarioFixture.currentUserID,
        payloadMediaAssetID: UUID(),
        bounds: WidgetDrawingBounds(x: 0, y: 0, width: 260, height: 240, canvasSide: 320),
        revisionCreatedAt: DeveloperScenarioFixture.now, coupleID: DeveloperScenarioFixture.coupleID
      )
    }
    func downloadPayload(_: WidgetDrawingReference, using _: any WidgetPayloadDownloading) -> Data? { nil }
    func listRevisions(
      canvasID _: UUID, limit: Int, createdBefore: Date?, createdBeforeRevisionID _: UUID?
    ) throws -> [WidgetDrawingRevisionSummary] {
      if focused {
        var page: [WidgetDrawingRevisionSummary] = []
        for index in 0..<65 {
          let date = DeveloperScenarioFixture.now.addingTimeInterval(-Double(index + 1) * 86_400)
          if let createdBefore, date >= createdBefore { continue }
          page.append(WidgetDrawingRevisionSummary(
            revisionID: index == 45 ? Self.focusID : UUID(),
            authorUserID: DeveloperScenarioFixture.currentUserID,
            payloadMediaAssetID: UUID(), bounds: nil, createdAt: date
          ))
          if page.count == limit { break }
        }
        return page
      }
      guard createdBefore == nil else { return [] }
      return [
        revision(author: DeveloperScenarioFixture.currentUserID, age: 3_600),
        revision(author: DeveloperScenarioFixture.partnerUserID, age: 86_400),
        revision(author: DeveloperScenarioFixture.currentUserID, age: 172_800),
      ]
    }

    private func revision(author: UUID, age: TimeInterval) -> WidgetDrawingRevisionSummary {
      WidgetDrawingRevisionSummary(
        revisionID: UUID(),
        authorUserID: author,
        payloadMediaAssetID: UUID(),
        bounds: WidgetDrawingBounds(x: 10, y: 12, width: 240, height: 220, canvasSide: 320),
        createdAt: DeveloperScenarioFixture.now.addingTimeInterval(-age)
      )
    }
  }

  actor DeveloperWidgetCanvasService: WidgetCanvasManaging {
    func capturePublicationTicket(for payload: WidgetDrawingUploadPayload) -> WidgetCanvasPublicationTicket {
      WidgetCanvasPublicationTicket(
        publicationID: payload.publicationID,
        generations: WidgetCanvasGenerations(privacy: 0, publication: 0), privacyEpoch: 0
      )
    }
    func acceptPublication(_: WidgetCanvasPublicationTicket, revisionID _: UUID) {}

    private var snapshot: WidgetCanvasSnapshot?

    init(snapshot: WidgetCanvasSnapshot? = nil) {
      self.snapshot = snapshot
    }

    func loadSavedDrawing() -> Data? { snapshot?.drawingData }
    func loadSavedSnapshot() -> WidgetCanvasSnapshot? { snapshot }
    func clearForPrivacy() { snapshot = nil }
    func saveDescribedDrawing(
      _ data: Data, canvasSize: CGSize, authorName: String?, createdAt: Date,
      revisionID _: UUID?, accessibilityText: String?, publicationID _: UUID?
    ) {
      snapshot = WidgetCanvasSnapshot(
        drawingData: data, authorName: authorName, createdAt: createdAt,
        canvasSide: canvasSize.width, accessibilityText: accessibilityText
      )
    }
    func hideForPrivacy() { snapshot = nil }
  }

  /// Robin's saved drawing: a teal wave, an orange sun and a purple bird in
  /// colors from the color picker, over green grass from the palette.
  private enum DeveloperColorfulDrawing {
    static func snapshot() -> WidgetCanvasSnapshot {
      let wave = (0...40).map { step -> CGPoint in
        let x = 30 + Double(step) * 6.5
        return CGPoint(x: x, y: 190 + 18 * sin(x / 22))
      }
      let sun = (0...48).map { step -> CGPoint in
        let angle = Double(step) / 48 * 2 * .pi
        return CGPoint(x: 220 + 38 * cos(angle), y: 90 + 38 * sin(angle))
      }
      let bird = [CGPoint(x: 70, y: 90), CGPoint(x: 88, y: 78), CGPoint(x: 100, y: 92),
                  CGPoint(x: 112, y: 78), CGPoint(x: 130, y: 90)]
      let grass = (0...12).map { CGPoint(x: 30 + Double($0) * 21.5, y: $0.isMultiple(of: 2) ? 270 : 250) }
      let drawing = PKDrawing(strokes: [
        stroke(grass, color: .paeoniaSuccess),
        stroke(wave, color: UIColor(red: 0x2B / 255, green: 0xB3 / 255, blue: 0xA6 / 255, alpha: 1)),
        stroke(sun, color: UIColor(red: 0xF2 / 255, green: 0x8C / 255, blue: 0x38 / 255, alpha: 1)),
        stroke(bird, color: UIColor(red: 0x9B / 255, green: 0x4D / 255, blue: 0xCA / 255, alpha: 1)),
      ])
      return WidgetCanvasSnapshot(
        drawingData: drawing.dataRepresentation(), authorName: "Robin",
        createdAt: DeveloperScenarioFixture.now.addingTimeInterval(-3_600), canvasSide: 320
      )
    }

    private static func stroke(_ points: [CGPoint], color: UIColor) -> PKStroke {
      let controlPoints = points.enumerated().map { index, point in
        PKStrokePoint(
          location: point, timeOffset: Double(index) * 0.05, size: CGSize(width: 8, height: 8),
          opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2
        )
      }
      return PKStroke(
        ink: PKInk(.pen, color: color),
        path: PKStrokePath(controlPoints: controlPoints, creationDate: DeveloperScenarioFixture.now)
      )
    }
  }

  actor DeveloperWidgetCanvasUploader: WidgetCanvasUploading {
    func send(_: WidgetDrawingUploadPayload) -> WidgetDrawingDelivery { .delivered }
    func uploadPending(_: WidgetDrawingUploadPayload) throws {}
  }
#endif
