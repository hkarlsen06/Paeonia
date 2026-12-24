import SwiftUI

package nonisolated enum PaeoniaMarkPaths {
    package enum Half: CaseIterable, Sendable {
        case left
        case right
    }

    package enum Role: CaseIterable, Sendable {
        case sidePetal
        case darkFold
        case lightPetal

        package var fillHex: UInt32 {
            switch self {
            case .sidePetal: 0xEF_50_94
            case .darkFold: 0xE8_5D_86
            case .lightPetal: 0xF2_7E_B2
            }
        }

        package var fill: Color {
            Color(
                red: Double((fillHex >> 16) & 0xFF) / 255,
                green: Double((fillHex >> 8) & 0xFF) / 255,
                blue: Double(fillHex & 0xFF) / 255
            )
        }
    }

    package struct HalfSource: Sendable {
        package let sidePetal: String
        package let darkFold: String
        package let lightPetal: String
    }

    // swiftlint:disable line_length
    package static let left = HalfSource(
        sidePetal: "M90.22,163.51l-29.95,17.89c-4.75,2.83-10.88-.01-11.73-5.48-.93-6.03.31-13.3,9.38-17.68,14.48-6.98,3.66-23.36,15.39-32.79,4.74-3.81,11.84-.92,12.62,5.11l4.28,32.95Z",
        darkFold: "M183.81,209.21c-5.61-3.3-8.77-12.89-10.55-22.12-.72-3.73-.22-7.97-.44-11.77-.34-5.89-.26-12.33-2.6-17.83-1.78-4.16-4.5-7.89-7.49-11.26-13.66-15.4-32.82-22.59-50.92-31.38-.53-.26-1.06-.51-1.59-.77-8.23-4-17.59,2.82-16.31,11.88l5.94,42.1,66.25,32.38,17.7,8.76Z",
        lightPetal: "M183.81,209.2c-6.05-2.41-15.56.98-23.94,5.23-3.38,1.72-6.43,4.71-9.56,6.87-4.86,3.35-9.89,7.36-15.68,8.88-4.38,1.15-8.99,1.29-13.49,1-20.54-1.34-37.97-12.07-56.01-20.97-.53-.26-1.06-.52-1.58-.78-8.2-4.05-8.56-15.62-.62-20.17l36.93-21.2,66.25,32.38,17.71,8.75Z"
    )
    package static let right = HalfSource(
        sidePetal: "M264.9,191.71l29.61-17.68c4.69-2.8,10.76.01,11.59,5.41.92,5.96-.31,13.15-9.27,17.47-14.32,6.9-3.61,23.09-15.22,32.41-4.69,3.76-11.7.91-12.48-5.05l-4.23-32.57Z",
        darkFold: "M172.39,146.54c5.55,3.26,8.67,12.74,10.43,21.86.71,3.68.22,7.88.44,11.63.33,5.82.25,12.18,2.57,17.62,1.76,4.12,4.44,7.8,7.4,11.13,13.5,15.22,32.44,22.33,50.33,31.01.52.25,1.05.51,1.57.76,8.14,3.95,17.38-2.79,16.12-11.74l-5.87-41.61-65.48-32.01-17.5-8.66Z",
        lightPetal: "M172.39,146.55c5.98,2.38,15.38-.97,23.66-5.17,3.34-1.7,6.36-4.66,9.45-6.79,4.8-3.31,9.78-7.27,15.49-8.77,4.33-1.14,8.89-1.27,13.33-.98,20.3,1.33,37.53,11.93,55.36,20.73.52.26,1.04.51,1.56.77,8.11,4,8.46,15.44.61,19.93l-36.5,20.95-65.48-32.01-17.5-8.65Z"
    )

    // swiftlint:enable line_length

    package static func source(_ half: Half) -> HalfSource {
        switch half {
        case .left: left
        case .right: right
        }
    }

    package struct Piece: Sendable {
        package let half: Half
        package let role: Role
        package let path: Path
        package let anchor: CGPoint

        package init(half: Half, role: Role, path: Path) {
            self.half = half
            self.role = role
            self.path = path
            anchor = CGPoint(x: path.boundingRect.midX, y: path.boundingRect.midY)
        }
    }

    package static let pieces: [Piece] = Half.allCases.flatMap { half in
        Role.allCases.map { role in Piece(half: half, role: role, path: parse(source(half)[role])) }
    }

    private static let leftPieces = pieces.filter { $0.half == .left }
    private static let rightPieces = pieces.filter { $0.half == .right }

    package static func pieces(of half: Half) -> [Piece] {
        half == .left ? leftPieces : rightPieces
    }

    package static let bounds: CGRect = pieces.map(\.path.boundingRect).reduce(CGRect.null) { $0.union($1) }

    package static func anchor(of half: Half) -> CGPoint {
        half == .left ? leftAnchor : rightAnchor
    }

    private static let leftAnchor = boundsCentre(of: leftPieces)
    private static let rightAnchor = boundsCentre(of: rightPieces)

    private static func boundsCentre(of pieces: [Piece]) -> CGPoint {
        let box = pieces.map(\.path.boundingRect).reduce(CGRect.null) { $0.union($1) }
        return CGPoint(x: box.midX, y: box.midY)
    }

    package static func parse(_ data: String) -> Path {
        var reader = PathReader()
        var command: Character?
        var numbers: [CGFloat] = []
        var index = data.startIndex
        while index < data.endIndex {
            let character = data[index]
            if "Mlc".contains(character) || character == "Z" {
                reader.apply(command, numbers)
                command = character
                numbers = []
                index = data.index(after: index)
            } else if character == " " || character == "," {
                index = data.index(after: index)
            } else {
                let end = numberEnd(in: data, from: index)
                guard end > index, let number = Double(data[index..<end]) else {
                    preconditionFailure("PaeoniaMarkPaths reads only M, l, c and Z")
                }
                numbers.append(CGFloat(number))
                index = end
            }
        }
        reader.apply(command, numbers)
        return reader.path
    }

    /// The end of the number starting at `start`: a sign, digits and at most one `.`. A second
    /// `.` or a sign starts the next number.
    private static func numberEnd(in data: String, from start: String.Index) -> String.Index {
        var index = start
        var sawDot = false
        while index < data.endIndex {
            let character = data[index]
            let isLeadingSign = character == "-" && index == start
            if character == ".", !sawDot {
                sawDot = true
            } else if !isLeadingSign, !character.isASCII || !character.isNumber {
                break
            }
            index = data.index(after: index)
        }
        return index
    }

    private struct PathReader {
        var path = Path()
        var current = CGPoint.zero
        var subpathStart = CGPoint.zero

        private mutating func moveOrLine(to point: CGPoint, starts: Bool) {
            current = point
            if starts {
                path.move(to: point)
                subpathStart = point
            } else {
                path.addLine(to: point)
            }
        }

        mutating func apply(_ command: Character?, _ numbers: [CGFloat]) {
            switch command {
            case "M":
                for (offset, pair) in numbers.chunked(into: 2).enumerated() {
                    moveOrLine(to: CGPoint(x: pair[0], y: pair[1]), starts: offset == 0)
                }
            case "l":
                for pair in numbers.chunked(into: 2) {
                    current = CGPoint(x: current.x + pair[0], y: current.y + pair[1])
                    path.addLine(to: current)
                }
            case "c":
                for curve in numbers.chunked(into: 6) {
                    let origin = current
                    let offset = { (at: Int) in CGPoint(x: origin.x + curve[at], y: origin.y + curve[at + 1]) }
                    let end = offset(4)
                    path.addCurve(to: end, control1: offset(0), control2: offset(2))
                    current = end
                }
            case "Z":
                path.closeSubpath()
                current = subpathStart
            default:
                return
            }
        }
    }
}

extension PaeoniaMarkPaths.HalfSource {
    package nonisolated subscript(role: PaeoniaMarkPaths.Role) -> String {
        switch role {
        case .sidePetal: sidePetal
        case .darkFold: darkFold
        case .lightPetal: lightPetal
        }
    }
}

private extension Array {
    nonisolated func chunked(into size: Int) -> [[Element]] {
        stride(from: 0, through: count - size, by: size).map { Array(self[$0..<$0 + size]) }
    }
}
