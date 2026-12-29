import SwiftUI

/// The camera tab: the live camera over the whole screen, with the tab bar on it. A taken or chosen
/// photo or video turns the same screen into the editor. The picture stays where it is, and the
/// editor's buttons take the tab bar's place. The xmark brings the camera and the bar back. A picture
/// sent to Memories alone opens there as a memory, and the camera waits under it.
struct CameraTabView: View {
    let model: CameraTabModel
    let isSelected: Bool
    let people: StoryPeople
    let questions: [CameraQuestion]
    let memories: MemoriesViewModel
    /// A live round, Search or another screen over the tabs.
    var isUnderScreen = false

    /// The room above and below the camera's buttons with the tab bar up. An iPad has the bar at the top.
    @State private var barRoom: StillRoom.Room?
    /// The same as measured now, also while the bar comes and goes.
    @State private var measuredRoom = StillRoom.Room(top: 0, bottom: 0)
    @State private var isBarMoving = false
    /// Changes only while this tab is in front. Another tab keeps its bar when a recording ends here, and a chat
    /// that hides the bar keeps it hidden.
    @State private var hidesTabBar = false
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.isUnderCoupleChat) private var isUnderCoupleChat
    @Environment(\.isUnderCallScreen) private var isUnderCallScreen
    @Environment(PaeoniaBannerCenter.self) private var bannerCenter

    /// Behind the app's lock the camera neither runs nor asks for access.
    private var isShowing: Bool {
        isSelected && scenePhase == .active && !AppLockModel.shared.isCovering && model.path.isEmpty
    }

    private var isCovered: Bool {
        isUnderCoupleChat || isUnderCallScreen || isUnderScreen
    }

    private var camera: some View {
        ZStack {
            Color.black
                .ignoresSafeArea()
            Color.clear
                .onGeometryChange(for: StillRoom.Room.self) {
                    StillRoom.Room(
                        top: $0.safeAreaInsets.top, bottom: $0.safeAreaInsets.bottom,
                        start: $0.frame(in: .global).minY - $0.safeAreaInsets.top
                    )
                } action: { room in
                    measuredRoom = room
                    if !isBarMoving, !model.isEditing { barRoom = room }
                }
            if let composer = model.composer, let destination = model.destination {
                if composer.media == nil {
                    StoryViewfinder(model: composer, isInFront: isShowing && !isCovered)
                        .modifier(StillRoom(room: barRoom?.starting(at: measuredRoom.start)))
                } else {
                    StoryEditorView(
                        model: composer, destination: destination,
                        partnerName: people.partnerName, isInCameraTab: true
                    )
                    .modifier(StillRoom(room: PaeoniaAppWindow.window.map {
                        StillRoom.Room(top: $0.safeAreaInsets.top, bottom: $0.safeAreaInsets.bottom)
                            .starting(at: measuredRoom.start)
                    }))
                }
            }
        }
        .environment(\.isPictureBehindStatusBar, measuredRoom.start <= 0)
        .modifier(CameraNoteLayer(note: model.note))
        .task(id: model.isEditing) {
            // Still true when the editor closes, so the way back is covered from its first frame.
            guard !model.isEditing else { return isBarMoving = true }
            guard isBarMoving else { return }
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            isBarMoving = false
            barRoom = measuredRoom
        }
        // The words being typed make room for the keyboard themselves, and the picture stays put.
        .ignoresSafeArea(.keyboard)
        .toolbarVisibility(hidesTabBar ? .hidden : .automatic, for: .tabBar)
        .onChange(of: isSelected ? model.isEditing : nil, initial: true) { _, isEditing in
            if let isEditing { hidesTabBar = isEditing }
        }
    }

    var body: some View {
        @Bindable var model = model
        NavigationStack(path: $model.path) {
            camera
                .toolbarVisibility(.hidden, for: .navigationBar)
                // On the stack itself it stays open over the app after a sign-out.
                .sheet(item: $model.sendTo) { sendTo in
                    CameraSendSheet(camera: sendTo.destination, isInMemories: sendTo.editor.isInMemories) {
                        await model.send(sendTo)
                    }
                }
                .navigationDestination(for: MemoriesDestination.self) { destination in
                    MemoryDetailView(memoryID: destination.id, currentUserID: people.currentUserID, viewModel: memories)
                        .analyticsScreen("memory_detail")
                }
        }
        .onChange(of: people, initial: true) { model.update(people: people, questions: questions) }
        .onChange(of: questions) { model.update(people: people, questions: questions) }
        .task(id: isCovered) {
            let isCovered = isCovered
            // The picture stays until the chat or the screen has slid over it.
            if isCovered, !isUnderCallScreen { try? await Task.sleep(for: .milliseconds(500)) }
            if !Task.isCancelled { model.isCovered = isCovered }
        }
        .task(id: isShowing) {
            await model.show(isShowing, banners: bannerCenter)
        }
        .onDisappear(perform: model.disappeared)
        .task(id: model.destination?.choice.opensMemory) {
            if let choice = model.destination?.choice { await model.prepareMoment(for: choice) }
        }
        .onChange(of: model.session?.isCurrent) { model.dropEndedSession() }
        // The buttons VoiceOver was on are gone, so it starts from the top of the new ones.
        .onChange(of: model.isEditing) {
            model.forgetFailedSend()
            // A photo that failed after the shutter has nothing to send.
            if !model.isEditing { model.sendTo = nil }
            AccessibilityNotification.ScreenChanged().post()
        }
        // It stays until the person taps it away or tries again.
        .onChange(of: model.hasSendFailed) { _, hasFailed in
            if hasFailed {
                bannerCenter.show(.error(message: String(localized: .cameraSendFailed)), for: .cameraSend)
            } else {
                bannerCenter.dismiss(for: .cameraSend)
            }
        }
    }
}

/// The tab bar takes its room with it over a few frames as it hides and comes back. The camera and its
/// editor swap at once, so each keeps the room it has when the bar is still, and its buttons never move.
private struct StillRoom: ViewModifier {
    nonisolated struct Room: Equatable {
        var top: CGFloat
        var bottom: CGFloat
        /// How far down the window the tab starts. The offline notice above it takes the status bar's room.
        var start: CGFloat = 0

        /// The same room once the notice has come or gone.
        @MainActor
        func starting(at newStart: CGFloat) -> Room {
            let statusBar = PaeoniaAppWindow.window?.safeAreaInsets.top ?? 0
            let change = max(0, statusBar - newStart) - max(0, statusBar - start)
            return Room(top: top + change, bottom: bottom, start: newStart)
        }
    }

    /// Nil before the bar has been measured.
    let room: Room?

    func body(content: Content) -> some View {
        content
            .safeAreaPadding(.top, room?.top ?? 0)
            .safeAreaPadding(.bottom, room?.bottom ?? 0)
            .ignoresSafeArea(.container, edges: room == nil ? [] : .vertical)
    }
}
