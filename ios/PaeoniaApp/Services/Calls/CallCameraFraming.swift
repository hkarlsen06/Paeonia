import CoreGraphics
import Foundation

/// The receiving phone's camera tiles, in the receiver's upright coordinates. Positions and sizes
/// are relative to the longest side of the combined picture, so dragging a tile sends nothing.
nonisolated struct CallCameraFraming: Equatable, Sendable, Codable {
    private let frames: CallByLane<CGRect?>
    let size: CGSize

    init?(_ frames: CallByLane<CGRect?>) {
        let rects = CallCameraLane.allCases.compactMap { frames[$0] }
        guard let first = rects.first, rects.allSatisfy(Self.isValid) else { return nil }
        let bounds = rects.dropFirst().reduce(first) { $0.union($1) }
        let longest = max(bounds.width, bounds.height)
        guard Self.isValid(bounds) else { return nil }

        func proportion(_ value: CGFloat) -> CGFloat {
            ((value / longest) * 10_000).rounded() / 10_000
        }

        let normalized: CallByLane<CGRect?> = frames.map { rect in
            guard let rect else { return nil }
            let left = proportion(rect.minX - bounds.minX)
            let top = proportion(rect.minY - bounds.minY)
            return CGRect(
                x: left, y: top, width: proportion(rect.maxX - bounds.minX) - left,
                height: proportion(rect.maxY - bounds.minY) - top)
        }
        guard CallCameraLane.allCases.compactMap({ normalized[$0] }).allSatisfy(Self.isValid) else { return nil }
        self.frames = normalized
        size = CGSize(width: proportion(bounds.width), height: proportion(bounds.height))
    }

    init?(lane: CallCameraLane, size: CGSize) {
        self.init(CallByLane { $0 == lane ? CGRect(origin: .zero, size: size) : nil })
    }

    subscript(lane: CallCameraLane) -> CGRect? { frames[lane] }

    func frame(for lane: CallCameraLane, in box: CGRect) -> CGRect? {
        guard let rect = frames[lane] else { return nil }
        let scale = min(box.width / size.width, box.height / size.height)
        return CGRect(
            x: box.midX + (rect.minX - size.width / 2) * scale,
            y: box.midY + (rect.minY - size.height / 2) * scale,
            width: rect.width * scale, height: rect.height * scale)
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CallCameraLane.self)
        let first = try container.decodeIfPresent(CGRect.self, forKey: .first)
        let second = try container.decodeIfPresent(CGRect.self, forKey: .second)
        guard [first, second].compactMap({ $0 }).allSatisfy(Self.isNormalized),
              let framing = Self(CallByLane(first: first, second: second))
        else {
            throw DecodingError.dataCorrupted(.init(
                codingPath: decoder.codingPath, debugDescription: "Invalid camera tile frames"))
        }
        self = framing
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CallCameraLane.self)
        try container.encodeIfPresent(frames[.first], forKey: .first)
        try container.encodeIfPresent(frames[.second], forKey: .second)
    }

    private static func isValid(_ rect: CGRect) -> Bool {
        rect.minX.isFinite && rect.minY.isFinite && rect.maxX.isFinite && rect.maxY.isFinite
            && rect.size.width > 0 && rect.size.height > 0
            && (0.125...8).contains(rect.width / rect.height)
    }

    private static func isNormalized(_ rect: CGRect) -> Bool {
        isValid(rect) && rect.minX >= 0 && rect.minY >= 0 && rect.maxX <= 1.00001 && rect.maxY <= 1.00001
    }
}

/// The first surface with a picture wins while the call moves between windows.
nonisolated enum CallVideoSurface: CaseIterable, Hashable {
    case pictureInPicture
    case sleep
    case stage
    case bubble
}
