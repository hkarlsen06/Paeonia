import SwiftUI

/// The first step of starting a couple, before sign-in: when the couple got together.
///
/// No day is picked at first, and Continue waits for one, so a quick tap never saves today.
/// Continue saves the date on this phone, then counts up the days together right on this
/// step and moves on once the count has landed. "Skip for now" moves on without a date.
/// The Home milestone card asks couples without a date later.
///
/// This is also the first step that only someone starting a couple sees, so it says what the
/// partner's phone needs.
struct WelcomeStartDateStep: View {
    let onBack: () -> Void
    let onSave: (Date) -> Void
    let onSkip: () -> Void
    /// The count landed and holds still, a moment before it leaves.
    let onCountHeld: () -> Void
    /// The count is leaving.
    let onFinish: () -> Void

    @State private var selectedDate: Date?
    @State private var revealedStartedOn: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// `savedDate` is a date saved before, which the calendar shows again after Back.
    init(
        savedDate: Date?,
        onBack: @escaping () -> Void,
        onSave: @escaping (Date) -> Void,
        onSkip: @escaping () -> Void,
        onCountHeld: @escaping () -> Void = {},
        onFinish: @escaping () -> Void
    ) {
        _selectedDate = State(initialValue: savedDate)
        self.onBack = onBack
        self.onSave = onSave
        self.onSkip = onSkip
        self.onCountHeld = onCountHeld
        self.onFinish = onFinish
    }

    var body: some View {
        ZStack {
            if let revealedStartedOn {
                revealPage(startedOn: revealedStartedOn)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 1.04)))
            } else {
                pickingPage
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.97)))
            }
        }
        .animation(PaeoniaMotion.meaningfulMoment, value: revealedStartedOn)
    }

    // MARK: Picking

    private var pickingPage: some View {
        // The question and the calendar sit in the middle of the height under Back.
        // On a small iPhone the gaps between them shrink first.
        // When they do not fit, such as at large text sizes, the same content scrolls
        // and the spacers shrink to their minimum.
        ViewThatFits(in: .vertical) {
            pickingContent

            ScrollView {
                pickingContent
            }
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize)
        }
        .paeoniaBottomBar(spacing: 0) {
            VStack(spacing: PaeoniaSpacing.space4) {
                Button(action: saveDate) {
                    Text(.authOnboardingCompleteButton)
                }
                .buttonStyle(PaeoniaPrimaryButtonStyle())
                .disabled(pickedDay == nil)
                .accessibilityHint(Text(.onboardingStartDateContinueHint), isEnabled: pickedDay == nil)
                .accessibilityIdentifier("welcome.startDate.continue")

                Button(action: onSkip) {
                    Text(.onboardingStartDateSkipButton)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(PaeoniaQuietButtonStyle())
                .accessibilityIdentifier("welcome.startDate.skip")
            }
            .padding(.top, PaeoniaSpacing.space12)
            .launchEntrance(order: 3)
            // The fade reaches below the bar without moving it. At the largest text size the bar
            // can end a little above the page's edge, and scrolled text showed in between.
            .padding(.bottom, PaeoniaSpacing.space16)
            .onboardingBottomBarFade()
            .padding(.bottom, -PaeoniaSpacing.space16)
        }
        .screenEntranceGroup()
        .closesOnSwipeRight(perform: onBack)
    }

    private var pickingContent: some View {
        VStack(spacing: 0) {
            WelcomeBackButton(action: onBack)
                .accessibilityIdentifier("welcome.startDate.back")
                .launchEntrance(order: 0)

            Spacer(minLength: PaeoniaSpacing.space24)

            VStack(spacing: 0) {
                Text(.homeMilestoneEditorSetupTitle)
                    .font(PaeoniaTypography.collectionHeroTitle)
                    .foregroundStyle(.paeoniaTextPrimary)
                    .accessibilityAddTraits(.isHeader)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .launchEntrance(order: 1)

                gap
                datePicker
                    .launchEntrance(order: 2)

                gap
                partnerDeviceNote
                    .launchEntrance(order: 2)
            }
            // Before the spacers around it, which would take the room and keep the gaps small.
            .layoutPriority(1)

            Spacer(minLength: PaeoniaSpacing.space24)
        }
        .frame(maxWidth: .infinity)
    }

    private var gap: some View {
        Color.clear.frame(
            minHeight: PaeoniaSpacing.space20, idealHeight: PaeoniaSpacing.space20, maxHeight: PaeoniaSpacing.space32
        )
    }

    @ViewBuilder
    private var partnerDeviceNote: some View {
        if let version = Self.minimumSystemVersion {
            Text(.onboardingStartDatePartnerDevice(version))
                .font(.footnote)
                .foregroundStyle(.paeoniaTextSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity)
        }
    }

    /// The version this app was built for, which Xcode writes from the project's deployment target.
    private static let minimumSystemVersion =
        Bundle.main.object(forInfoDictionaryKey: "MinimumOSVersion") as? String

    private var datePicker: some View {
        let shape = RoundedRectangle(cornerRadius: PaeoniaRadius.radius20, style: .continuous)

        return GraphicalDatePicker(
            selection: $selectedDate,
            latest: Date(),
            label: .homeMilestoneEditorDateLabel,
            tint: .paeoniaAccentPrimary
        )
        // The inset SwiftUI's graphical DatePicker kept around the calendar.
        .padding(.horizontal, PaeoniaSpacing.space4)
        .padding(PaeoniaSpacing.space12)
        .background(.paeoniaSurfacePrimary, in: shape)
        .overlay {
            shape.strokeBorder(.paeoniaBorder, lineWidth: PaeoniaRadius.strokeHairline)
        }
        .onChange(of: selectedDate) { _, day in
            if day != nil { PaeoniaHaptics.selection() }
        }
    }

    // MARK: Reveal

    private func revealPage(startedOn: String) -> some View {
        VStack {
            Spacer(minLength: 0)
            RelationshipDaysReveal(startedOn: startedOn, onHeld: onCountHeld, onFinished: onFinish)
            Spacer(minLength: 0)
        }
        // A little above the middle of the screen, where the eye puts the center.
        .padding(.bottom, PaeoniaSpacing.space40 * 2)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// The day the calendar shows as picked. A saved day can lie ahead when the phone's date has
    /// moved back since, and the calendar then shows none.
    private var pickedDay: Date? {
        guard let selectedDate, Calendar.current.startOfDay(for: selectedDate) <= Date() else { return nil }
        return selectedDate
    }

    private func saveDate() {
        guard revealedStartedOn == nil, let pickedDay else {
            return
        }
        onSave(pickedDay)
        PaeoniaHaptics.profileSetupSent()
        revealedStartedOn = PairingStartDate(date: pickedDay).rawValue
    }
}

/// The quiet "Back" link at the top of a signed-out step.
struct WelcomeBackButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label {
                Text(.onboardingStartDateBackButton)
            } icon: {
                Image(systemName: "chevron.left")
                    .accessibilityHidden(true)
            }
        }
        .buttonStyle(PaeoniaQuietButtonStyle())
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

#if DEBUG
#Preview {
    PaeoniaScreenFrame {
        WelcomeStartDateStep(savedDate: nil, onBack: {}, onSave: { _ in }, onSkip: {}, onFinish: {})
    }
    .preferredColorScheme(.dark)
}
#endif
