import SwiftUI

struct RecapView: View {
    let model: RecapViewModel
    let recap: AnniversaryRecap

    @Environment(\.dismiss) private var dismiss
    @State private var page: RecapPage

    private static let pageIndicatorClearance: CGFloat = 48
    private static let peonyWidth: CGFloat = 228
    @State private var sharing: PaeoniaShareable?

    init(model: RecapViewModel, recap: AnniversaryRecap, initialPage: RecapPage = .intro) {
        self.model = model
        self.recap = recap
        _page = State(initialValue: initialPage)
    }

    private var numbers: [RecapNumber] { RecapNumber.numbers(recap.counts) }
    private var moments: [LookBackItem] { model.moments[recap.anniversaryDate] ?? [] }

    private var pages: [RecapPage] {
        [.intro] + numbers.map { .number($0.id) } + (moments.isEmpty ? [] : [.moments]) + [.summary]
    }

    var body: some View {
        NavigationStack {
            TabView(selection: $page) {
                ForEach(pages, id: \.self) { page in
                    GeometryReader { proxy in
                        ScrollView {
                            content(for: page)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.vertical, PaeoniaSpacing.space24)
                                .frame(minHeight: max(0, proxy.size.height - Self.pageIndicatorClearance))
                                .paeoniaReadableWidth(in: proxy)
                        }
                        .scrollIndicators(.hidden)
                        .scrollBounceBehavior(.basedOnSize)
                        // The page ends above the page dots, so no text ever sits under them.
                        .padding(.bottom, Self.pageIndicatorClearance)
                    }
                    .tag(page)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .always))
            .indexViewStyle(.page(backgroundDisplayMode: .always))
            .background { PaeoniaGlowBackground() }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    PaeoniaToolbarClose { dismiss() }
                        .accessibilityIdentifier("recap.done")
                }
            }
        }
        .presentationBackground(.paeoniaBackgroundPrimary)
        .task(id: recap.anniversaryDate) {
            await model.loadMoments(for: recap)
        }
        // Opened again, from the card or a push, the recap starts on its first page.
        .onDisappear { page = .intro }
        .paeoniaShareSheet(item: $sharing)
    }

    @ViewBuilder
    private func content(for page: RecapPage) -> some View {
        switch page {
        case .intro:
            intro
        case let .number(id):
            if let number = numbers.first(where: { $0.id == id }) {
                RecapNumberPage(number: number, countedOn: recap.countedOn, isSelected: self.page == page)
            }
        case .moments:
            momentsPage
        case .summary:
            summary
        }
    }

    private var intro: some View {
        VStack(spacing: PaeoniaSpacing.space12) {
            Image(.welcomePeonyPair)
                .resizable()
                .scaledToFit()
                .frame(maxWidth: Self.peonyWidth)
                .padding(.bottom, PaeoniaSpacing.space20)
                .accessibilityHidden(true)
            Text(RecapCopy.yearsTitle(recap.years))
                .font(.system(.largeTitle, design: .serif, weight: .semibold))
                .foregroundStyle(.paeoniaTextPrimary)
                .accessibilityAddTraits(.isHeader)
            Text(RecapCopy.periodLine(recap))
                .font(PaeoniaTypography.body)
                .foregroundStyle(.paeoniaTextSecondary)
        }
        .fixedSize(horizontal: false, vertical: true)
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .accessibilityIdentifier("recap.page.intro")
    }

    private var momentsPage: some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space16) {
            Text(recap.sinceJoined ? .recapMomentsTitleSinceJoined : .recapMomentsTitle)
                .font(PaeoniaTypography.collectionHeroTitle)
                .foregroundStyle(.paeoniaTextPrimary)
                .accessibilityAddTraits(.isHeader)
            ForEach(Array(moments.enumerated()), id: \.offset) { _, item in
                PaeoniaCard {
                    LookBackContent(
                        item: item,
                        currentUserID: model.people.currentUserID,
                        partnerName: model.people.partnerName,
                        thumbnailLoader: model.thumbnailLoader,
                        showsFullText: true
                    )
                }
                .paeoniaMarginOffset()
            }
        }
        .accessibilityIdentifier("recap.page.moments")
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space24) {
            VStack(alignment: .leading, spacing: PaeoniaSpacing.space4) {
                Text(RecapCopy.yearsTitle(recap.years))
                    .font(PaeoniaTypography.collectionHeroTitle)
                    .foregroundStyle(.paeoniaTextPrimary)
                    .accessibilityAddTraits(.isHeader)
                Text(RecapCopy.periodLine(recap))
                    .font(PaeoniaTypography.body)
                    .foregroundStyle(.paeoniaTextSecondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            RecapNumberList(numbers: numbers, countedOn: recap.countedOn)
            Button {
                PaeoniaHaptics.selection()
                sharing = shareable
            } label: {
                Label { Text(.commonShare) } icon: { Image(systemName: "square.and.arrow.up") }
            }
            .buttonStyle(PaeoniaPrimaryButtonStyle())
            .accessibilityIdentifier("recap.share")
        }
        .accessibilityIdentifier("recap.page.summary")
    }

    private var shareable: PaeoniaShareable {
        let card = RecapShareCard(
            title: String(localized: RecapCopy.yearsTitle(recap.years)),
            names: RecapShareCard.names(model.people.currentName, model.people.partnerSharedName),
            period: RecapCopy.periodRange(recap),
            numbers: numbers,
            countedOn: recap.countedOn
        )
        return PaeoniaShareable(title: String(localized: RecapCopy.yearsTitle(recap.years))) {
            PaeoniaShareRenderer.png(card)
        }
    }
}

enum RecapPage: Hashable {
    case intro
    case number(String)
    case moments
    case summary
}

nonisolated enum RecapCopy {
    static func yearsTitle(_ years: Int) -> LocalizedStringResource {
        years == 1 ? .recapTitleYearsOne : .recapTitleYears(years.formatted())
    }

    static func periodLine(_ recap: AnniversaryRecap) -> LocalizedStringResource {
        let start = date(recap.periodStart)
        let end = lastDay(recap)?.formatted(.dateTime.day().month(.wide).year()) ?? recap.periodEnd
        return recap.sinceJoined ? .recapPeriodSinceJoined(start, end) : .recapPeriodYear(start, end)
    }

    /// The days the recap counts, such as "14 September 2025 – 13 September 2026".
    static func periodRange(_ recap: AnniversaryRecap) -> String {
        guard let start = RecapCalendar.displayDate(recap.periodStart), let end = lastDay(recap), start < end
        else { return "\(recap.periodStart) – \(recap.periodEnd)" }
        return (start..<end).formatted(.interval.day().month(.wide).year())
    }

    /// The last day a recap counts: the day before its anniversary, whose content goes in the next one.
    static func lastDay(_ recap: AnniversaryRecap) -> Date? {
        RecapCalendar.displayDate(recap.periodEnd)
            .flatMap { Calendar(identifier: .gregorian).date(byAdding: .day, value: -1, to: $0) }
    }

    static func date(_ day: String) -> String {
        RecapCalendar.displayDate(day)?.formatted(.dateTime.day().month(.wide).year()) ?? day
    }
}

/// One number, which counts up from 0 when its page first comes into view.
private struct RecapNumberPage: View {
    let number: RecapNumber
    let countedOn: String
    let isSelected: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .largeTitle) private var countSize: CGFloat = 88
    @State private var hasRevealed = false

    private var shown: Int { hasRevealed || reduceMotion ? number.value : 0 }

    var body: some View {
        VStack(spacing: PaeoniaSpacing.space12) {
            Image(systemName: number.symbol)
                .font(.system(size: 36, weight: .semibold))
                .foregroundStyle(.paeoniaOrnament)
                .accessibilityHidden(true)
            Text(shown.formatted())
                .font(.system(size: min(countSize, 120), weight: .bold, design: .rounded))
                .minimumScaleFactor(0.35)
                .lineLimit(1)
                .foregroundStyle(.paeoniaTextPrimary)
                .paeoniaRollingNumber(Double(shown))
                .accessibilityLabel(Text(number.value.formatted()))
            Text(number.label)
                .font(PaeoniaTypography.collectionHeroTitle)
                .foregroundStyle(.paeoniaTextPrimary)
            if let detail = number.detail(countedOn: countedOn) {
                Text(detail)
                    .font(PaeoniaTypography.body)
                    .foregroundStyle(.paeoniaTextSecondary)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("recap.page.\(number.id)")
        .onChange(of: isSelected, initial: true) { _, selected in
            guard selected, !hasRevealed else { return }
            withAnimation(reduceMotion ? nil : PaeoniaMotion.celebrationReveal) {
                hasRevealed = true
            }
        }
    }
}

struct RecapNumberList: View {
    let numbers: [RecapNumber]
    let countedOn: String

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let widestCount = (numbers.map(\.value).max() ?? 0).formatted()
        // At accessibility sizes the label goes under the number, so the icon never covers it.
        let row = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: PaeoniaSpacing.space4))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: PaeoniaSpacing.space12))
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space12) {
            ForEach(numbers) { number in
                row {
                    HStack(alignment: .firstTextBaseline, spacing: PaeoniaSpacing.space12) {
                        Image(systemName: number.symbol)
                            .foregroundStyle(.paeoniaOrnament)
                            .frame(minWidth: 24)
                            .accessibilityHidden(true)
                        ZStack(alignment: .trailing) {
                            if !dynamicTypeSize.isAccessibilitySize {
                                Text(widestCount).hidden().accessibilityHidden(true)
                            }
                            Text(number.value.formatted())
                        }
                        .font(PaeoniaTypography.bodyEmphasis.monospacedDigit())
                        .foregroundStyle(.paeoniaTextPrimary)
                    }
                    label(for: number)
                        .font(PaeoniaTypography.body)
                        .foregroundStyle(.paeoniaTextSecondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityElement(children: .combine)
            }
        }
    }

    private func label(for number: RecapNumber) -> Text {
        if number.isAllTime {
            let allTime = String(localized: .recapNumberAllTimeShort(RecapCopy.date(countedOn)))
            return Text(verbatim: "\(String(localized: number.label)) · \(allTime)")
        }
        if let hoursTalking = number.hoursTalking {
            return Text(verbatim: "\(String(localized: number.label)) · \(String(localized: hoursTalking))")
        }
        return Text(number.label)
    }
}
