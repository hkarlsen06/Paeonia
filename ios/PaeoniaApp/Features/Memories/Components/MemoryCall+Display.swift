import Foundation

extension MemoryCall {
    /// "Talked for 47 minutes. Played Ludo. Answered “Something steady”." A sentence each, because
    /// a game's name can hold an "and" of its own. Nil when the call left nothing to say.
    func summary(locale: Locale = .current) -> String? {
        var sentences: [String] = []
        if durationSeconds > 0 {
            sentences.append(String(localized: .memoriesCallLength(Self.length(seconds: durationSeconds))))
        }
        if !games.isEmpty {
            let names = games.map { String(localized: $0.name) }.formatted(.list(type: .and))
            sentences.append(String(localized: .memoriesCallGames(names)))
        }
        if let question {
            sentences.append(String(localized: .memoriesCallQuestion(question.shortPrompt(for: locale))))
        }
        return sentences.isEmpty ? nil : sentences.joined(separator: " ")
    }

    /// "47 minutes" or "1 hour, 5 minutes", spelled out because it is read as a sentence.
    private static func length(seconds: Int) -> String {
        let duration = Duration.seconds(seconds)
        return seconds < 60
            ? duration.formatted(.units(allowed: [.seconds], width: .wide))
            : duration.formatted(.units(allowed: [.hours, .minutes], width: .wide))
    }
}
