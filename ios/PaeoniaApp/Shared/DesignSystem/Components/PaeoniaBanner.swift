import AppIntents
import Foundation
import SwiftUI

struct PaeoniaBanner: View {
    let content: PaeoniaBannerContent
    let onDismiss: () -> Void
    var onTap: (() -> Void)?
    var scrolls = false
    var onScroll: (Bool) -> Void = { _ in }

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        HStack(alignment: scrolls || dynamicTypeSize.isAccessibilitySize ? .top : .center, spacing: 0) {
            if scrolls {
                ScrollView { mainContent }
                    .scrollIndicators(.hidden)
                    .scrollBounceBehavior(.basedOnSize)
                    .onScrollPhaseChange { _, phase in onScroll(phase != .idle) }
            } else {
                mainContent
            }
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: dynamicTypeSize.isAccessibilitySize ? 15 : 12, weight: .bold))
                    .foregroundStyle(.paeoniaTextPrimary)
                    .frame(width: dismissSize, height: dismissSize)
                    .background(Color.paeoniaTextPrimary.paeoniaShade(.subtle), in: Circle())
                    .frame(width: PaeoniaSpacing.compactButtonHeight, height: PaeoniaSpacing.compactButtonHeight)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.paeoniaPressableIcon)
            .accessibilityLabel(Text(.appBannerDismissButton))
            .accessibilityIdentifier("app.banner.dismiss")
        }
        .foregroundStyle(.paeoniaTextPrimary)
        .padding(.leading, PaeoniaSpacing.space16)
        .padding(.trailing, PaeoniaSpacing.space4)
        .padding(.vertical, PaeoniaSpacing.space8)
        .frame(minHeight: 60)
        .appEntityIdentifier(content.appEntityIdentifier)
        .accessibilityElement(children: .contain)
        .accessibilityAction(named: Text(.appBannerDismissButton), onDismiss)
        .accessibilityAction(.escape, onDismiss)
    }

    private var dismissSize: CGFloat {
        dynamicTypeSize.isAccessibilitySize ? PaeoniaSpacing.space40 : 28
    }

    @ViewBuilder
    private var mainContent: some View {
        if let onTap {
            Button(action: onTap) {
                mainContentLabel
            }
            .buttonStyle(.paeoniaPressableRow)
            .accessibilityIdentifier("app.banner.open")
        } else {
            mainContentLabel
        }
    }

    private var messageLines: Int? {
        guard content.style == .info, content.isTappable else { return nil }
        return dynamicTypeSize.isAccessibilitySize ? 2 : 3
    }

    private var mainContentLabel: some View {
        HStack(spacing: PaeoniaSpacing.space12) {
            if !dynamicTypeSize.isAccessibilitySize {
                leadingIcon
                    .frame(width: 32, height: 32)
            }
            VStack(alignment: .leading, spacing: PaeoniaSpacing.space2) {
                if let title = content.titleText {
                    Text(verbatim: title)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(content.isTappable ? 2 : nil)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text(verbatim: content.message)
                    .font(.subheadline)
                    // A partner's long message shows as a preview. The whole
                    // message is in the chat the banner opens. Errors are ours and short.
                    .lineLimit(messageLines)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, PaeoniaSpacing.space4)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private var leadingIcon: some View {
        if let gameKind = content.gameKind {
            PaeoniaBannerGameIcon(kind: gameKind)
        } else if let avatar = content.avatar {
            Image(uiImage: avatar)
                .resizable()
                .scaledToFill()
                .clipShape(Circle())
                .accessibilityHidden(true)
        } else {
            Image(systemName: content.systemImage ?? iconName)
                .font(.system(size: 19, weight: .semibold))
                .foregroundStyle(content.style == .error ? Color.paeoniaError : .paeoniaTextPrimary)
                .accessibilityHidden(true)
        }
    }

    private var iconName: String {
        switch content.style {
        case .error: "exclamationmark.circle.fill"
        case .info: "bell.badge"
        }
    }
}

private struct PaeoniaBannerModifier: ViewModifier {
    let center: PaeoniaBannerCenter
    let isRoot: Bool
    let onTap: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hostID = UUID()

    private var banner: PaeoniaBannerContent? {
        center.isActiveHost(hostID) ? center.visibleContent : nil
    }

    func body(content: Content) -> some View {
        content
            .overlayPreferenceValue(PaeoniaBannerBottomEdgeKey.self) { bottomEdge in
                GeometryReader { proxy in
                    let contentBottom = proxy.frame(in: .global).maxY
                    if let banner {
                        PaeoniaBannerPresentation(content: banner, center: center, onTap: onTap)
                            .id(banner.id)
                            .transition(bannerTransition)
                            // Inside the margins, not padded by them, which put it off center in an iPad
                            // sheet that is only a little wider than the banner.
                            .frame(
                                maxWidth: min(560, max(0, proxy.widthInsideMargins)),
                                maxHeight: max(120, proxy.size.height * 0.35), alignment: .bottom
                            )
                            .padding(.bottom, PaeoniaSpacing.space8
                                + max(0, contentBottom - (bottomEdge ?? contentBottom)))
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    }
                }
                .animation(bannerAnimation, value: banner?.id)
            }
            .onAppear { center.registerHost(hostID, isRoot: isRoot) }
            .onDisappear { center.unregisterHost(hostID) }
    }

    private var bannerTransition: AnyTransition {
        reduceMotion ? .opacity : .offset(y: PaeoniaSpacing.space20).combined(with: .opacity)
    }

    private var bannerAnimation: Animation {
        reduceMotion ? PaeoniaMotion.buttonPress : PaeoniaMotion.banner
    }
}

/// A tap or a swipe up opens a banner that opens something, and a swipe down dismisses
/// any banner, in every banner host.
private struct PaeoniaBannerPresentation: View {
    let content: PaeoniaBannerContent
    let center: PaeoniaBannerCenter
    let onTap: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dragOffset: CGFloat = 0
    @State private var isDismissing = false
    /// Resets to false when the drag ends or the system cancels it, so a cancelled
    /// drag still springs back and restarts the auto-dismiss timer.
    @GestureState private var isDragging = false

    var body: some View {
        ViewThatFits(in: .vertical) {
            PaeoniaBanner(content: content, onDismiss: dismiss, onTap: open)
                .fixedSize(horizontal: false, vertical: true)
                .gesture(swipe)
            // When the message needs to scroll, keep the close button in reach
            // and let the scroll view own vertical drags.
            PaeoniaBanner(content: content, onDismiss: dismiss, onTap: open, scrolls: true) { paused in
                center.setDismissTimerPaused(paused, for: content.id)
            }
        }
        .modifier(PaeoniaBannerSurface())
        .partnerOverlayRegion(.banner)
        .offset(y: dragOffset)
        .onDisappear { center.setDismissTimerPaused(false, for: content.id) }
        .onChange(of: isDragging) { _, dragging in
            center.setDismissTimerPaused(dragging, for: content.id)
            if !dragging, !isDismissing, dragOffset != 0 {
                settleBack()
            }
        }
    }

    private func dismiss() {
        isDismissing = true
        center.acknowledge(id: content.id)
    }

    private var open: (() -> Void)? {
        guard content.isTappable else { return nil }
        return {
            guard center.content?.id == content.id, !isDismissing else { return }
            dismiss()
            (content.action ?? onTap)()
        }
    }

    private var swipe: some Gesture {
        DragGesture(minimumDistance: 10)
            .updating($isDragging) { _, state, _ in state = true }
            .onChanged { value in
                let moved = value.translation.height
                // A pull toward the content meets increasing resistance.
                let pull = PaeoniaSpacing.space24
                dragOffset = moved >= 0 ? moved : open == nil ? 0 : moved * pull / (pull * 2 - moved)
            }
            .onEnded { value in
                if value.translation.height > 28 || value.predictedEndTranslation.height > 80 {
                    dismiss()
                } else if let open, value.translation.height < -28 || value.predictedEndTranslation.height < -80 {
                    open()
                } else {
                    settleBack()
                }
            }
    }

    private func settleBack() {
        withAnimation(reduceMotion ? nil : PaeoniaMotion.dragRelease) {
            dragOffset = 0
        }
    }
}

private struct PaeoniaBannerHold: ViewModifier {
    /// Missing in previews.
    @Environment(PaeoniaBannerCenter.self) private var center: PaeoniaBannerCenter?
    @State private var id = UUID()

    func body(content: Content) -> some View {
        content
            .onAppear { center?.hold(id) }
            .onDisappear { center?.release(id) }
    }
}

extension View {
    /// No banner shows anywhere in the app while this view is on screen. What still matters shows
    /// when it goes away.
    func holdsPaeoniaBanners() -> some View {
        modifier(PaeoniaBannerHold())
    }

    /// The frontmost screen or sheet draws the shared banner above its bottom safe area.
    func paeoniaBanner(
        _ center: PaeoniaBannerCenter,
        isRoot: Bool = false,
        onTap: @escaping () -> Void = {}
    ) -> some View {
        modifier(PaeoniaBannerModifier(center: center, isRoot: isRoot, onTap: onTap))
    }
}
