import SwiftUI

/// The partner's battery and weather as two drops of glass hanging off the edge of their portrait on
/// the Us tab: the battery icon at the upper corner and the temperature at the lower one, on the side
/// away from your own avatar (`partnerStatusEdge`). While they show as busy, "Busy" takes the
/// battery's corner. Both open the floating avatar's card, as does the portrait without a story.
/// During a call or while the avatar is unavailable, the sheet shows the same readings.
struct PartnerStatusBadge: View {
    let partnerName: String
    /// The portrait's frame, which the bubbles sit on the edge of.
    let diameter: CGFloat
    /// When the partner's place on the map was recorded, for the sheet. Nil without a map.
    var locationCapturedAt: Date?
    /// The partner has no story, so the portrait under the badge opens their status too.
    var opensFromPortrait = false

    @Environment(PartnerStatusModel.self) private var status: PartnerStatusModel?
    @Environment(\.callBubbleSource) private var overlay
    @Environment(\.partnerStatusEdge) private var edge
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.storyScale) private var scale
    @State private var isShowingSheet = false

    /// Leave room for the side toolbar beside the widest story markers.
    private var compactReadings: Bool {
        dynamicTypeSize.isAccessibilitySize && horizontalSizeClass != .regular
    }

    /// iOS turns its own battery red from here.
    private static let lowBattery = 20

    var body: some View {
        if let status {
            MinuteView { now in
                let summary = PartnerStatusSummary(status.reading, now: now)
                ZStack {
                    if summary.hasBadge || opensFromPortrait {
                        corners(summary)
                    }
                }
                // The first reading comes a moment after the app opens, so the bubbles fade in.
                .animation(reduceMotion ? nil : PaeoniaMotion.stateChange, value: summary.shownBubbles)
            }
            .sheet(isPresented: $isShowingSheet) {
                PartnerStatusSheet(status: status, partnerName: partnerName, locationCapturedAt: locationCapturedAt)
            }
            .preference(key: HomeIsCoveredKey.self, value: isShowingSheet)
        }
    }

    private func open() {
        guard let overlay, overlay.layer == .presence, overlay.shownLayer == .presence else {
            isShowingSheet = true
            return
        }
        overlay.presence.expandStatusCard()
    }

    private func corners(_ summary: PartnerStatusSummary) -> some View {
        // The portrait's edge, 45 degrees above and below its middle.
        let reach = diameter / 2 * 0.5.squareRoot()
        return ZStack {
            if opensFromPortrait {
                Button(action: open) {
                    Color.clear.contentShape(Circle())
                }
                .buttonStyle(.plain)
            }
            hung(at: CGPoint(x: reach, y: -reach)) { upper(summary) }
            if case let .current(temperature, _, _) = summary.weather {
                hung(at: CGPoint(x: reach, y: reach)) {
                    bubbleButton {
                        StatusBubble {
                            Text(verbatim: LockScreenWeather.temperatureText(celsius: temperature, locale: .current))
                                .lineLimit(1)
                                .minimumScaleFactor(0.65)
                                .frame(maxWidth: (compactReadings ? 52 : 70) * scale)
                        }
                    }
                    .accessibilityIdentifier("home.partnerStatus.temperature")
                }
            }
        }
        .frame(width: diameter, height: diameter)
        .animation(reduceMotion ? nil : PaeoniaMotion.stateChange, value: edge)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(.homePartnerStatusTitle(partnerName)))
        .accessibilityValue(Text(PartnerStatusText.spoken(summary)))
        .accessibilityHint(Text(.homePartnerStatusHint))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { open() }
        .accessibilityIdentifier("home.partnerStatus")
    }

    @ViewBuilder
    private func upper(_ summary: PartnerStatusSummary) -> some View {
        if summary.isBusy {
            bubbleButton { BusyBubble() }
        } else if case let .level(percent, isCharging) = summary.battery {
            bubbleButton {
                StatusBubble {
                    Image(systemName: LockScreenBattery.symbolName(percent: percent, isCharging: isCharging))
                        .imageScale(compactReadings ? .small : .medium)
                        .accessibilityHidden(true)
                        .foregroundStyle(
                            percent <= Self.lowBattery && !isCharging ? .paeoniaWarning : .paeoniaTextPrimary
                        )
                }
            }
        }
    }

    /// A bubble with its inner end on the portrait's edge at `point`, from the middle on the outer
    /// side, so only its rounded end crosses into the portrait, however wide the bubble is.
    private func hung(at point: CGPoint, @ViewBuilder bubble: () -> some View) -> some View {
        Color.clear
            .frame(width: 0, height: 0)
            .overlay(alignment: edge == .leading ? .trailing : .leading, content: bubble)
            .offset(x: edge == .leading ? -point.x : point.x, y: point.y)
            // Change sides without sweeping across the portrait or moving its tap target.
            .id(edge)
            .transition(.opacity)
            .modifier(StoryMarkerLabel())
    }

    private func bubbleButton(@ViewBuilder label: () -> some View) -> some View {
        Button(action: open) {
            label()
                .fixedSize()
                .contentShape(MinimumTargetShape())
        }
        .buttonStyle(.plain)
    }
}

/// A small drop's rectangle grown around its middle to the 44-point minimum target, without
/// moving the drop off the portrait's edge as a larger frame would.
nonisolated private struct MinimumTargetShape: Shape {
    func path(in rect: CGRect) -> Path {
        let target = PaeoniaSpacing.compactButtonHeight
        return Path(rect.insetBy(dx: min(0, (rect.width - target) / 2), dy: min(0, (rect.height - target) / 2)))
    }
}

extension EnvironmentValues {
    /// The side of the partner's portrait their status bubbles sit on, away from your own avatar.
    @Entry var partnerStatusEdge: HorizontalEdge = .trailing
}

/// One value by a portrait on the Us tab in its own drop of glass, so the map shows through.
struct StatusBubble<Content: View>: View {
    @ViewBuilder let content: Content

    @Environment(\.storyScale) private var scale

    var body: some View {
        HStack(spacing: PaeoniaSpacing.space2 * scale) {
            content
        }
        .font(.caption2.weight(.semibold).scaled(by: scale))
        .monospacedDigit()
        .foregroundStyle(.paeoniaTextPrimary)
        .padding(.horizontal, PaeoniaSpacing.space8 * scale)
        .padding(.vertical, PaeoniaSpacing.space4 * scale)
        .paeoniaGlassEffect(.regular, in: .capsule)
    }
}

/// "Busy" with an orange dot, the same by either partner's portrait.
struct BusyBubble: View {
    @Environment(\.storyScale) private var scale

    var body: some View {
        StatusBubble {
            Circle()
                .fill(Color.paeoniaWarning)
                .frame(width: 8 * scale, height: 8 * scale)
                .accessibilityHidden(true)
            // A dot alone reads as a recording light, so it says what it means.
            Text(.homePartnerStatusBusy)
        }
        // Keep the label inside the space beside either portrait.
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .accessibilityShowsLargeContentViewer { Text(.homePartnerStatusBusy) }
    }
}
