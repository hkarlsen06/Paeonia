import SwiftUI
import UIKit

// Semantic roles for the single plum theme. PaeoniaShared/PaeoniaPalette.swift
// owns the palette and the app/widget brand roles.

nonisolated extension Color {
    package static let paeoniaBackgroundPrimary = PaeoniaBrandColors.background
    package static let paeoniaBackgroundSecondary = PaeoniaPalette.plumDeep
    package static let paeoniaBackgroundElevated = PaeoniaPalette.plumRaised

    package static let paeoniaSurfacePrimary = PaeoniaPalette.plumRaised
    package static let paeoniaSurfaceSecondary = PaeoniaPalette.plumSurfaceLow
    package static let paeoniaSurfacePressed = PaeoniaPalette.plumPressed
    package static let paeoniaSurfaceHighlight = PaeoniaPalette.plumPressed
    package static let paeoniaSurfaceDisabled = PaeoniaPalette.plumSurfaceLow
    package static let paeoniaBorder = Color("ControlBorder")
    package static let paeoniaOutgoingMessage = PaeoniaPalette.outgoingMessage

    package static let paeoniaTextPrimary = PaeoniaBrandColors.textPrimary
    package static let paeoniaTextSecondary = PaeoniaBrandColors.textSecondary
    package static let paeoniaTextTertiary = Color("TextTertiary")
    package static let paeoniaTextInverse = PaeoniaPalette.plumDeep

    /// Only what a person can tap, and the edge of a card that waits for them.
    package static let paeoniaAccentPrimary = PaeoniaBrandColors.accent
    package static let paeoniaAccentPressed = PaeoniaPalette.petalPressed
    /// The fill behind an accent icon, and a selected option's fill.
    package static let paeoniaAccentWell = PaeoniaBrandColors.accent.paeoniaShade(.subtle)
    package static let paeoniaAccentEdge = PaeoniaBrandColors.accent.paeoniaShade(.strong)
    static let paeoniaAccentGlow = PaeoniaBrandColors.accent.paeoniaShade(.soft)
    /// Decoration that is not tappable, such as a heart, an eyebrow or an ornamental icon.
    package static let paeoniaOrnament = PaeoniaPalette.rose
    package static let paeoniaBackdropGlow = PaeoniaPalette.lavender
    package static let paeoniaPresence = PaeoniaPalette.mint
    package static let paeoniaSuccess = PaeoniaPalette.green
    package static let paeoniaWarning = PaeoniaPalette.orange
    package static let paeoniaError = PaeoniaPalette.coralWarm
    package static let paeoniaErrorText = PaeoniaPalette.coralWarm
    /// Ending a call, declining, discarding or deleting.
    package static let paeoniaDestructive = PaeoniaPalette.coralLight
    package static let paeoniaDestructivePressed = PaeoniaPalette.coralBright
    package static let paeoniaRecording = PaeoniaPalette.coralLight
    package static let paeoniaSyncPending = PaeoniaPalette.orange
    /// Wins, scores and milestones.
    package static let paeoniaCelebration = PaeoniaPalette.gold
    /// Something the partner left that opens once this person answers too.
    package static let paeoniaPartnerWaiting = PaeoniaPalette.lavender
    package static let paeoniaShadow = PaeoniaPalette.plumShadow

    package static let paeoniaMe = PaeoniaPalette.petalPale
    package static let paeoniaPartner = PaeoniaPalette.petalWarm
    package static let paeoniaPartnerText = PaeoniaPalette.petalWarmLight
    package static let paeoniaMemory = PaeoniaPalette.petalMist
    package static let paeoniaWidgetDrawing = PaeoniaPalette.blush

    // Drawing pens. A drawing may keep a pen's color, so a pen never changes its value.
    package static let paeoniaInkPetal = PaeoniaPalette.petalLight
    package static let paeoniaInkPink = PaeoniaPalette.pink
    package static let paeoniaInkGreen = PaeoniaPalette.green
    package static let paeoniaInkGold = PaeoniaPalette.gold
    package static let paeoniaInkBlue = PaeoniaPalette.blue
    package static let paeoniaInkLavender = PaeoniaPalette.lavender

    // The peonies drawn in code, such as the streak sheet's milestone stem.
    package static let paeoniaStem = PaeoniaPalette.mint
    package static let paeoniaPeonyPetal = PaeoniaPalette.petalWarm
    package static let paeoniaPeonyHeart = PaeoniaPalette.petalMist
    // The envelope's paper where code draws it beside its art.
    package static let paeoniaEnvelopePaper = PaeoniaPalette.blush
    // The paper of every letter and note, and the ink on it (`PaeoniaPaper`).
    package static let paeoniaPaper = PaeoniaPalette.petalPaper
    package static let paeoniaPaperInk = PaeoniaPalette.plum
    package static let paeoniaPaperInkSecondary = PaeoniaPalette.plumPressed
    package static let paeoniaPaperHint = PaeoniaPalette.plumPressed.paeoniaShade(.dense)
}

nonisolated extension UIColor {
    package static let paeoniaBackgroundPrimary = UIColor(Color.paeoniaBackgroundPrimary)
    package static let paeoniaAccentPrimary = UIColor(PaeoniaPalette.petalLight)
    package static let paeoniaMe = UIColor(PaeoniaPalette.petalPale)
    package static let paeoniaPartner = UIColor(PaeoniaPalette.petalWarm)
    package static let paeoniaSuccess = UIColor(PaeoniaPalette.green)
    package static let paeoniaWidgetDrawing = UIColor(PaeoniaPalette.blush)
    package static let paeoniaInkPetal = UIColor(PaeoniaPalette.petalLight)
    package static let paeoniaInkPink = UIColor(PaeoniaPalette.pink)
    package static let paeoniaInkGreen = UIColor(PaeoniaPalette.green)
    package static let paeoniaInkGold = UIColor(PaeoniaPalette.gold)
    package static let paeoniaInkBlue = UIColor(PaeoniaPalette.blue)
    package static let paeoniaInkLavender = UIColor(PaeoniaPalette.lavender)
}

nonisolated extension ShapeStyle where Self == Color {
    package static var paeoniaBackgroundPrimary: Color { Color.paeoniaBackgroundPrimary }
    package static var paeoniaBackgroundSecondary: Color { Color.paeoniaBackgroundSecondary }
    package static var paeoniaBackgroundElevated: Color { Color.paeoniaBackgroundElevated }
    package static var paeoniaSurfacePrimary: Color { Color.paeoniaSurfacePrimary }
    package static var paeoniaSurfaceSecondary: Color { Color.paeoniaSurfaceSecondary }
    package static var paeoniaSurfaceHighlight: Color { Color.paeoniaSurfaceHighlight }
    package static var paeoniaBorder: Color { Color.paeoniaBorder }
    package static var paeoniaTextPrimary: Color { Color.paeoniaTextPrimary }
    package static var paeoniaTextSecondary: Color { Color.paeoniaTextSecondary }
    package static var paeoniaTextTertiary: Color { Color.paeoniaTextTertiary }
    package static var paeoniaTextInverse: Color { Color.paeoniaTextInverse }
    package static var paeoniaAccentPrimary: Color { Color.paeoniaAccentPrimary }
    package static var paeoniaAccentPressed: Color { Color.paeoniaAccentPressed }
    package static var paeoniaAccentWell: Color { Color.paeoniaAccentWell }
    package static var paeoniaAccentEdge: Color { Color.paeoniaAccentEdge }
    static var paeoniaAccentGlow: Color { Color.paeoniaAccentGlow }
    package static var paeoniaOrnament: Color { Color.paeoniaOrnament }
    package static var paeoniaPresence: Color { Color.paeoniaPresence }
    package static var paeoniaSuccess: Color { Color.paeoniaSuccess }
    package static var paeoniaWarning: Color { Color.paeoniaWarning }
    package static var paeoniaError: Color { Color.paeoniaError }
    package static var paeoniaErrorText: Color { Color.paeoniaErrorText }
    package static var paeoniaDestructive: Color { Color.paeoniaDestructive }
    package static var paeoniaRecording: Color { Color.paeoniaRecording }
    package static var paeoniaSyncPending: Color { Color.paeoniaSyncPending }
    package static var paeoniaCelebration: Color { Color.paeoniaCelebration }
    package static var paeoniaPartnerWaiting: Color { Color.paeoniaPartnerWaiting }
    package static var paeoniaShadow: Color { Color.paeoniaShadow }
    package static var paeoniaMe: Color { Color.paeoniaMe }
    package static var paeoniaPartner: Color { Color.paeoniaPartner }
    package static var paeoniaPartnerText: Color { Color.paeoniaPartnerText }
    package static var paeoniaMemory: Color { Color.paeoniaMemory }
    package static var paeoniaWidgetDrawing: Color { Color.paeoniaWidgetDrawing }
    package static var paeoniaStem: Color { Color.paeoniaStem }
    package static var paeoniaPaper: Color { Color.paeoniaPaper }
    package static var paeoniaPaperInk: Color { Color.paeoniaPaperInk }
    package static var paeoniaPaperInkSecondary: Color { Color.paeoniaPaperInkSecondary }
    package static var paeoniaPaperHint: Color { Color.paeoniaPaperHint }
}

extension View {
    /// A screen's background, painted under the keyboard too. Use it on any screen
    /// that can show a keyboard.
    ///
    /// `.background(.paeoniaBackgroundPrimary)` stops at the top of the keyboard's
    /// area. The iOS 26 keyboard draws its rounded panel a little lower, so the black
    /// container behind the screen shows in that gap and beside the corners.
    package func paeoniaScreenBackground(_ color: Color = .paeoniaBackgroundPrimary) -> some View {
        background {
            color.ignoresSafeArea()
        }
    }
}
