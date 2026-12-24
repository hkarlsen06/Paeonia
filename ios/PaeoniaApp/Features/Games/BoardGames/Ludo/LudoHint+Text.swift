import Foundation

extension LudoHint {
    var text: LocalizedStringResource {
        switch self {
        case .swipeToRoll: .ludoHintSwipeToRoll
        case .rollSix: .ludoHintRollSix
        case .rollAgain: .ludoHintRollAgain
        case let .triesLeft(tries): .ludoHintTriesLeft(tries)
        }
    }
}
