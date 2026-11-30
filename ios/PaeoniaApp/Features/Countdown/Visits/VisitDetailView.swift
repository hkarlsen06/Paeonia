import SwiftUI

/// The next visit and the couple's list of things to do together. Without a planned visit it
/// asks when they meet next and takes the dates and place right there, and the list still
/// shows, since ideas come before a date does. On a day the partners' phones showed them
/// together with no visit holding it, it asks how long they are together and saves a visit that
/// starts today.
/// Owns its whole presentation, so callers only need `.sheet { VisitDetailView(...) }`.
struct VisitDetailView: View {
    @Bindable var visits: VisitsViewModel
    /// The Us tab card says "Together today" (`HomeVisitCardState.together` without a visit).
    let isTogetherToday: Bool

    @Environment(\.dismiss) private var dismiss
    @Environment(PaeoniaBannerCenter.self) private var bannerCenter
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var editing: Visit?
    /// The visit being planned while none is.
    @State private var visitDraft = VisitDraft(visit: nil)
    @State private var isPlanning = false
    @FocusState private var isAddFieldFocused: Bool
    /// Refreshed at midnight so the count moves on while the screen stays open.
    @State private var now = Date()

    init(visits: VisitsViewModel, isTogetherToday: Bool) {
        _visits = Bindable(visits)
        self.isTogetherToday = isTogetherToday
        _visitDraft = State(initialValue: VisitDraft(visit: nil, startsToday: isTogetherToday))
    }

    var body: some View {
        let today = LockScreenCalendarDate(containing: now, in: .current)
        let visit = visits.state.currentOrNext(on: today)
        NavigationStack {
            List {
                Section {
                    if let visit, !isTogetherToday {
                        visitHeader(visit, today: today)
                    } else {
                        planningHeader
                    }
                }
                .listRowBackground(Color.paeoniaSurfacePrimary)
                if isTogetherToday, let visit {
                    Section {
                        visitHeader(visit, today: today)
                    }
                    .listRowBackground(Color.paeoniaSurfacePrimary)
                }
                listSection
            }
            .paeoniaGroupedList()
            // The planning fields give way to the visit they planned.
            .animation(reduceMotion ? nil : PaeoniaMotion.stateChange, value: visit?.id)
            // Things to do slide in and out as either partner adds or deletes them.
            .animation(reduceMotion ? nil : PaeoniaMotion.stateChange, value: visits.state.items.map(\.id))
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(Text(isTogetherToday ? .homeVisitTogetherToday : .homeVisitLabel))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbar(editing: visit) }
        }
        .paeoniaBanner(bannerCenter)
        .presentationDetents([.large])
        .presentationBackground(.paeoniaBackgroundPrimary)
        .onCalendarDayChange { now = Date() }
        .onAppear { visits.isListShown = true }
        .onDisappear {
            visits.isListShown = false
            Task { await visits.clearListError() }
        }
        .onChange(of: visits.listError) { _, error in
            guard let error else { return }
            AccessibilityNotification.Announcement(error.message).post()
        }
        .sheet(item: $editing) { visit in
            VisitEditorView(visit: visit, visits: visits)
        }
    }

    @ToolbarContentBuilder
    private func toolbar(editing visit: Visit?) -> some ToolbarContent {
        if let visit {
            ToolbarItem(placement: .primaryAction) {
                Button { editing = visit } label: {
                    Text(.visitDetailEdit)
                }
                .accessibilityIdentifier("visit.detail.edit")
            }
        }
        ToolbarItem(placement: .confirmationAction) {
            Button { dismiss() } label: {
                Text(.commonDone)
            }
            .accessibilityIdentifier("visit.detail.done")
        }
    }

    private var listSection: some View {
        Section {
            ForEach(visits.state.items) { item in
                TogetherListRow(item: item) {
                    PaeoniaHaptics.selection()
                    Task { await visits.setItemDone(item, !item.isDone) }
                }
                .swipeActions {
                    Button(role: .destructive) {
                        Task { await visits.deleteItem(id: item.id) }
                    } label: {
                        Text(.visitListDelete)
                    }
                }
            }
            addRow
        } header: {
            Text(.visitListTitle)
        } footer: {
            if visits.state.items.isEmpty {
                Text(.visitListEmpty)
            }
        }
        .listRowBackground(Color.paeoniaSurfacePrimary)
    }

    private func visitHeader(_ visit: Visit, today: LockScreenCalendarDate) -> some View {
        let phase = visit.phase(on: today)
        let daysToGo: Int? = if case let .upcoming(days) = phase { days } else { nil }
        return VStack(alignment: .leading, spacing: PaeoniaSpacing.space8) {
            // The title of a together-today screen already says they are together.
            if let headline = phase.headline, !(isTogetherToday && phase == .ongoing) {
                Text(headline)
                    .font(PaeoniaTypography.display)
                    .foregroundStyle(.paeoniaTextPrimary)
                    // Rolls at midnight and after an edit of the dates while the screen is open.
                    .contentTransition(.numericText(value: Double(daysToGo ?? 0)))
                    .animation(reduceMotion ? nil : PaeoniaMotion.countRoll, value: daysToGo)
                    .accessibilityIdentifier("visit.detail.countdown")
            }
            Text(visit.dateRangeText())
                .font(PaeoniaTypography.body)
                .foregroundStyle(.paeoniaTextSecondary)
            if let place = visit.place {
                // An HStack, so a long city wraps under the place name and not under the pin.
                HStack(alignment: .firstTextBaseline, spacing: PaeoniaSpacing.space8) {
                    Image(systemName: "mappin.and.ellipse")
                        .font(PaeoniaTypography.bodyEmphasis)
                        .foregroundStyle(.paeoniaAccentPrimary)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: PaeoniaSpacing.space2) {
                        Text(place.name)
                            .font(PaeoniaTypography.bodyEmphasis)
                            .foregroundStyle(.paeoniaTextPrimary)
                        if let detail = place.cityAndCountry {
                            Text(detail)
                                .font(PaeoniaTypography.caption)
                                .foregroundStyle(.paeoniaTextSecondary)
                        }
                    }
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, PaeoniaSpacing.space8)
        .accessibilityElement(children: .combine)
    }

    /// The dates and place of a visit to save: the next one, or the one the partners are on.
    private var planningHeader: some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space16) {
            Text(isTogetherToday ? .visitDetailTogetherQuestion : .homeVisitPromptTitle)
                .font(PaeoniaTypography.title)
                .foregroundStyle(.paeoniaTextPrimary)
                .fixedSize(horizontal: false, vertical: true)
            VisitDraftFields(draft: $visitDraft, knownPlaces: visits.state.knownPlaces)
            Button(action: planVisit) {
                Text(isTogetherToday ? .visitDetailTogetherSave : .homeVisitPlanAction)
            }
            .buttonStyle(PaeoniaPrimaryButtonStyle(isLoading: isPlanning))
            .disabled(!visitDraft.isRangeValid)
            .accessibilityIdentifier("visit.detail.plan")
        }
        .padding(.vertical, PaeoniaSpacing.space8)
    }

    private func planVisit() {
        guard !isPlanning else { return }
        isPlanning = true
        Task {
            if await visits.saveVisit(id: nil, from: visitDraft.start, to: visitDraft.end, place: visitDraft.place) {
                PaeoniaHaptics.memorySaved()
                visitDraft = VisitDraft(visit: nil, startsToday: isTogetherToday)
            }
            isPlanning = false
        }
    }

    private var addRow: some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space8) {
            addFieldAndButton
            if let error = visits.listError {
                Label {
                    Text(error.message)
                } icon: {
                    Image(systemName: "exclamationmark.circle")
                }
                .font(PaeoniaTypography.caption)
                .foregroundStyle(.paeoniaTextPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("visit.list.error")
            }
        }
    }

    /// Side by side, or the button under the field at the largest text sizes, so the field
    /// keeps room for its hint.
    private var addFieldAndButton: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: PaeoniaSpacing.space8))
            : AnyLayout(HStackLayout(spacing: PaeoniaSpacing.space12))
        return layout {
            addField
            Button(action: addItem) {
                Text(.visitListAddAction)
                    .font(PaeoniaTypography.bodyEmphasis)
            }
            .buttonStyle(.borderless)
            .disabled(TogetherListItem.title(visits.itemDraft) == nil)
            .accessibilityIdentifier("visit.list.add")
        }
    }

    /// A field's own hint stays on one line and is cut at the largest text sizes, so the hint
    /// is a wrapping text behind an empty field, and the field's label for VoiceOver.
    private var addField: some View {
        ZStack(alignment: .topLeading) {
            Text(.visitListAddPlaceholder)
                .foregroundStyle(Color(uiColor: .placeholderText))
                .fixedSize(horizontal: false, vertical: true)
                .opacity(visits.itemDraft.isEmpty ? 1 : 0)
                .accessibilityHidden(true)
            PaeoniaMultilineTextField(
                text: draft, label: .visitListAddPlaceholder, prompt: Text(verbatim: ""), onReturn: addItem
            )
            .lineLimit(1...3)
            .focused($isAddFieldFocused)
            .submitLabel(.done)
            .onChange(of: visits.itemDraft) { _, title in
                if MemoryDataService.isOverLimit(title, TogetherListItem.maxTitleCodePoints) {
                    visits.itemDraft = MemoryDataService.prefix(
                        title, fittingCodePoints: TogetherListItem.maxTitleCodePoints
                    )
                }
            }
            .accessibilityIdentifier("visit.list.add.field")
        }
    }

    /// The add field's text. Typing clears an error about the list.
    private var draft: Binding<String> {
        Binding {
            visits.itemDraft
        } set: { text in
            guard text != visits.itemDraft else { return }
            visits.itemDraft = text
            Task { await visits.clearListError() }
        }
    }

    private func addItem() {
        Task { await visits.addItem() }
    }
}

private struct TogetherListRow: View {
    let item: TogetherListItem
    let onToggle: () -> Void

    @ScaledMetric(relativeTo: .title3) private var iconSize: CGFloat = 28
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: onToggle) {
            HStack(spacing: PaeoniaSpacing.space12) {
                Image(systemName: item.isDone ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(item.isDone ? .paeoniaAccentPrimary : .paeoniaTextTertiary)
                    .contentTransition(.symbolEffect(.replace))
                    .animation(reduceMotion ? nil : PaeoniaMotion.stateChange, value: item.isDone)
                    // Both symbols get one box, so a ticked row is as tall as the others.
                    .frame(width: iconSize, height: iconSize)
                    .accessibilityHidden(true)
                Text(item.title)
                    .font(PaeoniaTypography.body)
                    .foregroundStyle(item.isDone ? .paeoniaTextSecondary : .paeoniaTextPrimary)
                    .strikethrough(item.isDone)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(Text(item.isDone ? .visitListItemDone : .visitListItemNotDone))
        .accessibilityIdentifier("visit.list.item")
    }
}
