import Foundation
import ScreamrCore

public struct ToolSpec: Equatable {
    public let name: String
    public let description: String
    public let inputSchema: JSONValue
    public let readOnly: Bool
    public let idempotent: Bool

    func toMCPJSON() -> JSONValue {
        .object([
            "name": .string(name),
            "description": .string(description),
            "inputSchema": inputSchema,
            "annotations": .object([
                "readOnlyHint": .bool(readOnly),
                "destructiveHint": .bool(false),
                "idempotentHint": .bool(idempotent),
                "openWorldHint": .bool(false),
            ]),
        ])
    }
}

public struct ToolResult: Equatable {
    public let text: String
    public let isError: Bool

    public static func ok(_ text: String) -> ToolResult { ToolResult(text: text, isError: false) }
    public static func error(_ message: String) -> ToolResult { ToolResult(text: message, isError: true) }
}

/// Dispatches MCP tool calls against screamr's on-disk data directory.
public struct ScreamrTools {
    public let data: ScreamrData
    public let allowWrites: Bool

    public init(data: ScreamrData = ScreamrData(), allowWrites: Bool = false) {
        self.data = data
        self.allowWrites = allowWrites
    }

    public var specs: [ToolSpec] {
        var list = readOnlySpecs
        if allowWrites { list += writeSpecs }
        return list
    }

    public func hasTool(_ name: String) -> Bool {
        specs.contains { $0.name == name }
    }

    public func call(name: String, arguments: [String: JSONValue]) -> ToolResult {
        switch name {
        case "list_meetings": return listMeetings(arguments)
        case "get_meeting": return getMeeting(arguments)
        case "search_transcripts": return searchTranscripts(arguments)
        case "list_people": return listPeople(arguments)
        case "list_dictations": return listDictations(arguments)
        case "get_dictionary_and_snippets": return getDictionaryAndSnippets(arguments)
        case "update_meeting_tags" where allowWrites: return updateMeetingTags(arguments)
        case "rename_meeting" where allowWrites: return renameMeeting(arguments)
        default: return .error("Unknown tool: \(name)")
        }
    }

    // MARK: - Tool definitions

    private var readOnlySpecs: [ToolSpec] {
        [
            ToolSpec(
                name: "list_meetings",
                description: "List recorded meetings from screamr, newest first, with date, title, speakers, tags, and summary availability. Filter by tag, speaker, date range, or text.",
                inputSchema: [
                    "type": "object",
                    "properties": [
                        "tag": ["type": "string", "description": "Filter to meetings carrying this tag (case-insensitive)."],
                        "speaker": ["type": "string", "description": "Filter to meetings where a speaker name matches this substring (case-insensitive)."],
                        "from": ["type": "string", "description": "Inclusive start date (YYYY-MM-DD or ISO 8601 timestamp)."],
                        "to": ["type": "string", "description": "Inclusive end date (YYYY-MM-DD includes the whole day, or ISO 8601 timestamp)."],
                        "query": ["type": "string", "description": "Case-insensitive text filter matching title, tags, speakers, summary, or transcript."],
                        "limit": ["type": "integer", "description": "Maximum meetings to return (default 50, max 200)."],
                        "offset": ["type": "integer", "description": "Number of matching meetings to skip (default 0)."],
                    ],
                    "additionalProperties": false,
                ],
                readOnly: true,
                idempotent: true
            ),
            ToolSpec(
                name: "get_meeting",
                description: "Get one meeting by its id (folder name from list_meetings), including its transcript with speaker names and timestamps, summary, tags, and metadata.",
                inputSchema: [
                    "type": "object",
                    "properties": [
                        "id": ["type": "string", "description": "Meeting folder name, e.g. '2026-12-03 09.28.34'."],
                        "include_transcript": ["type": "boolean", "description": "Include transcript content (default true). Set false for metadata and summary only."],
                        "format": [
                            "type": "string",
                            "enum": ["text", "segments"],
                            "description": "Transcript representation: 'text' (default, one '[HH:MM:SS] Speaker: words' line per segment) or structured 'segments' with start/end seconds.",
                        ],
                        "max_chars": ["type": "integer", "description": "Approximate size budget for the returned transcript (default 50000). When a long meeting does not fit, the result has truncated=true and next_offset to continue from."],
                        "offset": ["type": "integer", "description": "Skip transcript segments before this index (characters, for a legacy transcript returned as transcript_markdown). Pass the next_offset of a truncated result to continue it with the same filters."],
                        "speaker": ["type": "string", "description": "Optional speaker filter (case-insensitive substring) for returned segments."],
                        "from_second": ["type": "number", "description": "Optional start offset in seconds to slice returned segments."],
                        "to_second": ["type": "number", "description": "Optional end offset in seconds to slice returned segments."],
                    ],
                    "required": ["id"],
                    "additionalProperties": false,
                ],
                readOnly: true,
                idempotent: true
            ),
            ToolSpec(
                name: "search_transcripts",
                description: "Search across meeting transcripts for a text query, returning matching segments with speaker names, timestamps, surrounding context, and meeting metadata.",
                inputSchema: [
                    "type": "object",
                    "properties": [
                        "query": ["type": "string", "description": "Case-insensitive search query."],
                        "tag": ["type": "string", "description": "Limit search to meetings with this tag."],
                        "speaker": ["type": "string", "description": "Limit matches to lines spoken by a speaker matching this substring (case-insensitive)."],
                        "from": ["type": "string", "description": "Inclusive start date (YYYY-MM-DD or ISO 8601)."],
                        "to": ["type": "string", "description": "Inclusive end date (YYYY-MM-DD or ISO 8601)."],
                        "context_lines": ["type": "integer", "description": "Surrounding transcript segments before and after each hit (default 1, max 5)."],
                        "limit": ["type": "integer", "description": "Maximum matching hits to return (default 30, max 100)."],
                    ],
                    "required": ["query"],
                    "additionalProperties": false,
                ],
                readOnly: true,
                idempotent: true
            ),
            ToolSpec(
                name: "list_people",
                description: "List people recognized by voice across meetings, with display name, meeting count, meeting IDs, last seen date, and sample quote.",
                inputSchema: [
                    "type": "object",
                    "properties": [
                        "query": ["type": "string", "description": "Case-insensitive filter matching name, display name, or sample quote."],
                        "named_only": ["type": "boolean", "description": "If true, exclude unnamed 'Unknown N' people (default false)."],
                    ],
                    "additionalProperties": false,
                ],
                readOnly: true,
                idempotent: true
            ),
            ToolSpec(
                name: "list_dictations",
                description: "List or search Fn dictation history, newest first, with optional text search, target app filter, and date range.",
                inputSchema: [
                    "type": "object",
                    "properties": [
                        "query": ["type": "string", "description": "Case-insensitive search matching dictated text or target app."],
                        "app": ["type": "string", "description": "Case-insensitive substring filter on the target app name."],
                        "from": ["type": "string", "description": "Inclusive start date (YYYY-MM-DD or ISO 8601)."],
                        "to": ["type": "string", "description": "Inclusive end date (YYYY-MM-DD or ISO 8601)."],
                        "limit": ["type": "integer", "description": "Maximum entries to return (default 50, max 200)."],
                        "offset": ["type": "integer", "description": "Number of matching entries to skip (default 0)."],
                    ],
                    "additionalProperties": false,
                ],
                readOnly: true,
                idempotent: true
            ),
            ToolSpec(
                name: "get_dictionary_and_snippets",
                description: "Get screamr's custom dictionary (key terms and post-transcription replacements) and spoken text-expansion snippets.",
                inputSchema: [
                    "type": "object",
                    "properties": [
                        "query": ["type": "string", "description": "Optional case-insensitive filter matching phrase, replacement, trigger, or expansion."],
                    ],
                    "additionalProperties": false,
                ],
                readOnly: true,
                idempotent: true
            ),
        ]
    }

    private var writeSpecs: [ToolSpec] {
        [
            ToolSpec(
                name: "update_meeting_tags",
                description: "Add, remove, or replace tags on a meeting. Writes tags.json via MeetingTags.write so normalization and iOS sync stay consistent with the app.",
                inputSchema: [
                    "type": "object",
                    "properties": [
                        "id": ["type": "string", "description": "Meeting folder name."],
                        "add": ["type": "array", "items": ["type": "string"], "description": "Tags to add (lowercased, max 32 chars, max 10 total)."],
                        "remove": ["type": "array", "items": ["type": "string"], "description": "Tags to remove."],
                        "set": ["type": "array", "items": ["type": "string"], "description": "Replace all tags on the meeting (cannot be combined with add or remove)."],
                    ],
                    "required": ["id"],
                    "additionalProperties": false,
                ],
                readOnly: false,
                idempotent: true
            ),
            ToolSpec(
                name: "rename_meeting",
                description: "Set or clear a meeting's custom title. Writes title.txt via MeetingTitle.write and updates the transcript.md heading via MeetingTitle.retitle.",
                inputSchema: [
                    "type": "object",
                    "properties": [
                        "id": ["type": "string", "description": "Meeting folder name."],
                        "title": ["type": "string", "description": "New title (one line, max 120 chars). Pass an empty string to clear the custom title."],
                    ],
                    "required": ["id", "title"],
                    "additionalProperties": false,
                ],
                readOnly: false,
                idempotent: true
            ),
        ]
    }

    // MARK: - Read tools

    private func listMeetings(_ args: [String: JSONValue]) -> ToolResult {
        let fromDate: Date?
        let toDate: Date?
        do {
            fromDate = try optionalDate(args, key: "from", endOfDay: false)
            toDate = try optionalDate(args, key: "to", endOfDay: true)
        } catch let err as ArgError {
            return .error(err.message)
        } catch {
            return .error(error.localizedDescription)
        }

        let pagination: (limit: Int, offset: Int)
        do {
            pagination = try parsePagination(args, defaultLimit: 50, maxLimit: 200)
        } catch let err as ArgError {
            return .error(err.message)
        } catch {
            return .error(error.localizedDescription)
        }

        let rawTag = args["tag"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let tagFilter: String?
        if rawTag.isEmpty {
            tagFilter = nil
        } else if let cleaned = MeetingTags.clean(rawTag) {
            tagFilter = cleaned
        } else {
            // An overlong tag can never match any valid meeting tag.
            return encodeResult(MeetingListPayload(total: 0, returned: 0, meetings: []))
        }

        let speakerFilter = args["speaker"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let queryFilter = args["query"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        let matched = data.meetings().filter { m in
            if let tagFilter, !m.tags.contains(tagFilter) { return false }
            if !matchesDateRange(m.date, from: fromDate, to: toDate) { return false }
            let speakers = m.speakers
            if !speakerFilter.isEmpty, !speakers.contains(where: { $0.localizedCaseInsensitiveContains(speakerFilter) }) {
                return false
            }
            if !queryFilter.isEmpty {
                let inMeta = m.folderID.localizedCaseInsensitiveContains(queryFilter)
                    || (m.name?.localizedCaseInsensitiveContains(queryFilter) ?? false)
                    || m.title.localizedCaseInsensitiveContains(queryFilter)
                    || m.tags.contains(where: { $0.localizedCaseInsensitiveContains(queryFilter) })
                    || speakers.contains(where: { $0.localizedCaseInsensitiveContains(queryFilter) })
                    || summaryMatches(m.summary, query: queryFilter)
                if !inMeta {
                    let segments = data.transcriptSegments(for: m)
                    let inSegments = segments.contains {
                        $0.text.localizedCaseInsensitiveContains(queryFilter) || $0.speaker.localizedCaseInsensitiveContains(queryFilter)
                    }
                    let inMarkdown = !inSegments && (data.transcriptMarkdown(for: m)?.localizedCaseInsensitiveContains(queryFilter) ?? false)
                    if !inSegments && !inMarkdown { return false }
                }
            }
            return true
        }

        let page = Array(matched.dropFirst(pagination.offset).prefix(pagination.limit))
        let items = page.map { m -> MeetingListItem in
            let customName = m.name
            let hasTranscript = m.transcript != nil || !data.transcriptSegments(for: m, applyReplacements: false).isEmpty
            return MeetingListItem(
                id: m.folderID,
                date: m.date.map(formatDate),
                name: customName,
                title: customName ?? m.title,
                speakers: m.speakers,
                tags: m.tags,
                has_transcript: hasTranscript,
                has_summary: m.summary != nil,
                has_video: m.hasVideo
            )
        }
        return encodeResult(MeetingListPayload(total: matched.count, returned: items.count, meetings: items))
    }

    private func getMeeting(_ args: [String: JSONValue]) -> ToolResult {
        guard let id = args["id"]?.stringValue, !id.isEmpty else {
            return .error("Missing required argument 'id'.")
        }
        guard let meeting = data.meeting(id: id) else {
            return .error("Meeting not found: \(id)")
        }

        let includeTranscript = args["include_transcript"]?.boolValue ?? true
        let format = args["format"]?.stringValue ?? "text"
        guard ["text", "segments"].contains(format) else {
            return .error("Invalid 'format': expected 'text' or 'segments'.")
        }
        let maxChars = args["max_chars"]?.intValue ?? Self.transcriptBudget
        guard maxChars > 0 else {
            return .error("'max_chars' must be positive.")
        }

        let speakerFilter = args["speaker"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let fromSecond = args["from_second"]?.doubleValue
        let toSecond = args["to_second"]?.doubleValue
        if let f = fromSecond, let t = toSecond, f > t {
            return .error("'from_second' cannot be greater than 'to_second'.")
        }

        let offset = args["offset"]?.intValue ?? 0
        guard offset >= 0 else {
            return .error("'offset' cannot be negative.")
        }

        let allSegments = data.transcriptSegments(for: meeting)
        let duration = allSegments.map(\.end).max()

        var outText: String?
        var outSegments: [TranscriptSegmentItem]?
        var outMarkdown: String?
        var nextOffset: Int?
        var truncated = false
        var returnedSegments: Int?

        if includeTranscript {
            // Continue by segment index: a time cursor can replay a long segment that overlaps the next one.
            let filtered = allSegments.enumerated().filter { index, s in
                if index < offset { return false }
                if !speakerFilter.isEmpty, !s.speaker.localizedCaseInsensitiveContains(speakerFilter) { return false }
                if let f = fromSecond, s.end < f { return false }
                if let t = toSecond, s.start > t { return false }
                return true
            }
            // Claude Code cuts MCP results past roughly 25k tokens, and a long meeting is several
            // times that, so stop at a segment boundary and say where to resume instead.
            let wantsSegments = format == "segments"
            var kept: [Transcript.Segment] = []
            var used = 0
            for (index, segment) in filtered {
                let size = Self.line(segment).count + (wantsSegments ? 80 : 0)
                if !kept.isEmpty, used + size > maxChars {
                    nextOffset = index
                    truncated = true
                    break
                }
                kept.append(segment)
                used += size
            }
            returnedSegments = kept.count
            if wantsSegments {
                outSegments = kept.map(TranscriptSegmentItem.init)
            } else {
                outText = kept.map(Self.line).joined(separator: "\n")
            }
            if allSegments.isEmpty, let md = data.transcriptMarkdown(for: meeting) {
                // Keep raw markdown visible when a legacy transcript could not be parsed into segments,
                // paged by characters within the same budget since there are no segments to count.
                let page = md.dropFirst(offset).prefix(maxChars)
                outMarkdown = String(page)
                if offset + page.count < md.count {
                    nextOffset = offset + page.count
                    truncated = true
                }
            }
        }

        let customName = meeting.name
        let payload = MeetingDetailPayload(
            id: meeting.folderID,
            date: meeting.date.map(formatDate),
            name: customName,
            title: customName ?? meeting.title,
            speakers: meeting.speakers,
            tags: meeting.tags,
            has_video: meeting.hasVideo,
            duration_seconds: duration.map { ($0 * 10).rounded() / 10 },
            meta: MeetingMeta.read(meeting.dir),
            summary: meeting.summary,
            total_segments: allSegments.count,
            returned_segments: returnedSegments,
            truncated: truncated ? true : nil,
            next_offset: nextOffset,
            transcript: outText,
            segments: outSegments,
            transcript_markdown: outMarkdown
        )
        return encodeResult(payload)
    }

    private func searchTranscripts(_ args: [String: JSONValue]) -> ToolResult {
        guard let rawQuery = args["query"]?.stringValue else {
            return .error("Missing required argument 'query'.")
        }
        let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else {
            return .error("Argument 'query' must not be empty.")
        }

        let fromDate: Date?
        let toDate: Date?
        let limit: Int
        let contextLines: Int
        do {
            fromDate = try optionalDate(args, key: "from", endOfDay: false)
            toDate = try optionalDate(args, key: "to", endOfDay: true)
            limit = try parseLimit(args, defaultLimit: 30, maxLimit: 100)
            contextLines = try parseBoundedInt(args, key: "context_lines", defaultValue: 1, min: 0, max: 5)
        } catch let err as ArgError {
            return .error(err.message)
        } catch {
            return .error(error.localizedDescription)
        }

        let rawTag = args["tag"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let tagFilter: String?
        if rawTag.isEmpty {
            tagFilter = nil
        } else if let cleaned = MeetingTags.clean(rawTag) {
            tagFilter = cleaned
        } else {
            return encodeResult(SearchTranscriptsPayload(query: query, total_matches: 0, returned: 0, matches: []))
        }

        let speakerFilter = args["speaker"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        var totalMatches = 0
        var matches: [TranscriptSearchHit] = []

        for m in data.meetings() {
            if let tagFilter, !m.tags.contains(tagFilter) { continue }
            if !matchesDateRange(m.date, from: fromDate, to: toDate) { continue }

            let segments = data.transcriptSegments(for: m)
            let displayTitle = m.name ?? m.title
            let dateString = m.date.map(formatDate)

            for (index, segment) in segments.enumerated() {
                if !speakerFilter.isEmpty, !segment.speaker.localizedCaseInsensitiveContains(speakerFilter) { continue }
                guard segment.text.localizedCaseInsensitiveContains(query) else { continue }
                totalMatches += 1
                guard matches.count < limit else { continue }

                let before: [ContextSegment]
                let after: [ContextSegment]
                if contextLines > 0 {
                    let lo = max(0, index - contextLines)
                    let hi = min(segments.count - 1, index + contextLines)
                    before = lo < index ? segments[lo..<index].map(ContextSegment.init) : []
                    after = index < hi ? segments[(index + 1)...hi].map(ContextSegment.init) : []
                } else {
                    before = []
                    after = []
                }

                matches.append(TranscriptSearchHit(
                    meeting_id: m.folderID,
                    meeting_date: dateString,
                    meeting_title: displayTitle,
                    tags: m.tags,
                    timestamp: Transcript.formatTimestamp(segment.start),
                    start: (segment.start * 100).rounded() / 100,
                    end: (segment.end * 100).rounded() / 100,
                    speaker: segment.speaker,
                    text: segment.text,
                    before: before.isEmpty ? nil : before,
                    after: after.isEmpty ? nil : after
                ))
            }
        }

        return encodeResult(SearchTranscriptsPayload(
            query: query,
            total_matches: totalMatches,
            returned: matches.count,
            matches: matches
        ))
    }

    private func listPeople(_ args: [String: JSONValue]) -> ToolResult {
        let query = args["query"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let namedOnly = args["named_only"]?.boolValue ?? false

        let all = data.people()
        // Mirror Store.me: explicit isMe flag first, falling back to a person named "You".
        let meID = all.first { $0.isMe == true }?.id ?? all.first { $0.name == "You" }?.id

        let filtered = all.filter { p in
            if namedOnly, p.name.isEmpty { return false }
            if !query.isEmpty {
                let hit = p.displayName.localizedCaseInsensitiveContains(query)
                    || p.name.localizedCaseInsensitiveContains(query)
                    || p.quote.localizedCaseInsensitiveContains(query)
                if !hit { return false }
            }
            return true
        }
        .sorted { a, b in
            if a.meetings.count != b.meetings.count { return a.meetings.count > b.meetings.count }
            if a.lastSeen != b.lastSeen { return a.lastSeen > b.lastSeen }
            return a.displayName.localizedCaseInsensitiveCompare(b.displayName) == .orderedAscending
        }

        let items = filtered.map { p in
            PersonItem(
                id: p.id.uuidString,
                display_name: p.displayName,
                name: p.name.isEmpty ? nil : p.name,
                is_me: p.id == meID,
                meeting_count: p.meetings.count,
                meetings: p.meetings.sorted(by: >),
                last_seen: formatDate(p.lastSeen),
                quote: p.quote.isEmpty ? nil : p.quote
            )
        }
        return encodeResult(PeopleListPayload(total: items.count, people: items))
    }

    private func listDictations(_ args: [String: JSONValue]) -> ToolResult {
        let fromDate: Date?
        let toDate: Date?
        let pagination: (limit: Int, offset: Int)
        do {
            fromDate = try optionalDate(args, key: "from", endOfDay: false)
            toDate = try optionalDate(args, key: "to", endOfDay: true)
            pagination = try parsePagination(args, defaultLimit: 50, maxLimit: 200)
        } catch let err as ArgError {
            return .error(err.message)
        } catch {
            return .error(error.localizedDescription)
        }

        let query = args["query"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let appFilter = args["app"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        let matched = data.history()
            .sorted { $0.date > $1.date }
            .filter { d in
                if !matchesDateRange(d.date, from: fromDate, to: toDate) { return false }
                if !appFilter.isEmpty, !(d.app ?? "").localizedCaseInsensitiveContains(appFilter) { return false }
                if !query.isEmpty {
                    let hit = d.text.localizedCaseInsensitiveContains(query)
                        || (d.app ?? "").localizedCaseInsensitiveContains(query)
                    if !hit { return false }
                }
                return true
            }

        let totalWords = matched.reduce(0) { $0 + $1.words }
        let page = Array(matched.dropFirst(pagination.offset).prefix(pagination.limit))
        let items = page.map { d in
            DictationItem(
                id: d.id.uuidString,
                date: formatDate(d.date),
                text: d.text,
                app: d.app,
                seconds: (d.seconds * 100).rounded() / 100,
                words: d.words
            )
        }
        return encodeResult(DictationsListPayload(
            total: matched.count,
            returned: items.count,
            total_words: totalWords,
            dictations: items
        ))
    }

    private func getDictionaryAndSnippets(_ args: [String: JSONValue]) -> ToolResult {
        let query = args["query"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        let dict = data.dictionary().filter { entry in
            guard !query.isEmpty else { return true }
            return entry.phrase.localizedCaseInsensitiveContains(query)
                || entry.replacement.localizedCaseInsensitiveContains(query)
        }.map { entry in
            DictionaryItem(
                id: entry.id.uuidString,
                phrase: entry.phrase,
                replacement: entry.replacement.isEmpty ? nil : entry.replacement
            )
        }

        let snippets = data.snippets().filter { snippet in
            guard !query.isEmpty else { return true }
            return snippet.trigger.localizedCaseInsensitiveContains(query)
                || snippet.expansion.localizedCaseInsensitiveContains(query)
        }.map { snippet in
            SnippetItem(id: snippet.id.uuidString, trigger: snippet.trigger, expansion: snippet.expansion)
        }

        return encodeResult(DictionaryAndSnippetsPayload(dictionary: dict, snippets: snippets))
    }

    // MARK: - Opt-in write tools

    private func updateMeetingTags(_ args: [String: JSONValue]) -> ToolResult {
        guard let id = args["id"]?.stringValue, !id.isEmpty else {
            return .error("Missing required argument 'id'.")
        }
        guard let meeting = data.meeting(id: id) else {
            return .error("Meeting not found: \(id)")
        }

        let hasSet = args["set"] != nil
        let hasAdd = args["add"] != nil
        let hasRemove = args["remove"] != nil
        if hasSet && (hasAdd || hasRemove) {
            return .error("'set' cannot be combined with 'add' or 'remove'.")
        }
        if !hasSet && !hasAdd && !hasRemove {
            return .error("Provide 'set', 'add', or 'remove'.")
        }

        var next: [String]
        if hasSet {
            guard let raw = stringArray(args["set"]) else { return .error("'set' must be an array of strings.") }
            var cleaned: [String] = []
            for item in raw {
                guard let tag = MeetingTags.clean(item) else {
                    return .error("Invalid tag '\(item)': tags must be non-empty and at most \(MeetingTags.maxLength) characters.")
                }
                if !cleaned.contains(tag) { cleaned.append(tag) }
            }
            next = cleaned
        } else {
            next = MeetingTags.read(meeting.dir)
            if hasRemove {
                guard let raw = stringArray(args["remove"]) else { return .error("'remove' must be an array of strings.") }
                let toRemove = Set(raw.compactMap(MeetingTags.clean))
                next.removeAll { toRemove.contains($0) }
            }
            if hasAdd {
                guard let raw = stringArray(args["add"]) else { return .error("'add' must be an array of strings.") }
                for item in raw {
                    guard let tag = MeetingTags.clean(item) else {
                        return .error("Invalid tag '\(item)': tags must be non-empty and at most \(MeetingTags.maxLength) characters.")
                    }
                    if !next.contains(tag) { next.append(tag) }
                }
            }
        }

        if next.count > MeetingTags.maxCount {
            return .error("A meeting can have at most \(MeetingTags.maxCount) tags (requested \(next.count)).")
        }

        do {
            try MeetingTags.write(next, to: meeting.dir)
        } catch {
            return .error("Could not write tags: \(error.localizedDescription)")
        }

        return encodeResult(MeetingTagsResultPayload(id: meeting.folderID, tags: MeetingTags.read(meeting.dir)))
    }

    private func renameMeeting(_ args: [String: JSONValue]) -> ToolResult {
        guard let id = args["id"]?.stringValue, !id.isEmpty else {
            return .error("Missing required argument 'id'.")
        }
        guard let title = args["title"]?.stringValue else {
            return .error("Missing required argument 'title'.")
        }
        guard let meeting = data.meeting(id: id) else {
            return .error("Meeting not found: \(id)")
        }

        do {
            try MeetingTitle.write(title, to: meeting.dir)
            let updatedName = MeetingTitle.read(meeting.dir)
            let heading = updatedName ?? meeting.title
            if let transcriptURL = meeting.transcript {
                try MeetingTitle.retitle(transcript: transcriptURL, heading: heading)
            }
            return encodeResult(RenameMeetingResultPayload(id: meeting.folderID, name: updatedName, title: heading))
        } catch {
            return .error("Could not rename meeting: \(error.localizedDescription)")
        }
    }

    // MARK: - Helpers

    private struct ArgError: Error {
        let message: String
    }

    private func stringArray(_ value: JSONValue?) -> [String]? {
        guard let arr = value?.arrayValue else { return nil }
        var out: [String] = []
        for item in arr {
            guard let s = item.stringValue else { return nil }
            out.append(s)
        }
        return out
    }

    private func parsePagination(_ args: [String: JSONValue], defaultLimit: Int, maxLimit: Int) throws -> (limit: Int, offset: Int) {
        let limit = try parseLimit(args, defaultLimit: defaultLimit, maxLimit: maxLimit)
        let offset = try parseBoundedInt(args, key: "offset", defaultValue: 0, min: 0, max: Int.max)
        return (limit, offset)
    }

    private func parseLimit(_ args: [String: JSONValue], defaultLimit: Int, maxLimit: Int) throws -> Int {
        guard let raw = args["limit"] else { return defaultLimit }
        guard let v = raw.intValue else { throw ArgError(message: "'limit' must be an integer.") }
        guard v >= 1 else { throw ArgError(message: "'limit' must be at least 1.") }
        return min(v, maxLimit)
    }

    private func parseBoundedInt(_ args: [String: JSONValue], key: String, defaultValue: Int, min lo: Int, max hi: Int) throws -> Int {
        guard let raw = args[key] else { return defaultValue }
        guard let v = raw.intValue else { throw ArgError(message: "'\(key)' must be an integer.") }
        guard v >= lo else { throw ArgError(message: "'\(key)' must be at least \(lo).") }
        return Swift.min(v, hi)
    }

    private func optionalDate(_ args: [String: JSONValue], key: String, endOfDay: Bool) throws -> Date? {
        guard let rawValue = args[key] else { return nil }
        guard let raw = rawValue.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) else {
            throw ArgError(message: "'\(key)' must be a date string (YYYY-MM-DD or ISO 8601).")
        }
        if raw.isEmpty { return nil }
        guard let parsed = Self.parseDateFilter(raw, endOfDay: endOfDay) else {
            throw ArgError(message: "Invalid '\(key)' date '\(raw)': expected YYYY-MM-DD or ISO 8601.")
        }
        return parsed
    }

    /// Parses YYYY-MM-DD in the local timezone (matching meeting folder timestamps) or full ISO 8601.
    static func parseDateFilter(_ raw: String, endOfDay: Bool, timeZone: TimeZone = .current) -> Date? {
        if raw.count == 10, raw.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.timeZone = timeZone
            f.dateFormat = "yyyy-MM-dd"
            guard let start = f.date(from: raw) else { return nil }
            guard endOfDay else { return start }
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = timeZone
            // End of day inclusive: one millisecond before the next day starts.
            return cal.date(byAdding: .day, value: 1, to: start)?.addingTimeInterval(-0.001)
        }

        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = iso.date(from: raw) { return d }
        iso.formatOptions = [.withInternetDateTime]
        return iso.date(from: raw)
    }

    private func matchesDateRange(_ date: Date?, from: Date?, to: Date?) -> Bool {
        guard from != nil || to != nil else { return true }
        guard let date else { return false }
        if let from, date < from { return false }
        if let to, date > to { return false }
        return true
    }

    private func summaryMatches(_ summary: MeetingSummary?, query: String) -> Bool {
        guard let s = summary else { return false }
        if s.title?.localizedCaseInsensitiveContains(query) == true { return true }
        if s.about.contains(where: { $0.localizedCaseInsensitiveContains(query) }) { return true }
        if s.decisions.contains(where: { $0.localizedCaseInsensitiveContains(query) }) { return true }
        if s.openQuestions.contains(where: { $0.localizedCaseInsensitiveContains(query) }) { return true }
        return s.nextSteps.contains {
            $0.what.localizedCaseInsensitiveContains(query)
                || ($0.who?.localizedCaseInsensitiveContains(query) ?? false)
                || ($0.deadline?.localizedCaseInsensitiveContains(query) ?? false)
        }
    }

    private func formatDate(_ date: Date) -> String {
        let iso = ISO8601DateFormatter()
        iso.timeZone = .current
        iso.formatOptions = [.withInternetDateTime]
        return iso.string(from: date)
    }

    private static let transcriptBudget = 50_000

    private static func line(_ s: Transcript.Segment) -> String {
        "[\(Transcript.formatTimestamp(s.start))] \(s.speaker): \(s.text)"
    }

    private func encodeResult<T: Encodable>(_ payload: T) -> ToolResult {
        do {
            // Compact because agents read these, and indentation alone was a third of a long transcript.
            return .ok(String(decoding: try JSONFormat.compact(payload), as: UTF8.self))
        } catch {
            return .error("Failed to encode response: \(error.localizedDescription)")
        }
    }
}

// MARK: - Response payloads

private struct MeetingListPayload: Encodable {
    let total: Int
    let returned: Int
    let meetings: [MeetingListItem]
}

private struct MeetingListItem: Encodable {
    let id: String
    let date: String?
    let name: String?
    let title: String
    let speakers: [String]
    let tags: [String]
    let has_transcript: Bool
    let has_summary: Bool
    let has_video: Bool
}

private struct MeetingDetailPayload: Encodable {
    let id: String
    let date: String?
    let name: String?
    let title: String
    let speakers: [String]
    let tags: [String]
    let has_video: Bool
    let duration_seconds: Double?
    let meta: MeetingMeta?
    let summary: MeetingSummary?
    let total_segments: Int
    let returned_segments: Int?
    let truncated: Bool?
    let next_offset: Int?
    let transcript: String?
    let segments: [TranscriptSegmentItem]?
    let transcript_markdown: String?
}

private struct TranscriptSegmentItem: Encodable {
    let timestamp: String
    let start: Double
    let end: Double
    let speaker: String
    let channel: String?
    let text: String

    init(_ s: Transcript.Segment) {
        timestamp = Transcript.formatTimestamp(s.start)
        start = (s.start * 100).rounded() / 100
        end = (s.end * 100).rounded() / 100
        speaker = s.speaker
        channel = s.channel.isEmpty ? nil : s.channel
        text = s.text
    }
}

private struct ContextSegment: Encodable {
    let timestamp: String
    let speaker: String
    let text: String

    init(_ s: Transcript.Segment) {
        timestamp = Transcript.formatTimestamp(s.start)
        speaker = s.speaker
        text = s.text
    }
}

private struct SearchTranscriptsPayload: Encodable {
    let query: String
    let total_matches: Int
    let returned: Int
    let matches: [TranscriptSearchHit]
}

private struct TranscriptSearchHit: Encodable {
    let meeting_id: String
    let meeting_date: String?
    let meeting_title: String
    let tags: [String]
    let timestamp: String
    let start: Double
    let end: Double
    let speaker: String
    let text: String
    let before: [ContextSegment]?
    let after: [ContextSegment]?
}

private struct PeopleListPayload: Encodable {
    let total: Int
    let people: [PersonItem]
}

private struct PersonItem: Encodable {
    let id: String
    let display_name: String
    let name: String?
    let is_me: Bool
    let meeting_count: Int
    let meetings: [String]
    let last_seen: String
    let quote: String?
}

private struct DictationsListPayload: Encodable {
    let total: Int
    let returned: Int
    let total_words: Int
    let dictations: [DictationItem]
}

private struct DictationItem: Encodable {
    let id: String
    let date: String
    let text: String
    let app: String?
    let seconds: Double
    let words: Int
}

private struct DictionaryAndSnippetsPayload: Encodable {
    let dictionary: [DictionaryItem]
    let snippets: [SnippetItem]
}

private struct DictionaryItem: Encodable {
    let id: String
    let phrase: String
    let replacement: String?
}

private struct SnippetItem: Encodable {
    let id: String
    let trigger: String
    let expansion: String
}

private struct MeetingTagsResultPayload: Encodable {
    let id: String
    let tags: [String]
}

private struct RenameMeetingResultPayload: Encodable {
    let id: String
    let name: String?
    let title: String
}
