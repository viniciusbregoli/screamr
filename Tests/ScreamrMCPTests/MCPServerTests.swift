import Foundation
import Testing
@testable import ScreamrCore
@testable import ScreamrMCP

// MARK: - Test fixture

private struct Fixture {
    let root: URL

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("screamr-mcp-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Meetings", isDirectory: true), withIntermediateDirectories: true)
    }

    func cleanup() {
        try? FileManager.default.removeItem(at: root)
    }

    var data: ScreamrData { ScreamrData(root: root) }

    func writeJSON<T: Encodable>(_ value: T, name: String) throws {
        let data = try JSONEncoder().encode(value)
        try data.write(to: root.appendingPathComponent(name), options: .atomic)
    }

    @discardableResult
    func addMeeting(
        id: String,
        title: String? = nil,
        tags: [String]? = nil,
        summary: MeetingSummary? = nil,
        mic: [Transcript.Word] = [],
        system: [Transcript.Word] = [],
        names: [String: String]? = nil,
        transcriptMD: String? = nil,
        metaJSON: String? = nil,
        hasVideo: Bool = false
    ) throws -> URL {
        let dir = root.appendingPathComponent("Meetings/\(id)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let title { try MeetingTitle.write(title, to: dir) }
        if let tags { try MeetingTags.write(tags, to: dir) }
        if let summary {
            try JSONEncoder().encode(summary).write(to: dir.appendingPathComponent(MeetingSummary.file), options: .atomic)
        }
        if !mic.isEmpty {
            try JSONEncoder().encode(mic).write(to: dir.appendingPathComponent("mic.words.json"), options: .atomic)
        }
        if !system.isEmpty {
            try JSONEncoder().encode(system).write(to: dir.appendingPathComponent("system.words.json"), options: .atomic)
        }
        if let names {
            try JSONEncoder().encode(names).write(to: dir.appendingPathComponent("names.json"), options: .atomic)
        }
        if let transcriptMD {
            try transcriptMD.write(to: dir.appendingPathComponent("transcript.md"), atomically: true, encoding: .utf8)
        }
        if let metaJSON {
            try metaJSON.write(to: dir.appendingPathComponent("meta.json"), atomically: true, encoding: .utf8)
        }
        if hasVideo {
            try Data("mp4".utf8).write(to: dir.appendingPathComponent("screen.mp4"))
        }
        return dir
    }
}

private func word(_ text: String, start: Double, end: Double? = nil, speaker: String = "speaker_0") -> Transcript.Word {
    Transcript.Word(text: text, start: start, end: end ?? (start + 0.4), type: "word", speaker_id: speaker)
}

private func send(_ server: MCPServer, _ request: JSONValue) throws -> [String: JSONValue]? {
    let encoded = try JSONEncoder().encode(request)
    let line = String(decoding: encoded, as: UTF8.self)
    guard let response = server.handleLine(line) else { return nil }
    return try JSONDecoder().decode(JSONValue.self, from: response).objectValue
}

private func callTool(_ server: MCPServer, name: String, arguments: [String: JSONValue] = [:]) throws -> (payload: [String: JSONValue]?, text: String, isError: Bool) {
    let resp = try #require(try send(server, [
        "jsonrpc": "2.0",
        "id": 1,
        "method": "tools/call",
        "params": [
            "name": .string(name),
            "arguments": .object(arguments),
        ],
    ]))
    let result = try #require(resp["result"]?.objectValue)
    let isError = try #require(result["isError"]?.boolValue as Bool?)
    let text = try #require(result["content"]?.arrayValue?.first?.objectValue?["text"]?.stringValue)
    let payload = (try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)))?.objectValue
    return (payload, text, isError)
}

// MARK: - Protocol tests

@Test func initializeNegotiatesProtocolVersionAndNotificationsStaySilent() throws {
    let fixture = try Fixture()
    defer { fixture.cleanup() }
    let server = MCPServer(data: fixture.data)

    let initResp = try #require(try send(server, [
        "jsonrpc": "2.0",
        "id": "init-1",
        "method": "initialize",
        "params": ["protocolVersion": "2025-03-26"],
    ]))
    #expect(initResp["id"] == .string("init-1"))
    let result = try #require(initResp["result"]?.objectValue)
    #expect(result["protocolVersion"] == .string("2025-03-26"))
    #expect(result["serverInfo"]?.objectValue?["name"] == .string("screamr"))

    let fallbackResp = try #require(try send(server, [
        "jsonrpc": "2.0",
        "id": 2,
        "method": "initialize",
        "params": ["protocolVersion": "1999-01-01"],
    ]))
    #expect(fallbackResp["result"]?.objectValue?["protocolVersion"] == .string(MCPServer.supportedProtocolVersions[0]))

    // Notifications omit `id` and must never produce output.
    #expect(try send(server, ["jsonrpc": "2.0", "method": "notifications/initialized"]) == nil)
    #expect(server.handleLine("   \n") == nil)

    let ping = try #require(try send(server, ["jsonrpc": "2.0", "id": 3, "method": "ping"]))
    #expect(ping["result"] == .object([:]))
}

@Test func jsonRPCErrorsCoverParseInvalidMethodAndUnknownTool() throws {
    let fixture = try Fixture()
    defer { fixture.cleanup() }
    let server = MCPServer(data: fixture.data)

    let parseErr = try #require(server.handleLine("{not json"))
    let parsed = try JSONDecoder().decode(JSONValue.self, from: parseErr).objectValue
    #expect(parsed?["error"]?.objectValue?["code"] == .int(-32700))

    let badReq = try #require(try send(server, ["jsonrpc": "1.0", "id": 1, "method": "ping"]))
    #expect(badReq["error"]?.objectValue?["code"] == .int(-32600))

    let unknownMethod = try #require(try send(server, ["jsonrpc": "2.0", "id": 2, "method": "prompts/list"]))
    #expect(unknownMethod["error"]?.objectValue?["code"] == .int(-32601))

    let unknownTool = try #require(try send(server, [
        "jsonrpc": "2.0",
        "id": 3,
        "method": "tools/call",
        "params": ["name": "no_such_tool"],
    ]))
    #expect(unknownTool["error"]?.objectValue?["code"] == .int(-32602))
}

@Test func readOnlyByDefaultHidesAndRejectsWriteTools() throws {
    let fixture = try Fixture()
    defer { fixture.cleanup() }
    try fixture.addMeeting(id: "2026-12-03 09.00.00")

    let readOnly = MCPServer(data: fixture.data)
    let listResp = try #require(try send(readOnly, ["jsonrpc": "2.0", "id": 1, "method": "tools/list"]))
    let names = listResp["result"]?.objectValue?["tools"]?.arrayValue?.compactMap { $0.objectValue?["name"]?.stringValue } ?? []
    #expect(names.contains("list_meetings"))
    #expect(names.contains("get_meeting"))
    #expect(names.contains("search_transcripts"))
    #expect(names.contains("list_people"))
    #expect(names.contains("list_dictations"))
    #expect(names.contains("get_dictionary_and_snippets"))
    #expect(!names.contains("update_meeting_tags"))
    #expect(!names.contains("rename_meeting"))

    let blocked = try #require(try send(readOnly, [
        "jsonrpc": "2.0",
        "id": 2,
        "method": "tools/call",
        "params": [
            "name": "update_meeting_tags",
            "arguments": ["id": "2026-12-03 09.00.00", "add": ["daily"]],
        ],
    ]))
    #expect(blocked["error"]?.objectValue?["code"] == .int(-32602))

    let writable = MCPServer(data: fixture.data, allowWrites: true)
    let writeListResp = try #require(try send(writable, ["jsonrpc": "2.0", "id": 3, "method": "tools/list"]))
    let writeNames = writeListResp["result"]?.objectValue?["tools"]?.arrayValue?.compactMap { $0.objectValue?["name"]?.stringValue } ?? []
    #expect(writeNames.contains("update_meeting_tags"))
    #expect(writeNames.contains("rename_meeting"))
}

// MARK: - Meeting read tools

@Test func listMeetingsFiltersByTagSpeakerDateTextAndPaginates() throws {
    let fixture = try Fixture()
    defer { fixture.cleanup() }

    try fixture.addMeeting(
        id: "2026-12-01 10.00.00",
        title: "Sprint Planning",
        tags: ["daily", "reunião"],
        mic: [word("Roadmap", start: 0), word("approved.", start: 0.5)],
        names: ["mic:speaker_0": "Vinicius"],
        transcriptMD: "# Sprint Planning\n\n**[00:00:00] Vinicius:** Roadmap approved.\n"
    )
    try fixture.addMeeting(
        id: "2026-12-03 14.30.00",
        title: "1:1 with Marina",
        tags: ["1:1"],
        summary: MeetingSummary(about: ["Career growth"], decisions: ["Ship MCP"], model: "claude", generatedAt: "2026-12-03T18:00:00Z"),
        system: [word("Let's", start: 1), word("pair.", start: 1.5)],
        names: ["system:speaker_0": "Marina"],
        transcriptMD: "# 1:1 with Marina\n\n**[00:00:01] Marina:** Let's pair.\n",
        hasVideo: true
    )

    let server = MCPServer(data: fixture.data)

    // Newest first by default.
    let all = try callTool(server, name: "list_meetings")
    #expect(!all.isError)
    let allMeetings = try #require(all.payload?["meetings"]?.arrayValue)
    #expect(allMeetings.map { $0.objectValue?["id"]?.stringValue } == ["2026-12-03 14.30.00", "2026-12-01 10.00.00"])
    #expect(allMeetings[0].objectValue?["has_summary"] == .bool(true))
    #expect(allMeetings[0].objectValue?["has_video"] == .bool(true))
    #expect(allMeetings[1].objectValue?["has_summary"] == .bool(false))

    // Decomposed Unicode tag matches canonical stored tag.
    let byTag = try callTool(server, name: "list_meetings", arguments: ["tag": "Reunia\u{0303}o"])
    #expect(byTag.payload?["total"] == .int(1))
    #expect(byTag.payload?["meetings"]?.arrayValue?.first?.objectValue?["id"] == .string("2026-12-01 10.00.00"))

    // Speaker filter.
    let bySpeaker = try callTool(server, name: "list_meetings", arguments: ["speaker": "marina"])
    #expect(bySpeaker.payload?["meetings"]?.arrayValue?.map { $0.objectValue?["id"]?.stringValue } == ["2026-12-03 14.30.00"])

    // Inclusive date range.
    let byDate = try callTool(server, name: "list_meetings", arguments: ["from": "2026-12-02", "to": "2026-12-03"])
    #expect(byDate.payload?["meetings"]?.arrayValue?.map { $0.objectValue?["id"]?.stringValue } == ["2026-12-03 14.30.00"])

    // Query matches summary decisions and transcript text.
    let bySummary = try callTool(server, name: "list_meetings", arguments: ["query": "Ship MCP"])
    #expect(bySummary.payload?["total"] == .int(1))
    let byTranscript = try callTool(server, name: "list_meetings", arguments: ["query": "Roadmap"])
    #expect(byTranscript.payload?["meetings"]?.arrayValue?.first?.objectValue?["id"] == .string("2026-12-01 10.00.00"))

    // Pagination.
    let paged = try callTool(server, name: "list_meetings", arguments: ["limit": 1, "offset": 1])
    #expect(paged.payload?["total"] == .int(2))
    #expect(paged.payload?["returned"] == .int(1))
    #expect(paged.payload?["meetings"]?.arrayValue?.first?.objectValue?["id"] == .string("2026-12-01 10.00.00"))

    // Invalid date returns tool error.
    let badDate = try callTool(server, name: "list_meetings", arguments: ["from": "not-a-date"])
    #expect(badDate.isError)
}

@Test func getMeetingReturnsTranscriptSummaryMetaAndAppliesReplacements() throws {
    let fixture = try Fixture()
    defer { fixture.cleanup() }

    try fixture.writeJSON([DictionaryEntry(phrase: "Screamer", replacement: "screamr")], name: "dictionary.json")
    try fixture.addMeeting(
        id: "2026-12-03 09.28.34",
        title: "Architecture Review",
        tags: ["review"],
        summary: MeetingSummary(
            about: ["MCP design"],
            decisions: ["Use stdio"],
            nextSteps: [.init(who: "Vinicius", what: "Write tests", deadline: "2026-12-05")],
            openQuestions: ["Enable writes by default?"],
            model: "claude-sonnet",
            generatedAt: "2026-12-03T15:00:00Z"
        ),
        mic: [word("Screamer", start: 0), word("works.", start: 0.4)],
        system: [word("Sounds", start: 5), word("great.", start: 5.4)],
        names: ["mic:speaker_0": "You", "system:speaker_0": "Ana"],
        transcriptMD: "# Architecture Review\n\n**[00:00:00] You:** screamr works.\n\n**[00:00:05] Ana:** Sounds great.\n",
        metaJSON: #"{"languages":{"mic":"eng"},"model_id":"scribe_v2","source":"mac","transcribed_at":"2026-12-03T12:30:00Z","transcription_mode":"verbatim"}"#
    )

    let server = MCPServer(data: fixture.data)
    let full = try callTool(server, name: "get_meeting", arguments: ["id": "2026-12-03 09.28.34", "format": "segments"])
    #expect(!full.isError)
    let body = try #require(full.payload)
    #expect(body["title"] == .string("Architecture Review"))
    #expect(body["tags"] == .array([.string("review")]))
    #expect(body["meta"]?.objectValue?["source"] == .string("mac"))
    #expect(body["summary"]?.objectValue?["decisions"] == .array([.string("Use stdio")]))
    #expect(body["transcript"] == nil)

    let segments = try #require(body["segments"]?.arrayValue)
    #expect(segments.count == 2)
    #expect(segments[0].objectValue?["speaker"] == .string("You"))
    #expect(segments[0].objectValue?["timestamp"] == .string("00:00:00"))
    #expect(segments[0].objectValue?["text"] == .string("screamr works."))
    #expect(segments[1].objectValue?["speaker"] == .string("Ana"))
    #expect(segments[1].objectValue?["timestamp"] == .string("00:00:05"))

    // Speaker & time slicing.
    let sliced = try callTool(server, name: "get_meeting", arguments: [
        "id": "2026-12-03 09.28.34",
        "speaker": "ana",
        "from_second": 4,
        "to_second": 10,
    ])
    #expect(sliced.payload?["total_segments"] == .int(2))
    #expect(sliced.payload?["returned_segments"] == .int(1))
    #expect(sliced.payload?["transcript"] == .string("[00:00:05] Ana: Sounds great."))
    #expect(sliced.payload?["segments"] == nil)
    #expect(sliced.payload?["truncated"] == nil)

    // A transcript over the budget stops at a segment boundary and says where to resume.
    let firstPage = try callTool(server, name: "get_meeting", arguments: ["id": "2026-12-03 09.28.34", "max_chars": 30])
    #expect(firstPage.payload?["transcript"] == .string("[00:00:00] You: screamr works."))
    #expect(firstPage.payload?["truncated"] == .bool(true))
    let resume = try #require(firstPage.payload?["next_offset"]?.intValue)
    let secondPage = try callTool(server, name: "get_meeting", arguments: [
        "id": "2026-12-03 09.28.34", "max_chars": 30, "offset": .int(resume),
    ])
    #expect(secondPage.payload?["transcript"] == .string("[00:00:05] Ana: Sounds great."))
    #expect(secondPage.payload?["truncated"] == nil)

    // Summary/metadata only mode omits segments.
    let noTranscript = try callTool(server, name: "get_meeting", arguments: [
        "id": "2026-12-03 09.28.34",
        "include_transcript": false,
    ])
    #expect(noTranscript.payload?["segments"] == nil)
    #expect(noTranscript.payload?["summary"] != nil)
}

@Test func getMeetingFallsBackToLegacyMarkdownAndBlocksPathTraversal() throws {
    let fixture = try Fixture()
    defer { fixture.cleanup() }

    try fixture.addMeeting(
        id: "2026-10-10 11.00",
        transcriptMD: "# Meeting 2026-10-10 11.00\n\n**[00:01:05] You:** Legacy line.\n\n**[00:01:10] Speaker 1:** Reply here.\n"
            + "\n**[9223372036854775807:00:00] Ana:** Corrupt timestamp.\n"
    )

    let server = MCPServer(data: fixture.data)
    let legacy = try callTool(server, name: "get_meeting", arguments: ["id": "2026-10-10 11.00", "format": "segments"])
    #expect(!legacy.isError)
    #expect(legacy.payload?["speakers"] == .array([.string("Speaker 1"), .string("You")]))
    let segments = try #require(legacy.payload?["segments"]?.arrayValue)
    #expect(segments.count == 2)
    #expect(segments[0].objectValue?["start"] == .int(65))
    #expect(segments[0].objectValue?["text"] == .string("Legacy line."))

    // Path traversal attempts must be rejected.
    for bad in ["../history.json", "foo/bar", "..", ".hidden"] {
        let res = try callTool(server, name: "get_meeting", arguments: ["id": .string(bad)])
        #expect(res.isError)
    }
}

@Test func legacyTranscriptsGetReplacementsAndABudgetedFallback() throws {
    let fixture = try Fixture()
    defer { fixture.cleanup() }
    try fixture.writeJSON([DictionaryEntry(phrase: "Screamer", replacement: "screamr")], name: "dictionary.json")
    try fixture.addMeeting(id: "2026-10-10 11.00", transcriptMD: "**[00:00:01] You:** Screamer works.\n")
    try fixture.addMeeting(id: "2026-10-11 11.00", transcriptMD: "Notes without any timestamps, long enough to be cut.\n")

    let server = MCPServer(data: fixture.data)
    let replaced = try callTool(server, name: "get_meeting", arguments: ["id": "2026-10-10 11.00"])
    #expect(replaced.payload?["transcript"] == .string("[00:00:01] You: screamr works."))

    let prose = try callTool(server, name: "get_meeting", arguments: ["id": "2026-10-11 11.00", "max_chars": 9])
    #expect(prose.payload?["transcript_markdown"] == .string("Notes wit"))
    #expect(prose.payload?["truncated"] == .bool(true))
    #expect(prose.payload?["next_offset"] == .int(9))
    let rest = try callTool(server, name: "get_meeting", arguments: ["id": "2026-10-11 11.00", "max_chars": 9, "offset": 9])
    #expect(rest.payload?["transcript_markdown"] == .string("hout any "))
}

@Test func continuingPastAnOverlappingSegmentDoesNotReplayIt() throws {
    let fixture = try Fixture()
    defer { fixture.cleanup() }
    // A long mic line spans the system line that starts inside it, as two channels can.
    try fixture.addMeeting(
        id: "2026-12-04 10.00.00",
        mic: [word("Long", start: 0, end: 7), word("line", start: 7.1, end: 10)],
        system: [word("Inside.", start: 5, end: 6)],
        names: ["mic:speaker_0": "You", "system:speaker_0": "Ana"]
    )

    let server = MCPServer(data: fixture.data)
    let first = try callTool(server, name: "get_meeting", arguments: ["id": "2026-12-04 10.00.00", "format": "segments", "max_chars": 1])
    let kept = try #require(first.payload?["segments"]?.arrayValue?.first?.objectValue)
    #expect(kept["speaker"] == .string("You"))
    #expect(kept["end"]?.doubleValue == 10)
    let offset = try #require(first.payload?["next_offset"]?.intValue)
    let second = try callTool(server, name: "get_meeting", arguments: ["id": "2026-12-04 10.00.00", "max_chars": 1, "offset": .int(offset)])
    #expect(second.payload?["transcript"]?.stringValue?.contains("Ana: Inside.") == true)
    #expect(second.payload?["transcript"]?.stringValue?.contains("You:") == false)
}

@Test func searchTranscriptsReturnsMatchesWithContextAndFilters() throws {
    let fixture = try Fixture()
    defer { fixture.cleanup() }

    try fixture.addMeeting(
        id: "2026-12-03 10.00.00",
        title: "Sync",
        tags: ["daily"],
        mic: [
            word("Morning.", start: 0),
            word("Let's", start: 5), word("ship", start: 5.4), word("telemetry.", start: 5.8),
            word("Done.", start: 10),
        ],
        names: ["mic:speaker_0": "You"]
    )
    try fixture.addMeeting(
        id: "2026-12-01 10.00.00",
        title: "Old",
        tags: ["cliente"],
        system: [word("Telemetry", start: 2), word("broken.", start: 2.5)],
        names: ["system:speaker_0": "Carlos"]
    )

    let server = MCPServer(data: fixture.data)
    let all = try callTool(server, name: "search_transcripts", arguments: ["query": "telemetry", "context_lines": 1])
    #expect(!all.isError)
    #expect(all.payload?["total_matches"] == .int(2))
    let first = try #require(all.payload?["matches"]?.arrayValue?.first?.objectValue)
    #expect(first["meeting_id"] == .string("2026-12-03 10.00.00"))
    #expect(first["before"]?.arrayValue?.first?.objectValue?["text"] == .string("Morning."))
    #expect(first["after"]?.arrayValue?.first?.objectValue?["text"] == .string("Done."))

    let filtered = try callTool(server, name: "search_transcripts", arguments: [
        "query": "telemetry",
        "tag": "cliente",
        "speaker": "carlos",
    ])
    #expect(filtered.payload?["total_matches"] == .int(1))
    #expect(filtered.payload?["matches"]?.arrayValue?.first?.objectValue?["speaker"] == .string("Carlos"))
}

// MARK: - People, dictations, dictionary and snippets

@Test func listPeopleOmitsVoiceEmbeddingsAndResolvesMe() throws {
    let fixture = try Fixture()
    defer { fixture.cleanup() }

    let now = Date(timeIntervalSince1970: 1_796_300_000)
    let people = [
        Person(number: 1, name: "Vinicius", voice: [0.1, 0.2, 0.3], meetings: ["2026-12-03 09.00.00", "2026-12-01 09.00.00"], lastSeen: now, quote: "Hello there", isMe: true, prints: ["2026-12-03 09.00.00": [0.1, 0.2, 0.3]]),
        Person(number: 2, name: "", voice: [0.9, 0.1, 0.0], meetings: ["2026-12-03 09.00.00"], lastSeen: now.addingTimeInterval(-3600), quote: "Quick question"),
    ]
    try fixture.writeJSON(people, name: "people.json")

    let server = MCPServer(data: fixture.data)
    let all = try callTool(server, name: "list_people")
    #expect(!all.isError)
    #expect(!all.text.contains("voice"))
    #expect(!all.text.contains("prints"))
    let items = try #require(all.payload?["people"]?.arrayValue)
    #expect(items.count == 2)
    #expect(items[0].objectValue?["display_name"] == .string("Vinicius"))
    #expect(items[0].objectValue?["is_me"] == .bool(true))
    #expect(items[1].objectValue?["display_name"] == .string("Unknown 2"))
    #expect(items[1].objectValue?["is_me"] == .bool(false))

    let named = try callTool(server, name: "list_people", arguments: ["named_only": true])
    #expect(named.payload?["total"] == .int(1))
}

@Test func listDictationsFiltersByQueryAppDateAndPaginates() throws {
    let fixture = try Fixture()
    defer { fixture.cleanup() }

    let d1 = Dictation(date: Date(timeIntervalSince1970: 1_796_200_000), text: "Fix the Swift build", app: "Cursor", seconds: 2.5)
    let d2 = Dictation(date: Date(timeIntervalSince1970: 1_796_300_000), text: "Send the quarterly update", app: "Slack", seconds: 3.1)
    let d3 = Dictation(date: Date(timeIntervalSince1970: 1_796_310_000), text: "Check Slack notifications", app: "Notes", seconds: 1.8)
    try fixture.writeJSON([d1, d2, d3], name: "history.json")

    let server = MCPServer(data: fixture.data)
    let recent = try callTool(server, name: "list_dictations", arguments: ["limit": 2])
    #expect(recent.payload?["total"] == .int(3))
    #expect(recent.payload?["returned"] == .int(2))
    #expect(recent.payload?["total_words"] == .int(11))
    #expect(recent.payload?["dictations"]?.arrayValue?.first?.objectValue?["text"] == .string("Check Slack notifications"))

    let byApp = try callTool(server, name: "list_dictations", arguments: ["app": "cursor"])
    #expect(byApp.payload?["total"] == .int(1))
    #expect(byApp.payload?["dictations"]?.arrayValue?.first?.objectValue?["text"] == .string("Fix the Swift build"))

    // Query matches either text or target app.
    let byQuery = try callTool(server, name: "list_dictations", arguments: ["query": "slack"])
    #expect(byQuery.payload?["total"] == .int(2))
}

@Test func getDictionaryAndSnippetsReturnsAndFiltersEntries() throws {
    let fixture = try Fixture()
    defer { fixture.cleanup() }

    try fixture.writeJSON([
        DictionaryEntry(phrase: "Screamer", replacement: "screamr"),
        DictionaryEntry(phrase: "FluidAudio", replacement: ""),
    ], name: "dictionary.json")
    try fixture.writeJSON([
        Snippet(trigger: "my email", expansion: "me@example.com"),
    ], name: "snippets.json")

    let server = MCPServer(data: fixture.data)
    let all = try callTool(server, name: "get_dictionary_and_snippets")
    #expect(!all.isError)
    #expect(all.payload?["dictionary"]?.arrayValue?.count == 2)
    #expect(all.payload?["snippets"]?.arrayValue?.count == 1)

    let filtered = try callTool(server, name: "get_dictionary_and_snippets", arguments: ["query": "email"])
    #expect(filtered.payload?["dictionary"]?.arrayValue?.isEmpty == true)
    #expect(filtered.payload?["snippets"]?.arrayValue?.count == 1)
}

// MARK: - Opt-in write tools

@Test func writeToolsUseAppCodePathsForTagsAndTitles() throws {
    let fixture = try Fixture()
    defer { fixture.cleanup() }

    let dir = try fixture.addMeeting(
        id: "2026-12-03 16.00.00",
        transcriptMD: "# Meeting 2026-12-03 16.00.00\n\n**[00:00:00] You:** Hi.\n"
    )
    let server = MCPServer(data: fixture.data, allowWrites: true)

    // Add tags via MeetingTags.write.
    let added = try callTool(server, name: "update_meeting_tags", arguments: [
        "id": "2026-12-03 16.00.00",
        "add": ["Daily", "1:1", "daily"],
    ])
    #expect(!added.isError)
    #expect(MeetingTags.read(dir) == ["daily", "1:1"])

    // Remove all tags leaves an explicit `[]` file for sync.
    let cleared = try callTool(server, name: "update_meeting_tags", arguments: [
        "id": "2026-12-03 16.00.00",
        "set": [],
    ])
    #expect(!cleared.isError)
    #expect(try String(contentsOf: dir.appendingPathComponent(MeetingTags.file), encoding: .utf8) == "[]")

    // Invalid overlong tag and >10 tags return errors without mutating disk.
    let overlong = try callTool(server, name: "update_meeting_tags", arguments: [
        "id": "2026-12-03 16.00.00",
        "add": [.string(String(repeating: "x", count: 33))],
    ])
    #expect(overlong.isError)

    let tooMany = try callTool(server, name: "update_meeting_tags", arguments: [
        "id": "2026-12-03 16.00.00",
        "set": .array((1...11).map { .string("t\($0)") }),
    ])
    #expect(tooMany.isError)

    // Rename writes title.txt and retitles transcript.md.
    let renamed = try callTool(server, name: "rename_meeting", arguments: [
        "id": "2026-12-03 16.00.00",
        "title": "  Product Sync \n",
    ])
    #expect(!renamed.isError)
    #expect(MeetingTitle.read(dir) == "Product Sync")
    let md = try String(contentsOf: dir.appendingPathComponent("transcript.md"), encoding: .utf8)
    #expect(md.hasPrefix("# Product Sync\n"))

    // Clearing the title writes an empty title.txt and restores the default heading.
    let reset = try callTool(server, name: "rename_meeting", arguments: [
        "id": "2026-12-03 16.00.00",
        "title": "",
    ])
    #expect(!reset.isError)
    #expect(MeetingTitle.read(dir) == nil)
    #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent(MeetingTitle.file).path))
    let mdReset = try String(contentsOf: dir.appendingPathComponent("transcript.md"), encoding: .utf8)
    #expect(mdReset.hasPrefix("# Meeting 2026-12-03 16.00.00\n"))
}
