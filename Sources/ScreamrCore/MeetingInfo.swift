import Foundation

/// A meeting's tags, kept in its folder's `tags.json` as a JSON array of strings. Edited on the Mac and the
/// iPhone, synced like `title.txt`, and read (never written) by pdi-lab.
public enum MeetingTags {
    public static let file = "tags.json"
    public static let maxCount = 10
    public static let maxLength = 32
    /// Offered before the library has tags of its own.
    public static let defaults = ["checkpoint", "daily", "reunião", "1:1", "cliente", "review"]

    /// One line, trimmed and lowercased, or nil when empty or longer than `maxLength` characters.
    public static func clean(_ raw: String) -> String? {
        // Canonical composition, so "reunião" typed with a combining tilde is the same tag as the precomposed one.
        let tag = raw.split(whereSeparator: \.isNewline).joined(separator: " ")
            .trimmingCharacters(in: .whitespaces).lowercased().precomposedStringWithCanonicalMapping
        return tag.isEmpty || tag.count > maxLength ? nil : tag
    }

    /// Clean, unique (first one wins) and at most `maxCount`, in the given order.
    public static func normalize(_ tags: [String]) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for raw in tags {
            guard let tag = clean(raw), seen.insert(tag).inserted else { continue }
            out.append(tag)
            if out.count == maxCount { break }
        }
        return out
    }

    /// The meeting's tags; none when the file is missing or isn't a JSON array of strings.
    public static func read(_ dir: URL) -> [String] {
        guard let data = try? Data(contentsOf: dir.appendingPathComponent(file)) else { return [] }
        return decode(data)
    }

    public static func decode(_ data: Data) -> [String] {
        // Lenient about the elements: a non-string drops only itself, not the meeting's other tags.
        guard let array = (try? JSONSerialization.jsonObject(with: data)) as? [Any] else { return [] }
        return normalize(array.compactMap { $0 as? String })
    }

    /// Removing the last tag writes `[]` instead of deleting the file: sync never propagates a removed file,
    /// so another device would bring the old tags back.
    public static func write(_ tags: [String], to dir: URL) throws {
        let data = try JSONSerialization.data(withJSONObject: normalize(tags), options: [.withoutEscapingSlashes])
        try data.write(to: dir.appendingPathComponent(file), options: .atomic)
    }
}

/// A meeting's summary, stored in the folder's `summary.json`. Published to the sync server through
/// `PUT /meetings/<id>/summary` (by pdi-lab or the Mac app); normal sync downloads it and never overwrites the server's copy.
public struct MeetingSummary: Codable, Equatable {
    public static let file = "summary.json"
    public static let maxBytes = 64 * 1024

    public struct Step: Codable, Equatable {
        public var who: String?
        public var what: String
        public var deadline: String?

        public init(who: String? = nil, what: String, deadline: String? = nil) {
            self.who = who
            self.what = what
            self.deadline = deadline
        }

        enum CodingKeys: String, CodingKey {
            case who, what, deadline
        }

        public func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(who, forKey: .who)
            try container.encode(what, forKey: .what)
            try container.encode(deadline, forKey: .deadline)
        }
    }

    public var version: Int
    public var title: String?
    public var about: [String]
    public var decisions: [String]
    public var nextSteps: [Step]
    public var openQuestions: [String]
    public var model: String
    public var generatedAt: String

    public init(version: Int = 1, title: String? = nil, about: [String] = [], decisions: [String] = [],
                nextSteps: [Step] = [], openQuestions: [String] = [], model: String, generatedAt: String) {
        self.version = version
        self.title = title
        self.about = about
        self.decisions = decisions
        self.nextSteps = nextSteps
        self.openQuestions = openQuestions
        self.model = model
        self.generatedAt = generatedAt
    }

    enum CodingKeys: String, CodingKey {
        case version, title, about, decisions, model
        case nextSteps = "next_steps"
        case openQuestions = "open_questions"
        case generatedAt = "generated_at"
    }

    /// Explicitly encodes `null` for `title` (and step optionals) to satisfy the sync server's summary contract.
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(version, forKey: .version)
        try container.encode(title, forKey: .title)
        try container.encode(about, forKey: .about)
        try container.encode(decisions, forKey: .decisions)
        try container.encode(nextSteps, forKey: .nextSteps)
        try container.encode(openQuestions, forKey: .openQuestions)
        try container.encode(model, forKey: .model)
        try container.encode(generatedAt, forKey: .generatedAt)
    }

    /// Encoded JSON formatted like the sync server's stored blob.
    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
        var data = try encoder.encode(self)
        data.append(0x0A)
        return data
    }

    public static func write(_ summary: MeetingSummary, to dir: URL) throws {
        try summary.encoded().write(to: dir.appendingPathComponent(file), options: .atomic)
    }

    /// When it was generated, if `generatedAt` is ISO 8601 (with or without fractional seconds).
    public var generatedDate: Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: generatedAt) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: generatedAt)
    }

    public var isEmpty: Bool { about.isEmpty && decisions.isEmpty && nextSteps.isEmpty && openQuestions.isEmpty }

    /// The summary as text to paste elsewhere: a heading per non-empty section and "- " bullets,
    /// which reads fine as plain text and renders as a list in Markdown, Slack and Notion.
    public var copyText: String {
        let steps = nextSteps.map { step in
            let line = step.who.map { "\($0): \(step.what)" } ?? step.what
            guard let deadline = step.deadline, !deadline.isEmpty else { return line }
            return "\(line) (until \(deadline))"
        }
        return [("About", about), ("Decisions", decisions), ("Next steps", steps), ("Open questions", openQuestions)]
            .filter { !$0.1.isEmpty }
            .map { title, items in ([title] + items.map { "- \($0)" }).joined(separator: "\n") }
            .joined(separator: "\n\n")
    }

    /// Nil when missing, unreadable, or a version this build doesn't know.
    public static func read(_ dir: URL) -> MeetingSummary? {
        guard let data = try? Data(contentsOf: dir.appendingPathComponent(file)) else { return nil }
        return decode(data)
    }

    public static func decode(_ data: Data) -> MeetingSummary? {
        guard let summary = try? JSONDecoder().decode(MeetingSummary.self, from: data), summary.version == 1 else { return nil }
        return summary
    }
}
