import SwiftUI

/// Palette hues shared by the app and widget. Interface code uses the semantic roles; an
/// illustration paints with these hues, so its look does not follow a role that changes.
package nonisolated enum PaeoniaPalette {
    package static let plumDeep = Color(paeoniaHex: 0x2A_0B_1E)
    package static let plum = Color(paeoniaHex: 0x38_0F_27)
    static let plumSurfaceLow = Color(paeoniaHex: 0x43_1A_30)
    package static let plumRaised = Color(paeoniaHex: 0x4F_20_3A)
    package static let plumPressed = Color(paeoniaHex: 0x5C_2A_47)
    static let outgoingMessage = Color(paeoniaHex: 0x68_1B_3C)
    package static let petalLight = Color("AccentColor")
    package static let petalPressed = Color(paeoniaHex: 0xD9_67_9B)
    package static let petalPale = Color(paeoniaHex: 0xF8_C3_DA)
    package static let rose = Color(paeoniaHex: 0xD9_A3_BC)
    package static let pink = Color(paeoniaHex: 0xEF_50_94)
    package static let petalWarm = Color(paeoniaHex: 0xE8_5D_86)
    static let petalWarmLight = Color(paeoniaHex: 0xF5_87_A6)
    package static let petalPaper = Color(paeoniaHex: 0xF6_D3_E1)
    package static let petalMist = Color(paeoniaHex: 0xFD_E7_F1)
    package static let blush = Color(paeoniaHex: 0xFB_F3_F7)
    package static let gold = Color(paeoniaHex: 0xF2_B8_4B)
    package static let blue = Color(paeoniaHex: 0x6F_B1_F0)
    package static let lavender = Color(paeoniaHex: 0xB9_9C_F2)
    static let coralLight = Color(paeoniaHex: 0xFF_80_84)
    static let coralBright = Color(paeoniaHex: 0xEA_5C_61)
    static let coralWarm = Color(paeoniaHex: 0xF7_94_78)
    package static let orange = Color(paeoniaHex: 0xE8_91_5D)
    static let mint = Color(paeoniaHex: 0x82_BA_A5)
    package static let green = Color(paeoniaHex: 0x5B_B9_8B)
    package static let plumShadow = Color(paeoniaHex: 0x14_04_0D)
}

/// The steps of a color's scale, from a faint wash to nearly solid. Pick a step instead of
/// inventing an opacity.
package nonisolated enum PaeoniaShade: Double, Sendable {
    case faint = 0.08
    case subtle = 0.16
    case soft = 0.25
    case medium = 0.4
    case strong = 0.6
    case dense = 0.8
}

nonisolated extension Color {
    package func paeoniaShade(_ shade: PaeoniaShade) -> Color {
        opacity(shade.rawValue)
    }
}

package nonisolated enum PaeoniaBrandColors {
    package static let background = PaeoniaPalette.plum
    package static let textPrimary = PaeoniaPalette.blush
    package static let textSecondary = PaeoniaPalette.blush.opacity(0.74)
    package static let accent = PaeoniaPalette.petalLight
}

package nonisolated enum PaeoniaMapPalette {
    package static let land = Color(.sRGB, red: 0.27, green: 0.09, blue: 0.19)
    package static let water = Color(.sRGB, red: 0.13, green: 0.03, blue: 0.09)
    package static let vegetation = Color(.sRGB, red: 0.30, green: 0.11, blue: 0.22)
    package static let building = Color(.sRGB, red: 0.33, green: 0.13, blue: 0.24)
    package static let mainRoad = Color(.sRGB, red: 0.42, green: 0.17, blue: 0.30)
}

nonisolated private extension Color {
    /// Builds a fixed sRGB color from a `0xRRGGBB` literal. Palette literals stay in this file.
    init(paeoniaHex hex: UInt32) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: 1
        )
    }
}
