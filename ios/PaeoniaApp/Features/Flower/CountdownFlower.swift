import SwiftUI

/// The couple's flower on a screen that counts down. It stands as far open as the days left say,
/// and opens all the way on the day. When the screen opens it moves from yesterday's flower to
/// today's. It also follows a day that passes, a date that moves, and a date that goes away.
struct CountdownFlower: View {
    /// Zero or less on the day. Nil is a bud that waits for a date.
    let daysLeft: Int?
    /// False on the later days of a visit, when the flower opened days ago.
    var opensToday = true
    var height: CGFloat = 280
    /// Shared between two places on one screen that take turns showing the flower.
    var memory = CountdownFlowerMemory()

    @State private var play = PeonyPlay.waiting
    @State private var canDraw = false
    /// A list keeps a row that left, so the same view can come back after another one showed the flower.
    @State private var isOnScreen = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let flower = Self.flower(daysLeft: daysLeft)
        let height = dynamicTypeSize.isAccessibilitySize ? height * 0.7 : height
        GeometryReader { space in
            PeonyView(motion: play, stage: stage(in: space.size)) {
                canDraw = true
                show()
            }
        }
        .frame(height: height)
        // The stem has no end, so it fades out.
        .mask {
            LinearGradient(
                stops: [.init(color: .black, location: flower.stemFadesAt), .init(color: .clear, location: 1)],
                startPoint: .top, endPoint: .bottom)
        }
        .background { glow(flower, height: height) }
        .opacity(play == .waiting ? 0 : 1)
        .animation(.easeOut(duration: PaeoniaMotion.motionDefault), value: play == .waiting)
        .onChange(of: daysLeft) { show() }
        .onAppear {
            isOnScreen = true
            show()
        }
        .onDisappear { isOnScreen = false }
        .allowsHitTesting(false)
        .accessibilityElement()
        .accessibilityAddTraits(.isImage)
        .accessibilityLabel(Text(label))
        // The count is the news, so VoiceOver says it before the flower.
        .accessibilitySortPriority(-1)
    }

    private var label: LocalizedStringResource {
        switch daysLeft {
        case nil: .flowerCountdownBud
        case let days? where days <= 0: .flowerCountdownOpen
        default: .flowerCountdownOpening
        }
    }

    /// A light of its own, because the flower's would end at the edge of its view.
    private func glow(_ flower: PeonyFlower, height: CGFloat) -> some View {
        let light = PaeoniaPalette.petalLight.paeoniaShade(.soft).opacity(0.4 + 0.6 * flower.first.opening)
        return RadialGradient(
            // Falls off slower and slower, so the light has no edge.
            stops: [0, 0.2, 0.4, 0.6, 0.8, 1].map { far in
                .init(color: light.opacity(pow(1 - far, 2)), location: far)
            },
            center: UnitPoint(x: 0.5, y: 0.47), startRadius: height * 0.1, endRadius: height * 0.47)
    }

    private func stage(in size: CGSize) -> PeonyStage {
        PeonyStage(
            size: size, center: CGPoint(x: size.width / 2, y: size.height * 0.47),
            unit: min(size.width * 0.38, size.height * 0.375))
    }

    /// Moves to the flower of the day from the one this screen showed last.
    private func show() {
        guard canDraw, isOnScreen else { return }
        let flower = Self.flower(daysLeft: daysLeft)
        if memory.shown == nil, let daysLeft {
            memory.shown = opensToday ? Self.flower(daysLeft: max(daysLeft, 0) + 1) : flower
        }
        let shown = memory.shown ?? flower
        guard shown != flower || play.destination != flower else { return }
        memory.shown = flower
        play = reduceMotion || shown == flower
            ? .still(flower)
            : .turning(PeonyTurn(from: shown, to: flower, since: .now, length: flower.first.heart > 0 ? 2.1 : 1.5))
    }

    private static func flower(daysLeft: Int?) -> PeonyFlower {
        var flower = daysLeft.map(PeonyFlower.init(daysLeft:)) ?? .bud
        flower.glow = 0
        return flower
    }
}

/// The flower a screen showed last, so the next one starts from it.
final class CountdownFlowerMemory {
    var shown: PeonyFlower?
}

#if DEBUG
#Preview {
    VStack {
        CountdownFlower(daysLeft: 12)
        CountdownFlower(daysLeft: 0)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(.paeoniaBackgroundPrimary)
}
#endif
