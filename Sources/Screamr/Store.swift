import Foundation

struct Dictation: Codable, Identifiable, Hashable {
    var id = UUID()
    let date: Date
    let text: String
    let app: String?
    let seconds: Double
    var words: Int { text.split(whereSeparator: \.isWhitespace).count }
}

/// A word Scribe should listen for. With a replacement, matches are also rewritten after transcription.
struct DictionaryEntry: Codable, Identifiable, Hashable {
    var id = UUID()
    var phrase = ""
    var replacement = ""
}

struct Snippet: Codable, Identifiable, Hashable {
    var id = UUID()
    var trigger = ""
    var expansion = ""
}

struct MeetingInfo: Identifiable, Hashable {
    var id: URL { dir }
    let dir: URL
    let title: String
    /// The name the user gave it, if any; lists fall back to the recording date.
    var name: String? { MeetingTitle.read(dir) }
    /// Read once per refresh, since the list and the suggestions look at every meeting's tags on each redraw.
    var tags: [String] = []
    var summary: MeetingSummary? {
        MeetingSummary.read(dir).flatMap { $0.isEmpty ? nil : $0 }
    }
    var transcript: URL? {
        let url = dir.appendingPathComponent("transcript.md")
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// From the folder name: "yyyy-MM-dd HH.mm.ss", or without seconds for older meetings.
    var date: Date? {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        for format in ["yyyy-MM-dd HH.mm.ss", "yyyy-MM-dd HH.mm"] {
            f.dateFormat = format
            if let d = f.date(from: dir.lastPathComponent) { return d }
        }
        return nil
    }

    /// Speaker labels as rendered, or empty before the first transcription.
    var speakers: [String] {
        let names = (try? JSONDecoder().decode([String: String].self, from: Data(contentsOf: dir.appendingPathComponent("names.json")))) ?? [:]
        return Array(Set(names.values)).sorted()
    }
}

/// Everything the dashboard manages, persisted as JSON under Application Support/Screamr.
final class Store: ObservableObject {
    static let shared = Store()
    static let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Screamr", isDirectory: true)
    static let keyFile = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/screamr/api_key")

    // ponytail: whole-file JSON rewrites; move to SQLite if history grows past tens of thousands of entries.
    @Published var history: [Dictation] { didSet { save(history, "history.json") } }
    @Published var dictionary: [DictionaryEntry] { didSet { save(dictionary, "dictionary.json") } }
    @Published var snippets: [Snippet] { didSet { save(snippets, "snippets.json") } }
    @Published var people: [Person] { didSet { save(people, "people.json") } }
    @Published var meetings: [MeetingInfo] = []
    @Published var meetingActive = false
    @Published var transcribingMeeting = false
    @Published var syncStatus = ""
    @Published private(set) var meetingVideo = MeetingVideo.current { didSet { MeetingVideo.current = meetingVideo } }

    /// Checked when the choice is made, so a menu or palette opened before the meeting started can't change it mid-recording.
    func chooseVideo(_ video: MeetingVideo) {
        guard !meetingActive else { return }
        meetingVideo = video
    }

    private let dir: URL

    init(dir: URL = Store.root) {
        self.dir = dir
        history = Self.load(dir, "history.json") ?? []
        dictionary = Self.load(dir, "dictionary.json") ?? []
        snippets = Self.load(dir, "snippets.json") ?? []
        people = Self.load(dir, "people.json") ?? []
        refreshMeetings()
    }

    var keyterms: [String] {
        dictionary.map { $0.replacement.isEmpty ? $0.phrase : $0.replacement }
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    var replacements: [(from: String, to: String)] {
        dictionary.filter { !$0.replacement.isEmpty }.map { ($0.phrase, $0.replacement) }
    }

    /// The user: whoever is marked as me, or else the "You" screamr names on its own.
    var me: Person? { people.first { $0.isMe == true } ?? people.first { $0.name == "You" } }

    /// Resolves a person by id, following merges.
    func person(_ id: UUID) -> Person? {
        people.first { $0.id == id || $0.mergedIDs.contains(id) }
    }

    func postProcess(_ text: String) -> String {
        TextRules.apply(TextRules.endSentence(TextRules.spokenPunctuation(text)), replacements: replacements, snippets: snippets.map { ($0.trigger, $0.expansion) })
    }

    func refreshMeetings() {
        let meetingsDir = dir.appendingPathComponent("Meetings")
        let dirs: [URL]
        if FileManager.default.fileExists(atPath: meetingsDir.path) {
            guard let contents = try? FileManager.default.contentsOfDirectory(at: meetingsDir, includingPropertiesForKeys: [.isDirectoryKey]) else { return }
            dirs = contents
        } else {
            dirs = []
        }
        meetings = dirs.filter { $0.hasDirectoryPath }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
            .map { MeetingInfo(dir: $0, title: "Meeting \($0.lastPathComponent)", tags: MeetingTags.read($0)) }
        prunePeople()
    }

    /// Removes deleted meetings from people's counts and forgets unnamed people with no meetings left.
    func prunePeople() {
        let existing = Set(meetings.map(\.dir.lastPathComponent))
        let pruned = PeopleMatcher.prune(people, keeping: existing)
        if pruned != people { people = pruned }
    }

    /// Tags across all meetings, most used first.
    var tagUsage: [(tag: String, count: Int)] {
        var counts: [String: Int] = [:]
        for tag in meetings.flatMap(\.tags) { counts[tag, default: 0] += 1 }
        return counts.map { (tag: $0.key, count: $0.value) }.sorted { ($1.count, $0.tag) < ($0.count, $1.tag) }
    }

    static let syncFile = keyFile.deletingLastPathComponent().appendingPathComponent("sync.json")
    static let openRouterKeyFile = keyFile.deletingLastPathComponent().appendingPathComponent("openrouter_api_key")

    /// Sync server URL and token, kept next to the API key and readable only by the user.
    static func syncConfig() -> SyncEngine.Config? {
        try? JSONDecoder().decode(SyncEngine.Config.self, from: Data(contentsOf: syncFile))
    }

    static func saveSyncConfig(_ config: SyncEngine.Config) throws {
        try FileManager.default.createDirectory(at: syncFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard FileManager.default.createFile(atPath: syncFile.path, contents: try JSONEncoder().encode(config), attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: syncFile.path])
        }
    }

    static func apiKey() -> String? {
        if let env = ProcessInfo.processInfo.environment["ELEVEN_LABS_API_KEY"], !env.isEmpty { return env }
        let key = (try? String(contentsOf: keyFile, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
        return key?.isEmpty == false ? key : nil
    }

    static func saveAPIKey(_ key: String) throws {
        try FileManager.default.createDirectory(at: keyFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard FileManager.default.createFile(atPath: keyFile.path, contents: Data(key.trimmingCharacters(in: .whitespacesAndNewlines).utf8),
                                             attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: keyFile.path])
        }
    }

    static func openRouterAPIKey() -> String? {
        if let env = ProcessInfo.processInfo.environment["OPENROUTER_API_KEY"], !env.isEmpty { return env }
        let key = (try? String(contentsOf: openRouterKeyFile, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
        return key?.isEmpty == false ? key : nil
    }

    static func saveOpenRouterAPIKey(_ key: String) throws {
        try FileManager.default.createDirectory(at: openRouterKeyFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard FileManager.default.createFile(atPath: openRouterKeyFile.path, contents: Data(key.trimmingCharacters(in: .whitespacesAndNewlines).utf8),
                                             attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: openRouterKeyFile.path])
        }
    }

    private static func load<T: Decodable>(_ dir: URL, _ name: String) -> T? {
        guard let data = try? Data(contentsOf: dir.appendingPathComponent(name)) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    private func save<T: Encodable>(_ value: T, _ name: String) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? JSONEncoder().encode(value).write(to: dir.appendingPathComponent(name), options: .atomic)
    }
}
