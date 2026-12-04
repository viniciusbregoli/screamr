import Foundation

public struct Dictation: Codable, Identifiable, Hashable {
    public var id = UUID()
    public let date: Date
    public let text: String
    public let app: String?
    public let seconds: Double
    public var words: Int { text.split(whereSeparator: \.isWhitespace).count }

    public init(id: UUID = UUID(), date: Date, text: String, app: String?, seconds: Double) {
        self.id = id
        self.date = date
        self.text = text
        self.app = app
        self.seconds = seconds
    }
}

/// A word Scribe should listen for. With a replacement, matches are also rewritten after transcription.
public struct DictionaryEntry: Codable, Identifiable, Hashable {
    public var id = UUID()
    public var phrase = ""
    public var replacement = ""

    public init() {}

    public init(id: UUID = UUID(), phrase: String = "", replacement: String = "") {
        self.id = id
        self.phrase = phrase
        self.replacement = replacement
    }
}

public struct Snippet: Codable, Identifiable, Hashable {
    public var id = UUID()
    public var trigger = ""
    public var expansion = ""

    public init() {}

    public init(id: UUID = UUID(), trigger: String = "", expansion: String = "") {
        self.id = id
        self.trigger = trigger
        self.expansion = expansion
    }
}

/// Someone screamr has heard in meetings, recognized by voice fingerprint across recordings.
public struct Person: Codable, Identifiable, Hashable {
    public var id = UUID()
    /// Stable "Unknown N" label until the user names them.
    public var number: Int
    public var name = ""
    /// Running mean of every fingerprint matched to this person (L2-normalized).
    public var voice: [Float]
    public var samples = 1
    /// Meeting folder names, so the dashboard can say how often someone shows up.
    public var meetings: [String] = []
    public var lastSeen = Date()
    public var quote = ""
    /// People merged into this one; their old meeting assignments still resolve here.
    public var mergedIDs: [UUID] = []
    /// The user. Optional, like `prints`, so people saved before these existed still load.
    public var isMe: Bool?
    /// The fingerprint each meeting contributed, so a correction can move it to the right person.
    public var prints: [String: [Float]]?

    public var displayName: String { name.isEmpty ? "Unknown \(number)" : name }
    public var isUnnamed: Bool { name.trimmingCharacters(in: .whitespaces).isEmpty && isMe != true }

    public init(id: UUID = UUID(), number: Int, name: String = "", voice: [Float], samples: Int = 1,
                meetings: [String] = [], lastSeen: Date = Date(), quote: String = "",
                mergedIDs: [UUID] = [], isMe: Bool? = nil, prints: [String: [Float]]? = nil) {
        self.id = id
        self.number = number
        self.name = name
        self.voice = voice
        self.samples = samples
        self.meetings = meetings
        self.lastSeen = lastSeen
        self.quote = quote
        self.mergedIDs = mergedIDs
        self.isMe = isMe
        self.prints = prints
    }
}

/// Metadata written next to a meeting's word files (`meta.json`).
public struct MeetingMeta: Codable, Equatable {
    public var transcription_mode: String
    public var system_mode: String?
    public var model_id: String
    public var source: String
    public var transcribed_at: String?
    public var languages: [String: String]

    public static func read(_ dir: URL) -> MeetingMeta? {
        guard let data = try? Data(contentsOf: dir.appendingPathComponent("meta.json")) else { return nil }
        return try? JSONDecoder().decode(MeetingMeta.self, from: data)
    }
}

public struct MeetingInfo: Identifiable, Hashable {
    public var id: URL { dir }
    public let dir: URL
    public let title: String
    /// The name the user gave it, if any; lists fall back to the recording date.
    public var name: String? { MeetingTitle.read(dir) }
    /// Read once per refresh, since the list and the suggestions look at every meeting's tags on each redraw.
    public var tags: [String] = []
    public var summary: MeetingSummary? {
        MeetingSummary.read(dir).flatMap { $0.isEmpty ? nil : $0 }
    }
    public var transcript: URL? {
        let url = dir.appendingPathComponent("transcript.md")
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }
    public var hasVideo: Bool {
        FileManager.default.fileExists(atPath: dir.appendingPathComponent("screen.mp4").path)
    }

    public init(dir: URL, title: String, tags: [String] = []) {
        self.dir = dir
        self.title = title
        self.tags = tags
    }

    /// Folder name used as the meeting's stable identifier across devices and sync.
    public var folderID: String { dir.lastPathComponent }

    /// From the folder name: "yyyy-MM-dd HH.mm.ss", or without seconds for older meetings.
    public var date: Date? {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        for format in ["yyyy-MM-dd HH.mm.ss", "yyyy-MM-dd HH.mm"] {
            f.dateFormat = format
            if let d = f.date(from: dir.lastPathComponent) { return d }
        }
        return nil
    }

    /// Speaker labels as rendered, or empty before the first transcription.
    public var speakers: [String] {
        let names = (try? JSONDecoder().decode([String: String].self, from: Data(contentsOf: dir.appendingPathComponent("names.json")))) ?? [:]
        if !names.isEmpty { return Array(Set(names.values)).sorted() }
        // Legacy meetings saved before names.json existed still have speakers inside transcript.md.
        guard let url = transcript, let md = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return Array(Set(Transcript.parseMarkdown(md).map(\.speaker))).sorted()
    }
}

/// Read-only view over screamr's on-disk data directory (`~/Library/Application Support/Screamr`).
/// Always reads fresh from disk so external tools see recordings, renames, tags and sync updates immediately.
public struct ScreamrData {
    public static var defaultRoot: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Screamr", isDirectory: true)
    }

    public let root: URL
    public var meetingsRoot: URL { root.appendingPathComponent("Meetings", isDirectory: true) }

    public init(root: URL = ScreamrData.defaultRoot) {
        self.root = root
    }

    public func history() -> [Dictation] {
        load("history.json") ?? []
    }

    public func dictionary() -> [DictionaryEntry] {
        load("dictionary.json") ?? []
    }

    public func snippets() -> [Snippet] {
        load("snippets.json") ?? []
    }

    public func people() -> [Person] {
        load("people.json") ?? []
    }

    public func replacements() -> [(from: String, to: String)] {
        dictionary().filter { !$0.replacement.isEmpty }.map { ($0.phrase, $0.replacement) }
    }

    public func meetings() -> [MeetingInfo] {
        let dirs = (try? FileManager.default.contentsOfDirectory(at: meetingsRoot, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
        return dirs.filter { $0.hasDirectoryPath && !$0.lastPathComponent.hasPrefix(".") }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
            .map { MeetingInfo(dir: $0, title: "Meeting \($0.lastPathComponent)", tags: MeetingTags.read($0)) }
    }

    /// Resolves a meeting id (folder name) safely inside `meetingsRoot`, rejecting path traversal.
    public func meeting(id: String) -> MeetingInfo? {
        guard !id.isEmpty, !id.hasPrefix("."), !id.contains("/"), !id.contains("\\"), !id.contains("\0") else { return nil }
        let base = meetingsRoot.standardizedFileURL
        let candidate = base.appendingPathComponent(id, isDirectory: true).standardizedFileURL
        guard candidate.deletingLastPathComponent() == base else { return nil }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: candidate.path, isDirectory: &isDir), isDir.boolValue else { return nil }
        return MeetingInfo(dir: candidate, title: "Meeting \(id)", tags: MeetingTags.read(candidate))
    }

    /// Loads transcript segments for a meeting using saved word timings and names.json when available,
    /// falling back to parsing transcript.md for older meetings without saved word files.
    public func transcriptSegments(for meeting: MeetingInfo, applyReplacements: Bool = true) -> [Transcript.Segment] {
        let mic = loadWords(meeting.dir, "mic")
        let system = loadWords(meeting.dir, "system")
        let segments: [Transcript.Segment]
        if !mic.isEmpty || !system.isEmpty {
            let saved = try? JSONDecoder().decode([String: String].self, from: Data(contentsOf: meeting.dir.appendingPathComponent("names.json")))
            let labels = saved ?? Transcript.labels(mic: mic, system: system)
            segments = Transcript.tidied(Transcript.merged(mic: mic, system: system, labels: labels),
                                         me: Transcript.mySpans(in: meeting.dir))
        } else if let md = transcriptMarkdown(for: meeting) {
            segments = Transcript.parseMarkdown(md)
        } else {
            return []
        }
        guard applyReplacements else { return segments }
        let rules = replacements()
        guard !rules.isEmpty else { return segments }
        return segments.map { s in
            var s = s
            s.text = TextRules.apply(s.text, replacements: rules)
            return s
        }
    }

    public func transcriptMarkdown(for meeting: MeetingInfo) -> String? {
        guard let url = meeting.transcript else { return nil }
        return try? String(contentsOf: url, encoding: .utf8)
    }

    private func loadWords(_ dir: URL, _ channel: String) -> [Transcript.Word] {
        (try? JSONDecoder().decode([Transcript.Word].self, from: Data(contentsOf: dir.appendingPathComponent("\(channel).words.json")))) ?? []
    }

    private func load<T: Decodable>(_ name: String) -> T? {
        guard let data = try? Data(contentsOf: root.appendingPathComponent(name)) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }
}
