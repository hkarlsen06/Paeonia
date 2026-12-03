import UserNotifications

/// The categories the server puts in `aps.category` (`NOTIFICATION_CATEGORY` in
/// `backend/convex/lib/apns.ts`). Keep the two lists the same. `callDeclined` is the exception:
/// only the phone posts it (`CallDeclineReplyNotice`).
///
/// A category does three things:
/// - With Show Previews set to Never or When Unlocked, iOS shows the category's placeholder
///   line instead of only "Notification".
/// - A person who chose "Show details on the lock screen" gets the `detailSuffix` twin of
///   the category. It also keeps the title (who it is from and what they did) on the
///   locked screen. Nothing the partner wrote is ever in the title.
/// - It holds the buttons under the notification (`PaeoniaNotificationActionID`).
nonisolated enum PaeoniaNotificationCategory: String, CaseIterable {
    case message
    /// A missed call. It lands in the couple chat, so it takes a typed reply, but no heart,
    /// because a call row cannot take reactions.
    case call
    /// The person declined the partner's call in the system's call UI. The phone posts it
    /// itself, with two ready-made messages and a field to write one.
    case callDeclined = "call_declined"
    /// The partner asked to talk: Now, In 10 min and Tonight.
    case talk
    /// A planned call's time, with a Call button.
    case callPlan
    case drawing
    case answer
    case game
    case partner
    case reminder
    /// An update about the person's own account, such as a copy of their data being ready.
    case account

    /// Added to the id of a category for a person who chose to see details on the lock screen.
    /// Mirrors `DESCRIPTIVE_CATEGORY_SUFFIX` in `backend/convex/lib/apns.ts`.
    static let detailSuffix = ".detail"

    private var hiddenPreviewsPlaceholder: LocalizedStringResource {
        switch self {
        case .message: .notificationsHiddenPreviewMessage
        case .call: .notificationsHiddenPreviewCall
        case .callDeclined: .notificationsHiddenPreviewCallDeclined
        case .talk: .notificationsHiddenPreviewTalk
        case .callPlan: .notificationsHiddenPreviewCallPlan
        case .drawing: .notificationsHiddenPreviewDrawing
        case .answer: .notificationsHiddenPreviewAnswer
        case .game: .notificationsHiddenPreviewGame
        case .partner: .notificationsHiddenPreviewPartner
        case .reminder: .notificationsHiddenPreviewReminder
        case .account: .notificationsHiddenPreviewAccount
        }
    }

    /// A message can be answered with a typed reply or a heart, a missed call with a call back or a
    /// message to the couple chat, and a drawing with a heart. An answer, a memory or a story gets no
    /// heart here, because those are worth opening first. Every button needs an unlocked phone,
    /// so a lock screen alone cannot send as the person.
    private var actions: [UNNotificationAction] {
        switch self {
        case .message: [Self.replyAction, Self.heartAction]
        case .call: [Self.callBackAction, Self.callReplyAction]
        case .callDeclined: Self.declinedCallActions
        case .talk: Self.talkActions
        case .callPlan: [Self.callAction]
        case .drawing: [Self.heartAction]
        case .answer, .game, .partner, .reminder, .account: []
        }
    }

    private static var replyAction: UNNotificationAction {
        UNTextInputNotificationAction(
            identifier: PaeoniaNotificationActionID.reply,
            title: String(localized: .notificationsActionReply),
            options: [.authenticationRequired],
            icon: UNNotificationActionIcon(systemImageName: "arrowshape.turn.up.left"),
            textInputButtonTitle: String(localized: .notificationsActionReplySend),
            textInputPlaceholder: String(localized: .notificationsActionReplyPlaceholder)
        )
    }

    private static var callReplyAction: UNNotificationAction {
        UNTextInputNotificationAction(
            identifier: PaeoniaNotificationActionID.reply,
            title: String(localized: .notificationsActionCallReply),
            options: [.authenticationRequired],
            icon: UNNotificationActionIcon(systemImageName: "message"),
            textInputButtonTitle: String(localized: .notificationsActionReplySend),
            textInputPlaceholder: String(localized: .notificationsActionCallReplyPlaceholder)
        )
    }

    /// The same messages as Message on the ringing screen (`CallReplyMenu`).
    private static var declinedCallActions: [UNNotificationAction] {
        [
            UNNotificationAction(
                identifier: PaeoniaNotificationActionID.declinedCallLater,
                title: String(localized: .callsReplyCallLater),
                options: [.authenticationRequired],
                icon: UNNotificationActionIcon(systemImageName: "clock")
            ),
            UNNotificationAction(
                identifier: PaeoniaNotificationActionID.declinedCallTextMe,
                title: String(localized: .callsReplyTextMe),
                options: [.authenticationRequired],
                icon: UNNotificationActionIcon(systemImageName: "message")
            ),
            UNTextInputNotificationAction(
                identifier: PaeoniaNotificationActionID.declinedCallWrite,
                title: String(localized: .callsReplyWrite),
                options: [.authenticationRequired],
                icon: UNNotificationActionIcon(systemImageName: "square.and.pencil"),
                textInputButtonTitle: String(localized: .notificationsActionReplySend),
                textInputPlaceholder: String(localized: .notificationsActionCallReplyPlaceholder)
            )
        ]
    }

    /// Now and Tonight open the app: a call needs the app, and so does picking a time. In 10 min
    /// answers without opening it.
    private static var talkActions: [UNNotificationAction] {
        [
            UNNotificationAction(
                identifier: PaeoniaNotificationActionID.talkNow,
                title: String(localized: .notificationsActionTalkNow),
                options: [.foreground],
                icon: UNNotificationActionIcon(systemImageName: "phone")
            ),
            UNNotificationAction(
                identifier: PaeoniaNotificationActionID.talkSoon,
                title: String(localized: .notificationsActionTalkSoon),
                options: [.authenticationRequired],
                icon: UNNotificationActionIcon(systemImageName: "clock")
            ),
            UNNotificationAction(
                identifier: PaeoniaNotificationActionID.talkTonight,
                title: String(localized: .notificationsActionTalkTonight),
                options: [.foreground],
                icon: UNNotificationActionIcon(systemImageName: "moon")
            ),
        ]
    }

    /// Opens the app, which calls the partner back through `CallStarter`, night question included.
    private static var callBackAction: UNNotificationAction {
        UNNotificationAction(
            identifier: PaeoniaNotificationActionID.callBack,
            title: String(localized: .notificationsActionCallBack),
            options: [.foreground],
            icon: UNNotificationActionIcon(systemImageName: "phone")
        )
    }

    /// Opens the app, which calls the partner through `CallStarter`.
    private static var callAction: UNNotificationAction {
        UNNotificationAction(
            identifier: PaeoniaNotificationActionID.call,
            title: String(localized: .notificationsActionCall),
            options: [.foreground],
            icon: UNNotificationActionIcon(systemImageName: "phone")
        )
    }

    private static var heartAction: UNNotificationAction {
        UNNotificationAction(
            identifier: PaeoniaNotificationActionID.heart,
            title: String(localized: .notificationsActionHeart),
            options: [.authenticationRequired],
            icon: UNNotificationActionIcon(systemImageName: "heart")
        )
    }

    /// The id of this category, or of its twin for a person who sees details on the lock screen.
    func identifier(showsDetails: Bool) -> String {
        showsDetails ? rawValue + Self.detailSuffix : rawValue
    }

    private func category(showsDetails: Bool) -> UNNotificationCategory {
        UNNotificationCategory(
            identifier: identifier(showsDetails: showsDetails),
            actions: actions,
            intentIdentifiers: [],
            hiddenPreviewsBodyPlaceholder: String(localized: hiddenPreviewsPlaceholder),
            options: showsDetails ? [.hiddenPreviewsShowTitle, .hiddenPreviewsShowSubtitle] : []
        )
    }

    /// Call at launch, before any alert can arrive.
    static func registerAll() {
        let categories = allCases.flatMap { category in
            [category.category(showsDetails: false), category.category(showsDetails: true)]
        }
        UNUserNotificationCenter.current().setNotificationCategories(Set(categories))
    }
}
