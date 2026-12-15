#if DEBUG
  import PencilKit
  import SwiftUI
  import UIKit

  /// The story editor over a bundled photo at four points of an edit, so its screens can be
  /// checked without a camera. Nothing is shared: the stories view model has no account.
  nonisolated extension DeveloperScenario {
    static let storyComposerPhoto = DeveloperScenario(
      "story-composer-photo", "Stories · new story with words", "The story editor over a photo with words on it",
      .localFlows
    ) { _ in DeveloperStoryEditorScreen(start: .photo) }
    static let storyComposerText = DeveloperScenario(
      "story-composer-text", "Stories · typing words on a story",
      "Words being typed, with the color row and size slider", .localFlows
    ) { _ in DeveloperStoryEditorScreen(start: .text) }
    static let storyComposerTextBox = DeveloperScenario(
      "story-composer-text-box", "Stories · a box behind the words",
      "Words being typed on a box, with the box's color row and how solid it is", .localFlows
    ) { _ in DeveloperStoryEditorScreen(start: .textBox) }
    static let storyComposerDraw = DeveloperScenario(
      "story-composer-draw", "Stories · drawing on a story", "The pen up over a photo with a heart drawn on it",
      .localFlows
    ) { _ in DeveloperStoryEditorScreen(start: .draw) }
    static let storyComposerCrop = DeveloperScenario(
      "story-composer-crop", "Stories · cropping a story", "The crop frame over the whole photo, with words on it",
      .localFlows
    ) { _ in DeveloperStoryEditorScreen(start: .crop) }
  }

  struct DeveloperStoryEditorScreen: View {
    enum Start {
      case photo
      case text
      case textBox
      case draw
      case crop
    }

    let start: Start

    @State private var model = StoryComposerModel()
    @State private var session: StoryComposerSession?
    @State private var viewModel = DeveloperAvatarFixture.storyDependencies(.unseen).viewModel

    private static let textID = UUID(uuidString: "5e0e5e0e-0000-4000-8000-000000000001") ?? UUID()
    private static let boxedTextID = UUID(uuidString: "5e0e5e0e-0000-4000-8000-000000000002") ?? UUID()
    /// The size the scenario's drawing is drawn at. The editor scales it to the frame.
    private static let referenceFrame = CGSize(width: 390, height: 694)

    var body: some View {
      ZStack {
        Color.black.ignoresSafeArea()
        if let session, model.media != nil {
          StoryEditorView(
            model: model, destination: session, partnerName: "Robin",
            explainer: start == .photo ? .storiesComposerExplainer("Robin") : nil,
            onPosted: {}, edits: edits, mode: mode, textPart: start == .textBox ? .background : .words
          )
        }
      }
      .task {
        guard let url = Bundle.main.url(forResource: "scenario-memory-bergen-bryggen", withExtension: "jpg"),
              let data = try? Data(contentsOf: url)
        else { return }
        await viewModel.configure(
          ownerUserID: DeveloperScenarioFixture.currentUserID, coupleID: DeveloperScenarioFixture.coupleID
        )
        guard !Task.isCancelled, let current = viewModel.beginComposer() else { return }
        session = current
        _ = await model.restore(.photo(data)) { current.isCurrent }
      }
      .onDisappear {
        session?.finish()
        session = nil
        model.close()
      }
    }

    private var edits: StoryEdits {
      var edits = StoryEdits(frameSize: Self.referenceFrame)
      edits.texts = [StoryTextItem(
        id: Self.textID, text: "Wish you were here", color: StoryEditorColors.white, size: 0.09,
        center: CGPoint(x: 0.5, y: 0.3)
      )]
      var box = StoryTextFill(behind: StoryEditorColors.white)
      box.opacity = 0.55
      edits.texts.append(StoryTextItem(
        id: Self.boxedTextID, text: "Day three in Bergen and it is still snowing", color: StoryEditorColors.white,
        size: 0.06, center: CGPoint(x: 0.5, y: 0.62), style: .box(box)
      ))
      switch start {
      case .photo, .text, .textBox:
        break
      case .draw:
        edits.drawing = PKDrawing(strokes: [Self.heart(center: CGPoint(x: 195, y: 470), scale: 5)])
      case .crop:
        edits.crop = CGRect(x: 0.08, y: 0.16, width: 0.84, height: 0.62)
      }
      return edits
    }

    private var mode: StoryEditorMode {
      switch start {
      case .photo: .idle
      case .text: .editingText(Self.textID)
      case .textBox: .editingText(Self.boxedTextID)
      case .draw: .drawing
      case .crop: .cropping
      }
    }

    private static func heart(center: CGPoint, scale: CGFloat) -> PKStroke {
      let points = stride(from: 0.0, through: 2 * Double.pi, by: Double.pi / 24).enumerated().map { index, angle in
        let x = 16 * pow(sin(angle), 3)
        let y = -(13 * cos(angle) - 5 * cos(2 * angle) - 2 * cos(3 * angle) - cos(4 * angle))
        return PKStrokePoint(
          location: CGPoint(x: center.x + x * scale, y: center.y + y * scale),
          timeOffset: Double(index) * 0.02, size: CGSize(width: 8, height: 8),
          opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2
        )
      }
      return PKStroke(
        ink: PKInk(.pen, color: UIColor(red: 1, green: 0.42, blue: 0.62, alpha: 1)),
        path: PKStrokePath(controlPoints: points, creationDate: DeveloperScenarioFixture.now)
      )
    }
  }
#endif
