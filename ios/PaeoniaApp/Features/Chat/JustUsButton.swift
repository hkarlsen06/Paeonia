import SwiftUI

/// The button beside the call button on Us that opens "Just us", drawn like a game's chat button.
/// The caller gives it its glass, as for `CallButton`.
struct JustUsButton: View {
    let action: () -> Void

    @Environment(\.threadChatContext) private var context

    var body: some View {
        if context.isAvailable {
            PartnerChatButton(
                subject: .couple, title: .chatsCoupleChatTitle, identifier: "home.justUs", action: action
            )
        }
    }
}
