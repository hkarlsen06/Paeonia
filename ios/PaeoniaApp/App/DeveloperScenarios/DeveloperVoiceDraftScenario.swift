#if DEBUG
  import SwiftUI

  nonisolated extension DeveloperScenario {
    static let chatVoiceReview = DeveloperScenario(
      "chat-voice-review", "Chat · a voice message before it is sent",
      "A recorded voice message in Just us with its text version, ready to play, delete or send", .localFlows
    ) { _ in DeveloperVoiceDraftScreen(transcript: "Good night, sleep well") }
    static let chatVoiceReviewEmpty = DeveloperScenario(
      "chat-voice-review-empty", "Chat · a voice message without a text version",
      "A recorded voice message in Just us, where a text version can be added", .localFlows
    ) { _ in DeveloperVoiceDraftScreen(transcript: "") }
  }

  /// "Just us" with a voice message that was recorded and not sent. Its draft is in a folder of its own,
  /// never the app's, and sending finds no server.
  struct DeveloperVoiceDraftScreen: View {
    let transcript: String
    @State private var viewModel: ThreadChatViewModel?
    @State private var folder = FileManager.default.temporaryDirectory
      .appendingPathComponent("voice-draft-scenario-\(UUID().uuidString)", isDirectory: true)

    var body: some View {
      NavigationStack {
        if let viewModel {
          ThreadChatView(viewModel: viewModel, participants: DeveloperCallFixture.participants)
        }
      }
      .task {
        guard viewModel == nil, let url = CallSound.connected.url, let audio = try? Data(contentsOf: url)
        else { return }
        let store = FileThreadChatVoiceDraftStore(directory: folder)
        let key = ThreadChatVoiceDraftKey(
          ownerUserID: DeveloperScenarioFixture.currentUserID, coupleID: DeveloperScenarioFixture.coupleID,
          subject: .couple)
        guard let writerID = store.beginEditing(key, generation: store.generation) else { return }
        let draft = ThreadChatVoiceDraft(audio: audio, durationMs: 2_000, transcript: transcript)
        _ = try? store.save(draft, for: key, generation: store.generation, writerID: writerID)
        viewModel = ThreadChatViewModel(
          subject: .couple, coupleID: DeveloperScenarioFixture.coupleID,
          participants: DeveloperCallFixture.participants, service: EmptyThreadChatService(),
          voiceDraftStore: store)
      }
      .onDisappear { try? FileManager.default.removeItem(at: folder) }
    }
  }
#endif
