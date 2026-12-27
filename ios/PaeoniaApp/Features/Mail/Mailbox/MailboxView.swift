import SwiftUI

/// The letters this person received and the ones they sent. A letter they sent that has not
/// arrived yet says when it will.
struct MailboxView: View {
    let mail: MailViewModel
    let people: MailPeople
    @Binding var tab: MailboxTab
    let onOpen: (MailRoute) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var letterToDelete: Letter?

    var body: some View {
        let page = mail.list(tab)
        let letters = page.letters
        let forLater = tab == .received ? mail.forLater : []
        List {
            Section {
                Picker(selection: $tab) {
                    Text(.mailMailboxReceived).tag(MailboxTab.received)
                    Text(.mailMailboxSent).tag(MailboxTab.sent)
                } label: {
                    Text(.mailMailboxTitle)
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
            }
            shelf(forLater)
            if letters.isEmpty {
                if forLater.isEmpty {
                    emptyState.listRowBackground(Color.clear)
                }
            } else {
                Section {
                    ForEach(letters, content: row)
                    if page.nextBefore != nil {
                        olderButton
                    }
                }
            }
        }
        .paeoniaGroupedList()
        .listSectionSpacing(PaeoniaSpacing.space16)
        .navigationTitle(Text(.mailMailboxTitle))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                PaeoniaToolbarClose { dismiss() }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    onOpen(.composer)
                } label: {
                    Label {
                        Text(.mailCardWrite)
                    } icon: {
                        Image(systemName: "square.and.pencil")
                    }
                }
                .accessibilityIdentifier("mail.mailbox.write")
            }
            PresenceToolbarItem()
        }
        .task(id: tab) {
            // The Sent list shows that the partner opened a letter, so its push has been seen.
            if tab == .sent { await DeliveredNotifications.clear(types: ["letter_opened"]) }
        }
        .alert(
            Text(letterToDelete?.state == .sealed ? .mailDeleteSealedTitle : .mailDeleteTitle),
            isPresented: Binding(get: { letterToDelete != nil }, set: { if !$0 { letterToDelete = nil } }),
            presenting: letterToDelete
        ) { letter in
            Button(role: .cancel) {} label: { Text(.commonCancel) }
            Button(role: .destructive) {
                Task { _ = await mail.delete(letter, unsending: letter.state == .sealed) }
            } label: {
                Text(deleteTitle(for: letter))
            }
        } message: { letter in
            Text(letter.state == .sealed ? .mailDeleteSealedMessage(people.partnerName) : .mailDeleteMessage)
        }
    }

    @ViewBuilder
    private func shelf(_ forLater: [Letter]) -> some View {
        if !forLater.isEmpty {
            Section {
                MailForLaterShelf(letters: forLater) { onOpen(.reader($0.id)) }
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
            }
        }
    }

    private func row(_ letter: Letter) -> some View {
        let waiting = tab == .received && letter.state == .delivered
        return Button {
            onOpen(.reader(letter.id))
        } label: {
            // The list cuts off a row's glow at its edges, so a waiting letter has the pink edge alone.
            PaeoniaCard(surface: waiting ? .tile : .raised) {
                MailboxRow(letter: letter, isSent: tab == .sent, partnerName: people.partnerName)
            }
            .overlay {
                if waiting {
                    RoundedRectangle(cornerRadius: PaeoniaRadius.standard, style: .continuous)
                        .strokeBorder(Color.paeoniaAccentEdge, lineWidth: PaeoniaRadius.strokeEmphasis)
                        .allowsHitTesting(false)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.paeoniaPressableCard)
        .accessibilityIdentifier("mail.mailbox.row")
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
        .listRowInsets(EdgeInsets(top: PaeoniaSpacing.space4, leading: 0, bottom: PaeoniaSpacing.space4, trailing: 0))
        .swipeActions {
            if tab == .sent {
                Button(role: .destructive) {
                    letterToDelete = letter
                } label: {
                    Label(deleteTitle(for: letter), systemImage: "trash")
                }
                if letter.state == .sealed {
                    Button {
                        if mail.change(letter) { onOpen(.composer) }
                    } label: {
                        Label(.mailChangeAction, systemImage: "pencil")
                    }
                    .tint(.paeoniaAccentPrimary)
                }
            }
        }
    }

    private var olderButton: some View {
        Button {
            Task { await mail.loadOlder(tab) }
        } label: {
            HStack(spacing: PaeoniaSpacing.space8) {
                Text(.mailMailboxOlder)
                if mail.loadingOlder.contains(tab) {
                    ProgressView()
                }
            }
            .font(PaeoniaTypography.bodyEmphasis)
            .foregroundStyle(.paeoniaAccentPrimary)
            .frame(maxWidth: .infinity, minHeight: 44)
        }
        .disabled(mail.loadingOlder.contains(tab))
        .listRowBackground(Color.clear)
        .accessibilityIdentifier("mail.mailbox.older")
    }

    private func deleteTitle(for letter: Letter) -> LocalizedStringResource {
        letter.state == .sealed ? .mailDeleteSealedAction : .mailDeleteAction
    }

    @ViewBuilder
    private var emptyState: some View {
        if tab == .sent {
            PaeoniaEmptyStateView(
                title: .mailMailboxEmptySentTitle,
                illustration: .mailTemplateBlank
            ) {
                Button {
                    onOpen(.composer)
                } label: {
                    Text(.mailCardWrite)
                }
                .buttonStyle(PaeoniaPrimaryButtonStyle())
                .accessibilityIdentifier("mail.mailbox.empty.write")
            }
        } else {
            PaeoniaEmptyStateView(
                title: .mailMailboxEmptyReceivedTitle,
                illustration: .homeEnvelopeSealed
            ) {
                Button {
                    tab = .sent
                    onOpen(.composer)
                } label: {
                    Text(.mailCardWrite)
                }
                .buttonStyle(PaeoniaPrimaryButtonStyle())
            }
        }
    }
}

/// One letter in the mailbox: its card, its first line once it can be read, and where it is.
private struct MailboxRow: View {
    let letter: Letter
    let isSent: Bool
    let partnerName: String

    @ScaledMetric(relativeTo: .body) private var artWidth: CGFloat = 48
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: PaeoniaSpacing.space8))
            : AnyLayout(HStackLayout(spacing: PaeoniaSpacing.space12))
        let size = min(artWidth, 96)
        layout {
            Group {
                if let templateKey = letter.templateKey {
                    Image(LetterTemplate(templateKey).art)
                        .resizable()
                        .accessibilityHidden(true)
                        .scaledToFit()
                } else {
                    MailSealedEnvelope(width: size)
                }
            }
            .frame(width: size, height: size)
            words
            if !dynamicTypeSize.isAccessibilitySize {
                Image(systemName: "chevron.right")
                    .font(PaeoniaTypography.caption.weight(.semibold))
                    .foregroundStyle(.paeoniaTextTertiary)
                    .accessibilityHidden(true)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var words: some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space4) {
            if let line = letter.envelopeLine {
                Text(verbatim: line)
                    .font(.system(.footnote, design: .serif))
                    .foregroundStyle(.paeoniaOrnament)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(headline)
                .font(PaeoniaTypography.bodyEmphasis)
                .foregroundStyle(.paeoniaTextPrimary)
                .lineLimit(dynamicTypeSize.isAccessibilitySize || letter.unreadable == true ? nil : 2)
                .fixedSize(horizontal: false, vertical: true)
            Text(status)
                .font(PaeoniaTypography.caption)
                .foregroundStyle(waitsForMe ? .paeoniaAccentPrimary : .paeoniaTextSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var waitsForMe: Bool {
        letter.state == .delivered && !isSent
    }

    private var headline: String {
        if letter.unreadable == true { return String(localized: .mailLetterUnavailableHere) }
        if let body = letter.body?.split(separator: "\n").first {
            return String(body)
        }
        return String(localized: .mailReaderFrom(partnerName))
    }

    private var status: String {
        if isSent {
            return letter.sentStatus(partnerName: partnerName)
        }
        guard letter.state == .opened, let arrived = letter.deliveredAt else {
            return String(localized: .mailStatusSealed)
        }
        return Self.arrivalDay(arrived)
    }

    /// The time for a letter that came today, then "Yesterday", then the day and month.
    private static func arrivalDay(_ date: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return date.formatted(date: .omitted, time: .shortened) }
        if calendar.isDateInYesterday(date) { return String(localized: .mailMailboxArrivedYesterday) }
        if calendar.isDate(date, equalTo: .now, toGranularity: .year) {
            return date.formatted(.dateTime.day().month(.abbreviated))
        }
        return date.formatted(.dateTime.day().month(.abbreviated).year())
    }
}
