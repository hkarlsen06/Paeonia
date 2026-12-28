#if DEBUG
  import SwiftUI

  /// "Send to" in the camera tab, with the chats of questions the couple answered.
  nonisolated extension DeveloperScenario {
    static let camera: [DeveloperScenario] = [cameraSendTo]

    static let cameraSendTo = DeveloperScenario(
      "camera-send-to", "Camera · Send to",
      "Just us, the story, memories and three recent questions. Nothing is ticked, and Send goes nowhere", .memories
    ) { _ in DeveloperCameraSendView() }
  }

  private struct DeveloperCameraSendView: View {
    @State private var bannerCenter = PaeoniaBannerCenter()
    @State private var camera = CameraSendDestination(
      session: nil, people: StoryPeople(currentName: "Alex", partnerName: "Robin"),
      questions: [
        CameraQuestion(id: UUID(), title: "A small moment today", date: .now),
        CameraQuestion(
          id: UUID(), title: "What do you look forward to the most this winter?", date: .now.addingTimeInterval(-86_400)),
        CameraQuestion(id: UUID(), title: "A favourite memory", date: .now.addingTimeInterval(-6 * 86_400)),
      ]
    ) { _, _, _, _ in false }

    var body: some View {
      Color.black
        .ignoresSafeArea()
        .sheet(isPresented: .constant(true)) {
          CameraSendSheet(camera: camera, isInMemories: false, isSending: false) { _ in }
            .environment(bannerCenter)
        }
        .onAppear { camera.choice = CameraSendChoice(memoryTitle: CameraSendChoice.dayTitle(.now)) }
    }
  }
#endif
