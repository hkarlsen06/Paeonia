import Foundation

/// A message selects a topic only. It cannot request a tool, supply output text or trigger a game move.
enum ReviewIntent: String, Codable, CaseIterable {
    case introduction, privacy, call, game, hint, rules, photo, drawing, purchase, greeting, goodbye, presence, help

    var examples: [String] {
        switch self {
        case .introduction: ["Who are you?", "Are you real?", "Are you a bot?", "AI", "robot", "human",
                             "what is your name?"]
        case .privacy: ["encryption", "verify a device", "Can anyone read this?", "Is our chat encrypted?", "private"]
        case .call: ["call me", "video chat", "screen sharing", "can you pick up the phone?"]
        case .game: ["whose turn is it?", "let's play a game", "your move", "four in a row", "rematch", "want to play?"]
        case .hint: ["where should I put my disc?", "any tips?", "column", "hint", "best move",
                     "where do I drop a piece?", "where on the board should I play?"]
        case .rules: ["how do we play?", "how do you win?", "what are the rules?"]
        case .photo: ["memories", "beach photo", "show me a picture", "snapshot", "vacation", "sand dunes"]
        case .drawing: ["show me your drawing", "widget", "sketch", "plane", "draw something", "artwork"]
        case .purchase: ["monthly subscription", "how much does this cost?", "price", "do I have to pay?", "free trial"]
        case .greeting: ["hello", "hi there", "hey", "testing", "did you get my message?", "how are you?",
                         "can we chat?"]
        case .goodbye: ["bye", "thanks", "see you later", "thank you"]
        case .presence: ["are you online?", "can you see when I'm here?", "presence", "hide my online status"]
        case .help: ["help", "what can we do?", "what should I try?", "I don't understand"]
        }
    }
}

/// Mean pooling over the English vocabulary of the pinned Model2Vec weights. Ignore unknown words.
struct ReviewIntents {
    private struct Example {
        let topic: ReviewIntent
        let vector: [Float]
    }
    private let words: [String: Int]
    private let vectors: Data
    private var examples: [Example] = []

    init(assets: URL) throws {
        nonisolated struct Tokenizer: Decodable {
            nonisolated struct Model: Decodable { let vocab: [String: Int] }
            let model: Model
        }
        let data = try Data(contentsOf: assets.appending(path: "tokenizer.json"))
        words = try JSONDecoder().decode(Tokenizer.self, from: data).model.vocab
        vectors = try Data(contentsOf: assets.appending(path: "model.safetensors"), options: .mappedIfSafe)
        // This exact digest has one little-endian float32 matrix after the eight-byte size and 80-byte header.
        guard vectors.count == 88 + 29_528 * 256 * 4, words.values.allSatisfy({ (0..<29_528).contains($0) })
        else { throw Refusal.configuration }
        for topic in ReviewIntent.allCases {
            for sample in topic.examples {
                examples.append(Example(topic: topic, vector: embedding(sample)))
            }
        }
    }

    private func embedding(_ text: String) -> [Float] {
        let tokens = text.prefix(512).lowercased().split { !$0.isLetter }
        var values = [Float](repeating: 0, count: 256)
        vectors.withUnsafeBytes { raw in
            for token in tokens.prefix(64) {
                guard let index = words[String(token)] else { continue }
                let start = 88 + index * 256 * 4
                for offset in values.indices {
                    values[offset] += raw.loadUnaligned(fromByteOffset: start + offset * 4, as: Float.self)
                }
            }
        }
        let norm = values.reduce(0) { $0 + $1 * $1 }.squareRoot()
        return norm > 0 ? values.map { $0 / norm } : values
    }

    func topic(_ text: String, after last: ReviewIntent?) -> ReviewIntent {
        let tokens = text.prefix(512).lowercased().split { !$0.isLetter }
        // These UI terms are missing from the English model's whole-word vocabulary.
        if tokens.contains("widget") || tokens.contains("widgets") { return .drawing }
        if tokens.contains("facetime") { return .call }
        if tokens.contains("snapshot") { return .photo }
        let words = tokens.joined(separator: " ")
        if ["yes", "sure", "ok", "okay", "please", "yes please"].contains(words) {
            return last == .game || last == .rules ? .hint : .game
        }
        let vector = embedding(text)
        var best: (topic: ReviewIntent, score: Float) = (.help, 0.55)
        for example in examples {
            let similarity = zip(vector, example.vector).reduce(Float.zero) { $0 + $1.0 * $1.1 }
            if similarity > best.score { best = (example.topic, similarity) }
        }
        return best.topic
    }
}
