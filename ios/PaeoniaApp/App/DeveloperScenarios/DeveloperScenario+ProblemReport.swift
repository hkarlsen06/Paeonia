#if DEBUG
  import SwiftUI
  import UIKit

  /// Report a problem: nothing sent yet, and a draft with screenshots above earlier reports, one
  /// with a new reply. Each opens the real `ProblemReportView` with an in-memory gateway.
  nonisolated extension DeveloperScenario {
    static let problemReports: [DeveloperScenario] = [problemReportEmpty, problemReportHistory]

    static let problemReportEmpty = DeveloperScenario(
      "problem-report-empty", "Report a problem · first time", "Nothing sent yet, with the field ready to type",
      .settings
    ) { _ in DeveloperProblemReportScreen(fixture: .empty) }
    static let problemReportHistory = DeveloperScenario(
      "problem-report-history", "Report a problem · reply",
      "A draft with two screenshots, above earlier reports where one has a new reply", .settings
    ) { _ in DeveloperProblemReportScreen(fixture: .history) }
  }

  enum DeveloperProblemReportFixture {
    case empty
    case history

    var reports: [ProblemReport] {
      guard self == .history else { return [] }
      let now = DeveloperScenarioFixture.now
      return [
        ProblemReport(
          id: UUID(), message: "The chat froze when I sent two photos at once. I had to close the app.",
          status: .solved, reply: "Thanks for telling us. This is fixed in the next update, out this week.",
          replySeen: false, createdAt: now.addingTimeInterval(-3 * 86_400)
        ),
        ProblemReport(
          id: UUID(), message: "The widget shows yesterday's drawing until I open the app.",
          status: .investigating, reply: nil, replySeen: true, createdAt: now.addingTimeInterval(-9 * 86_400)
        ),
      ]
    }
  }

  struct DeveloperProblemReportScreen: View {
    let fixture: DeveloperProblemReportFixture
    @State private var viewModel: ProblemReportViewModel?

    var body: some View {
      NavigationStack {
        if let viewModel {
          ProblemReportView(viewModel: viewModel)
        }
      }
      .environment(PaeoniaBannerCenter())
      .task {
        guard viewModel == nil else { return }
        let model = ProblemReportViewModel(
          gateway: DeveloperProblemReportGateway(fixed: fixture.reports),
          operations: DeveloperScenarioOperationProvider()
        )
        if fixture == .history {
          model.draft = "The streak flame stays grey after we both answered."
          await model.addScreenshots([
            DeveloperWidgetPhotoFixture.photoData(top: .systemIndigo, bottom: .systemPink),
            DeveloperWidgetPhotoFixture.photoData(top: .systemTeal, bottom: .systemOrange),
          ])
        }
        viewModel = model
      }
    }
  }

  // The gateway protocol is async, and this one answers at once.
  // swiftlint:disable async_without_await

  /// Answers from fixed data. A send succeeds and changes nothing.
  nonisolated struct DeveloperProblemReportGateway: ProblemReportGatewaying {
    let fixed: [ProblemReport]

    func reports() async throws -> [ProblemReport] { fixed }
    func send(
      reportID _: UUID,
      message _: String,
      screenshots _: [ProblemReportScreenshot],
      diagnostics _: ProblemReportDiagnostics,
      operation _: SyncClientOperation
    ) async throws {}
    func markRepliesSeen() async throws {}
  }
  // swiftlint:enable async_without_await
#endif
