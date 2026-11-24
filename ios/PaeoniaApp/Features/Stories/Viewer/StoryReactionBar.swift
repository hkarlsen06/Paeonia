import SwiftUI

/// What the viewer shows under a story for reactions: the emoji row on the partner's story,
/// and what the partner reacted with on your own. Nothing while your story is still sending,
/// because the server can't hold a reaction to a story it does not have.
struct StoryReactionBar: View {
    let story: Story
    let people: StoryPeople

    var body: some View {
        if story.isSending {
            EmptyView()
        } else if people.isOwn(story) {
            PartnerReactionLine(target: .story(story.id))
        } else {
            ReactionPickerRow(target: .story(story.id))
        }
    }
}
