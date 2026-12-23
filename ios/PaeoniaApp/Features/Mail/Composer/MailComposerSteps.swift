import PhotosUI
import SwiftUI

private extension View {
    func letterChoice(selected: Bool, available: Bool = true) -> some View {
        let shape = RoundedRectangle(cornerRadius: PaeoniaRadius.standard, style: .continuous)
        let rest: Color = available ? .paeoniaSurfacePrimary : .paeoniaSurfaceDisabled
        return background(selected ? Color.paeoniaAccentWell : rest, in: shape)
            .overlay {
                shape.strokeBorder(
                    selected ? Color.paeoniaAccentPrimary : .paeoniaBorder,
                    lineWidth: selected ? PaeoniaRadius.strokeEmphasis : PaeoniaRadius.strokeDefault
                )
                .allowsHitTesting(false)
            }
            .contentShape(shape)
    }
}

struct MailTemplatePicker: View {
    let selected: LetterTemplate.Key?
    let onPick: (LetterTemplate) -> Void

    @ScaledMetric(relativeTo: .body) private var artSize: CGFloat = 72
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let columns = dynamicTypeSize.isAccessibilitySize ? 1 : 2
        LazyVGrid(
            columns: Array(repeating: GridItem(.flexible(), spacing: PaeoniaSpacing.space12), count: columns),
            spacing: PaeoniaSpacing.space12
        ) {
            ForEach(LetterTemplate.all, content: templateButton)
        }
    }

    private func templateButton(_ template: LetterTemplate) -> some View {
        Button {
            if selected != template.key { PaeoniaHaptics.selection() }
            onPick(template)
        } label: {
            VStack(spacing: PaeoniaSpacing.space8) {
                Image(template.art)
                    .resizable()
                    .accessibilityHidden(true)
                    .scaledToFit()
                    .frame(width: artSize, height: artSize)
                Text(template.name)
                    .font(PaeoniaTypography.bodyEmphasis)
                    .foregroundStyle(.paeoniaTextPrimary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity)
            .padding(PaeoniaSpacing.space16)
            .letterChoice(selected: selected == template.key)
            .overlay(alignment: .topTrailing) {
                if selected == template.key {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.paeoniaAccentPrimary)
                        .padding(PaeoniaSpacing.space12)
                        .accessibilityHidden(true)
                }
            }
        }
        .buttonStyle(.paeoniaPressableCard)
        .accessibilityAddTraits(selected == template.key ? .isSelected : [])
        .accessibilityIdentifier("mail.template.\(template.key.rawValue)")
    }
}

struct MailNoteEditor: View {
    @Binding var text: String
    let partnerName: String

    @FocusState.Binding var isFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space8) {
            TextEditor(text: $text)
                .focused($isFocused)
                .font(.system(.title3, design: .serif))
                .scrollContentBackground(.hidden)
                .scrollIndicators(.hidden)
                .frame(minHeight: 220)
                .paeoniaTextFieldChrome(isFocused: isFocused) { isFocused = true }
                .overlay(alignment: .topLeading) {
                    if text.isEmpty {
                        Text(.mailComposerNotePlaceholder(partnerName))
                            .font(.system(.title3, design: .serif))
                            .foregroundStyle(.paeoniaTextTertiary)
                            .padding(PaeoniaSpacing.space20)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
                .accessibilityLabel(Text(.mailComposerNotePlaceholder(partnerName)))
                .accessibilityIdentifier("mail.composer.note")
            let used = LetterBody.length(text)
            if used > LetterBody.maxLength - 200 {
                Text(.commonCharactersLeft(LetterBody.maxLength - used))
                    .font(PaeoniaTypography.caption)
                    .monospacedDigit()
                    .foregroundStyle(.paeoniaTextSecondary)
            }
        }
        .onAppear { isFocused = true }
    }
}

/// An optional photo, from Apple's photo picker, so the app never reads the photo library.
/// `photo` is already compressed, and decodes again only when it changes.
struct MailPhotoStep: View {
    let photo: Data?
    let picked: LetterPhoto?
    /// The photo a sent letter being changed already has, shown until it is replaced or removed.
    let storedPhotoID: UUID?
    let letterID: UUID?
    let isMissing: Bool
    let isPreparing: Bool
    @Binding var item: PhotosPickerItem?
    let onPick: (Data?) async -> Void
    let onRemove: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isPicking: Bool { isPreparing || item != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space16) {
            Text(.mailComposerPhotoOptional)
                .font(PaeoniaTypography.body)
                .foregroundStyle(.paeoniaTextSecondary)
            // Keep the picker where it was tapped. The destructive action
            // should never take its place while the Photos sheet slides away.
            PhotosPicker(selection: $item, matching: .images) {
                Text(photo == nil && storedPhotoID == nil ? .mailComposerPhotoChoose : .mailComposerPhotoChange)
                    .contentTransition(.identity)
            }
            .buttonStyle(PaeoniaSecondaryButtonStyle(isLoading: isPicking))
            .disabled(isPicking)
            .accessibilityIdentifier("mail.composer.photo")
            preview
            if photo != nil || storedPhotoID != nil || isMissing {
                Button(role: .destructive) {
                    item = nil
                    onRemove()
                } label: {
                    Text(.mailComposerPhotoRemove)
                }
                .buttonStyle(PaeoniaSecondaryButtonStyle())
                .disabled(isPicking)
            }
        }
        .animation(reduceMotion ? nil : PaeoniaMotion.stateChange, value: picked?.id ?? storedPhotoID)
        .task(id: item) {
            guard let item else { return }
            let data = try? await item.loadTransferable(type: Data.self)
            guard !Task.isCancelled, self.item == item else { return }
            await onPick(data)
            if self.item == item { self.item = nil }
        }
        .onDisappear { item = nil }
    }

    @ViewBuilder
    private var preview: some View {
        if let photo, let picked, picked.width > 0, picked.height > 0 {
            let size = CGSize(width: picked.width, height: picked.height)
            DailyDecodedPhoto(data: photo) { image in
                Color.clear
                    .aspectRatio(size, contentMode: .fit)
                    .overlay {
                        if let image {
                            Image(uiImage: image).resizable().scaledToFit()
                                .accessibilityHidden(true)
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: PaeoniaRadius.standard, style: .continuous))
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(.mailReaderPhoto))
            } failure: {
                missingPhoto
            }
        } else if let storedPhotoID {
            MailLetterPhoto(
                mediaAssetID: storedPhotoID,
                context: .init(
                    .letter, parentID: letterID, authorID: try? PaeoniaEncryption.shared.requireIdentity().userID
                )
            )
        } else if isMissing {
            missingPhoto
        }
    }

    private var missingPhoto: some View {
        Text(.mailErrorPhotoMissing)
            .font(PaeoniaTypography.body)
            .foregroundStyle(.paeoniaTextPrimary)
    }
}

/// When the letter arrives. Now, at the partner's next 08:00, when the two next meet, or at a
/// time the author picks.
struct MailDeliveryPicker: View {
    @Binding var delivery: LetterDelivery
    let partnerName: String
    /// Nil until the server answered. Until then the morning option names no time, and the
    /// option for the next meeting shows only when the draft already chose it.
    let options: MailDeliveryOptions?
    /// Why the options could not be read. Nil while they load or once they did.
    let optionsFailure: PaeoniaFailure?
    let retryOptions: () -> Void
    /// The saved time had passed and the composer moved it, so the picker says so.
    let movedPastTime: Bool
    /// The partner's birthday morning a birthday card is set for until the author picks, which
    /// the picker names. Nil otherwise.
    let birthdayArrival: Date?
    /// The letter being changed already waits for the next meeting, so that choice stays offered
    /// whatever the options say, since keeping it needs no new check.
    let keepsMeeting: Bool

    @State private var setTime = Date.now.addingTimeInterval(3_600)
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let now = Date.now
        VStack(spacing: PaeoniaSpacing.space12) {
            option(.now, title: .mailDeliveryNowTitle, detail: nil)
            option(.morning, title: .mailDeliveryMorningTitle, detail: morningDetail(now: now))
            nextMeeting
            option(.at(setTime), title: .mailDeliveryAtTitle, detail: nil)
            if case let .at(date) = delivery {
                timePicker(now: now)
                if let birthdayArrival {
                    birthdayNote(birthdayArrival)
                }
                if movedPastTime {
                    let when = date.formatted(.dateTime.weekday(.wide).day().month().hour().minute())
                    Text(.mailDeliveryAtMoved(when))
                        .font(PaeoniaTypography.body)
                        .foregroundStyle(.paeoniaOrnament)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("mail.delivery.at.moved")
                }
            }
        }
        .animation(reduceMotion ? nil : PaeoniaMotion.stateChange, value: delivery.kind)
        .onChange(of: delivery, initial: true) { _, delivery in
            if case let .at(date) = delivery { setTime = date }
        }
    }

    /// The label beside the date and time, or above them at the accessibility text sizes, where
    /// the date and the time each take a line so no word is broken.
    @ViewBuilder
    private func timePicker(now: Date) -> some View {
        let selection = Binding(get: { setTime }, set: {
            setTime = $0
            delivery = .at($0)
        })
        let range = now.addingTimeInterval(60)...max(now.addingTimeInterval(365 * 86_400), setTime)
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: PaeoniaSpacing.space8) {
                Text(.mailDeliveryAtLabel)
                    .font(PaeoniaTypography.body)
                    .foregroundStyle(.paeoniaTextPrimary)
                DatePicker(selection: selection, in: range, displayedComponents: .date) {
                    Text(.mailDeliveryAtLabel)
                }
                .labelsHidden()
                .accessibilityIdentifier("mail.delivery.at.picker")
                DatePicker(selection: selection, in: range, displayedComponents: .hourAndMinute) {
                    Text(.mailDeliveryAtLabel)
                }
                .labelsHidden()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            DatePicker(selection: selection, in: range) {
                Text(.mailDeliveryAtLabel)
            }
            .accessibilityIdentifier("mail.delivery.at.picker")
        }
    }

    /// Keep the meeting option in place and explain when it cannot be chosen.
    @ViewBuilder
    private var nextMeeting: some View {
        let meeting = options?.nextMeeting()
        if keepsMeeting {
            let detail = meeting.flatMap { $0.offersLetter ? meetingLine($0) : nil }
                ?? String(localized: .mailStatusWaitsForMeeting)
            option(.together, title: .mailDeliveryTogetherTitle, detail: detail)
        } else if meeting?.offersLetter == true || (meeting == nil && delivery == .together) {
            option(.together, title: .mailDeliveryTogetherTitle, detail: meeting.map(meetingLine) ?? uncheckedLine)
            if meeting == nil, optionsFailure != nil {
                Button(action: retryOptions) {
                    Text(.mailDeliveryTogetherRetry)
                        .font(PaeoniaTypography.bodyEmphasis)
                        .foregroundStyle(.paeoniaAccentPrimary)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                }
                .padding(.horizontal, PaeoniaSpacing.space16)
                .accessibilityIdentifier("mail.delivery.together.retry")
            }
        } else if let meeting {
            option(.together, title: .mailDeliveryTogetherTitle, detail: meetingLine(meeting), available: false)
        }
    }

    /// Why a draft that chose the next meeting can't be sent while the options are missing.
    private var uncheckedLine: String? {
        switch optionsFailure {
        case .offline: String(localized: .mailDeliveryTogetherUncheckedOffline)
        case .other: String(localized: .mailDeliveryTogetherUnchecked)
        case nil: nil
        }
    }

    private func meetingLine(_ meeting: MailDeliveryOptions.NextMeeting) -> String {
        switch meeting {
        case let .visit(start, byLocation):
            let day = start.formatted(.dateTime.weekday(.wide).day().month(.wide))
            return byLocation
                ? String(localized: .mailDeliveryTogetherVisitOrNear(partnerName, day))
                : String(localized: .mailDeliveryTogetherVisit(day))
        case .location:
            return String(localized: .mailDeliveryTogetherNear(partnerName))
        case .togetherNow:
            return String(localized: .mailDeliveryTogetherTogetherNow)
        case .visitTooSoon:
            return String(localized: .mailDeliveryTogetherTooSoon)
        case .unplanned:
            return String(localized: .mailDeliveryTogetherUnplanned)
        }
    }

    private func birthdayNote(_ arrival: Date) -> some View {
        let zone = options?.partnerTimeZoneID.flatMap(TimeZone.init(identifier:)) ?? .current
        var style = Date.FormatStyle(date: .complete, time: .shortened)
        style.timeZone = zone
        var line = String(localized: .mailDeliveryBirthday(partnerName, arrival.formatted(style)))
        if zone.secondsFromGMT(for: arrival) != TimeZone.current.secondsFromGMT(for: arrival) {
            let yours = arrival.formatted(.dateTime.weekday(.wide).hour().minute())
            line += "\n" + String(localized: .mailDeliveryMorningYourTime(yours))
        }
        return Text(verbatim: line)
            .font(PaeoniaTypography.body)
            .foregroundStyle(.paeoniaOrnament)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("mail.delivery.birthday")
    }

    private func morningDetail(now: Date) -> String {
        guard let partnerTimeZone = options?.partnerTimeZoneID.flatMap(TimeZone.init(identifier:)) else {
            return String(localized: .mailDeliveryMorningDetailUnknownZone(partnerName))
        }
        let morning = LetterDelivery.nextMorning(after: now, in: partnerTimeZone)
        var style = Date.FormatStyle(date: .complete, time: .omitted)
        style.timeZone = partnerTimeZone
        let line = String(localized: .mailDeliveryMorningDetail(partnerName, morning.formatted(style)))
        guard partnerTimeZone.secondsFromGMT(for: morning) != TimeZone.current.secondsFromGMT(for: morning) else {
            return line
        }
        let yours = morning.formatted(.dateTime.weekday(.wide).hour().minute())
        return line + "\n" + String(localized: .mailDeliveryMorningYourTime(yours))
    }

    private func option(
        _ value: LetterDelivery, title: LocalizedStringResource, detail: String?, available: Bool = true
    ) -> some View {
        let isSelected = available && value.kind == delivery.kind
        let symbol = isSelected ? "largecircle.fill.circle" : "circle"
        return Button {
            if !isSelected { PaeoniaHaptics.selection() }
            delivery = value
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: PaeoniaSpacing.space12) {
                Image(systemName: available ? symbol : "calendar.badge.clock")
                    .foregroundStyle(isSelected ? .paeoniaAccentPrimary : .paeoniaTextTertiary)
                    .contentTransition(.opacity)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: PaeoniaSpacing.space4) {
                    Text(title)
                        .font(PaeoniaTypography.bodyEmphasis)
                        .foregroundStyle(available ? .paeoniaTextPrimary : .paeoniaTextSecondary)
                    if let detail {
                        Text(verbatim: detail)
                            .font(available ? PaeoniaTypography.body : PaeoniaTypography.caption)
                            .foregroundStyle(.paeoniaTextSecondary)
                    }
                }
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(PaeoniaSpacing.space16)
            .letterChoice(selected: isSelected, available: available)
        }
        .buttonStyle(.paeoniaPressableRow)
        .disabled(!available)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier(available ? "mail.delivery.\(value.kind.rawValue)" : "mail.delivery.together.missing")
    }
}
