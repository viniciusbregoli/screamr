import Foundation

/// A meeting's tags, kept in its folder's `tags.json` as a JSON array of strings. Edited on the Mac and the
/// iPhone, synced like `title.txt`, and read (never written) by pdi-lab.
enum MeetingTags {
    static let file = "tags.json"
    static let maxCount = 10
    static let maxLength = 32
    /// Offered before the library has tags of its own.
    static let defaults = ["checkpoint", "daily", "reunião", "1:1", "cliente", "review"]

    /// One line, trimmed and lowercased, or nil when empty or longer than `maxLength` characters.
    static func clean(_ raw: String) -> String? {
        // Canonical composition, so "reunião" typed with a combining tilde is the same tag as the precomposed one.
        let tag = raw.split(whereSeparator: \.isNewline).joined(separator: " ")
            .trimmingCharacters(in: .whitespaces).lowercased().precomposedStringWithCanonicalMapping
        return tag.isEmpty || tag.count > maxLength ? nil : tag
    }

    /// Clean, unique (first one wins) and at most `maxCount`, in the given order.
    static func normalize(_ tags: [String]) -> [String] {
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
    static func read(_ dir: URL) -> [String] {
        guard let data = try? Data(contentsOf: dir.appendingPathComponent(file)) else { return [] }
        return decode(data)
    }

    static func decode(_ data: Data) -> [String] {
        // Lenient about the elements: a non-string drops only itself, not the meeting's other tags.
        guard let array = (try? JSONSerialization.jsonObject(with: data)) as? [Any] else { return [] }
        return normalize(array.compactMap { $0 as? String })
    }

    /// Removing the last tag writes `[]` instead of deleting the file: sync never propagates a removed file,
    /// so another device would bring the old tags back.
    static func write(_ tags: [String], to dir: URL) throws {
        let data = try JSONSerialization.data(withJSONObject: normalize(tags), options: [.withoutEscapingSlashes])
        try data.write(to: dir.appendingPathComponent(file), options: .atomic)
    }
}

/// The summary pdi-lab generates for a meeting, in the folder's `summary.json`. Only the sync server writes it
/// (PUT /meetings/<id>/summary); devices download it and never edit or upload it.
struct MeetingSummary: Codable, Equatable {
    static let file = "summary.json"

    struct Step: Codable, Equatable {
        var who: String?
        var what: String
        var deadline: String?
    }

    var version: Int
    var title: String?
    var about: [String]
    var decisions: [String]
    var nextSteps: [Step]
    var openQuestions: [String]
    var model: String
    var generatedAt: String

    enum CodingKeys: String, CodingKey {
        case version, title, about, decisions, model
        case nextSteps = "next_steps"
        case openQuestions = "open_questions"
        case generatedAt = "generated_at"
    }

    /// When it was generated, if `generatedAt` is ISO 8601 (with or without fractional seconds).
    var generatedDate: Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: generatedAt) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: generatedAt)
    }

    var isEmpty: Bool { about.isEmpty && decisions.isEmpty && nextSteps.isEmpty && openQuestions.isEmpty }

    /// The summary as text to paste elsewhere: a heading per non-empty section and "- " bullets,
    /// which reads fine as plain text and renders as a list in Markdown, Slack and Notion.
    var copyText: String {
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
    static func read(_ dir: URL) -> MeetingSummary? {
        guard let data = try? Data(contentsOf: dir.appendingPathComponent(file)) else { return nil }
        return decode(data)
    }

    static func decode(_ data: Data) -> MeetingSummary? {
        guard let summary = try? JSONDecoder().decode(MeetingSummary.self, from: data), summary.version == 1 else { return nil }
        return summary
    }
}
