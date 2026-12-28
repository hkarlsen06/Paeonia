import SwiftUI

/// A shader's first use builds it, which would hold the first frames back for a third of a second. The last step
/// of the form builds the ones the next moment needs.
enum MemoryMomentShaders {
    static func build(for style: MemoryMomentStyle) async {
        let grain = Image(uiImage: UIImage(resource: .homeNoteGrain))
        switch style {
        case .develop:
            try? await ShaderLibrary.memoryDevelop(
                .float2(1, 1), .float(0), .color(.paeoniaPaper), .color(.paeoniaPaper), .color(.paeoniaPaper),
                .float2(1, 1), .image(grain)
            ).compile(as: .colorEffect)
            try? await ShaderLibrary.memoryInk(
                .float2(0, 0), .float2(1, 1), .float(0), .color(.paeoniaPaper), .color(.paeoniaPaper), .float(0)
            ).compile(as: .colorEffect)
        case .page:
            try? await ShaderLibrary.memoryPageTurn(
                .float4(0, 0, 1, 1), .float(0), .float(0), .float(1), .color(.paeoniaPaper), .color(.paeoniaPaper),
                .image(grain)
            ).compile(as: .colorEffect)
        case .print: break
        }
    }
}
