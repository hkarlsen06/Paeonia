import SwiftUI
import UIKit

// Semantic roles for the single plum theme. PaeoniaShared/PaeoniaPalette.swift
// owns the palette and the app/widget brand roles.

nonisolated extension Color {
    static let paeoniaBackgroundPrimary = PaeoniaBrandColors.background
    static let paeoniaBackgroundSecondary = PaeoniaPalette.plumDeep
    static let paeoniaBackgroundElevated = PaeoniaPalette.plumRaised

    static let paeoniaSurfacePrimary = PaeoniaPalette.plumRaised
    static let paeoniaSurfaceSecondary = PaeoniaPalette.plumSurfaceLow
    static let paeoniaSurfacePressed = PaeoniaPalette.plumPressed
    static let paeoniaSurfaceHighlight = PaeoniaPalette.plumPressed
    static let paeoniaSurfaceDisabled = PaeoniaPalette.plumSurfaceLow
    static let paeoniaBorder = Color("ControlBorder")
    static let paeoniaOutgoingMessage = PaeoniaPalette.outgoingMessage

    static let paeoniaTextPrimary = PaeoniaBrandColors.textPrimary
    static let paeoniaTextSecondary = PaeoniaBrandColors.textSecondary
    static let paeoniaTextTertiary = Color("TextTertiary")
    static let paeoniaTextInverse = PaeoniaPalette.plumDeep

    /// Only what a person can tap, and the edge of a card that waits for them.
    static let paeoniaAccentPrimary = PaeoniaBrandColors.accent
    static let paeoniaAccentPressed = PaeoniaPalette.petalPressed
    /// The fill behind an accent icon, and a selected option's fill.
    static let paeoniaAccentWell = PaeoniaBrandColors.accent.paeoniaShade(.subtle)
    static let paeoniaAccentEdge = PaeoniaBrandColors.accent.paeoniaShade(.strong)
    static let paeoniaAccentGlow = PaeoniaBrandColors.accent.paeoniaShade(.soft)
    /// Decoration that is not tappable, such as a heart, an eyebrow or an ornamental icon.
    static let paeoniaOrnament = PaeoniaPalette.rose
    static let paeoniaBackdropGlow = PaeoniaPalette.lavender
    static let paeoniaPresence = PaeoniaPalette.mint
    static let paeoniaSuccess = PaeoniaPalette.green
    static let paeoniaWarning = PaeoniaPalette.orange
    static let paeoniaError = PaeoniaPalette.coralWarm
    static let paeoniaErrorText = PaeoniaPalette.coralWarm
    /// Ending a call, declining, discarding or deleting.
    static let paeoniaDestructive = PaeoniaPalette.coralLight
    static let paeoniaDestructivePressed = PaeoniaPalette.coralBright
    static let paeoniaRecording = PaeoniaPalette.coralLight
    static let paeoniaSyncPending = PaeoniaPalette.orange
    /// Wins, scores and milestones.
    static let paeoniaCelebration = PaeoniaPalette.gold
    /// Something the partner left that opens once this person answers too.
    static let paeoniaPartnerWaiting = PaeoniaPalette.lavender
    static let paeoniaShadow = PaeoniaPalette.plumShadow

    static let paeoniaMe = PaeoniaPalette.petalPale
    static let paeoniaPartner = PaeoniaPalette.petalWarm
    static let paeoniaPartnerText = PaeoniaPalette.petalWarmLight
    static let paeoniaMemory = PaeoniaPalette.petalMist
    static let paeoniaWidgetDrawing = PaeoniaPalette.blush

    // Drawing pens. A drawing may keep a pen's color, so a pen never changes its value.
    static let paeoniaInkPetal = PaeoniaPalette.petalLight
    static let paeoniaInkPink = PaeoniaPalette.pink
    static let paeoniaInkGreen = PaeoniaPalette.green
    static let paeoniaInkGold = PaeoniaPalette.gold
    static let paeoniaInkBlue = PaeoniaPalette.blue
    static let paeoniaInkLavender = PaeoniaPalette.lavender

    // The peonies drawn in code, such as the streak sheet's milestone stem.
    static let paeoniaStem = PaeoniaPalette.mint
    static let paeoniaPeonyPetal = PaeoniaPalette.petalWarm
    static let paeoniaPeonyHeart = PaeoniaPalette.petalMist
    // The envelope's paper where code draws it beside its art, and the letter inside.
    static let paeoniaEnvelopePaper = PaeoniaPalette.blush
}

nonisolated extension UIColor {
    static let paeoniaBackgroundPrimary = UIColor(Color.paeoniaBackgroundPrimary)
    static let paeoniaAccentPrimary = UIColor(PaeoniaPalette.petalLight)
    static let paeoniaMe = UIColor(PaeoniaPalette.petalPale)
    static let paeoniaPartner = UIColor(PaeoniaPalette.petalWarm)
    static let paeoniaSuccess = UIColor(PaeoniaPalette.green)
    static let paeoniaWidgetDrawing = UIColor(PaeoniaPalette.blush)
    static let paeoniaInkPetal = UIColor(PaeoniaPalette.petalLight)
    static let paeoniaInkPink = UIColor(PaeoniaPalette.pink)
    static let paeoniaInkGreen = UIColor(PaeoniaPalette.green)
    static let paeoniaInkGold = UIColor(PaeoniaPalette.gold)
    static let paeoniaInkBlue = UIColor(PaeoniaPalette.blue)
    static let paeoniaInkLavender = UIColor(PaeoniaPalette.lavender)
}

nonisolated extension ShapeStyle where Self == Color {
    static var paeoniaBackgroundPrimary: Color { Color.paeoniaBackgroundPrimary }
    static var paeoniaBackgroundSecondary: Color { Color.paeoniaBackgroundSecondary }
    static var paeoniaBackgroundElevated: Color { Color.paeoniaBackgroundElevated }
    static var paeoniaSurfacePrimary: Color { Color.paeoniaSurfacePrimary }
    static var paeoniaSurfaceSecondary: Color { Color.paeoniaSurfaceSecondary }
    static var paeoniaSurfaceHighlight: Color { Color.paeoniaSurfaceHighlight }
    static var paeoniaBorder: Color { Color.paeoniaBorder }
    static var paeoniaTextPrimary: Color { Color.paeoniaTextPrimary }
    static var paeoniaTextSecondary: Color { Color.paeoniaTextSecondary }
    static var paeoniaTextTertiary: Color { Color.paeoniaTextTertiary }
    static var paeoniaTextInverse: Color { Color.paeoniaTextInverse }
    static var paeoniaAccentPrimary: Color { Color.paeoniaAccentPrimary }
    static var paeoniaAccentPressed: Color { Color.paeoniaAccentPressed }
    static var paeoniaAccentWell: Color { Color.paeoniaAccentWell }
    static var paeoniaAccentEdge: Color { Color.paeoniaAccentEdge }
    static var paeoniaAccentGlow: Color { Color.paeoniaAccentGlow }
    static var paeoniaOrnament: Color { Color.paeoniaOrnament }
    static var paeoniaPresence: Color { Color.paeoniaPresence }
    static var paeoniaSuccess: Color { Color.paeoniaSuccess }
    static var paeoniaWarning: Color { Color.paeoniaWarning }
    static var paeoniaError: Color { Color.paeoniaError }
    static var paeoniaErrorText: Color { Color.paeoniaErrorText }
    static var paeoniaDestructive: Color { Color.paeoniaDestructive }
    static var paeoniaRecording: Color { Color.paeoniaRecording }
    static var paeoniaSyncPending: Color { Color.paeoniaSyncPending }
    static var paeoniaCelebration: Color { Color.paeoniaCelebration }
    static var paeoniaPartnerWaiting: Color { Color.paeoniaPartnerWaiting }
    static var paeoniaShadow: Color { Color.paeoniaShadow }
    static var paeoniaMe: Color { Color.paeoniaMe }
    static var paeoniaPartner: Color { Color.paeoniaPartner }
    static var paeoniaPartnerText: Color { Color.paeoniaPartnerText }
    static var paeoniaMemory: Color { Color.paeoniaMemory }
    static var paeoniaWidgetDrawing: Color { Color.paeoniaWidgetDrawing }
    static var paeoniaStem: Color { Color.paeoniaStem }
}

extension View {
    /// A screen's background, painted under the keyboard too. Use it on any screen
    /// that can show a keyboard.
    ///
    /// `.background(.paeoniaBackgroundPrimary)` stops at the top of the keyboard's
    /// area. The iOS 26 keyboard draws its rounded panel a little lower, so the black
    /// container behind the screen shows in that gap and beside the corners.
    func paeoniaScreenBackground(_ color: Color = .paeoniaBackgroundPrimary) -> some View {
        background {
            color.ignoresSafeArea()
        }
    }
}
