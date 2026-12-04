import Foundation
import Testing
@testable import Screamr

@Test func tagsAreTrimmedLowercasedAndAtMost32Characters() {
    #expect(MeetingTags.clean("  Daily \n") == "daily")
    #expect(MeetingTags.clean("   ") == nil)
    #expect(MeetingTags.clean(String(repeating: "a", count: 32))?.count == 32)
    #expect(MeetingTags.clean(String(repeating: "a", count: 33)) == nil)
    // Decomposed "ã" (a + combining tilde) is the same tag as the precomposed one.
    #expect(MeetingTags.clean("Reunia\u{0303}o") == "reunião")
}

@Test func tagListsAreUniqueAndCappedAtTen() {
    #expect(MeetingTags.normalize(["Cliente", "cliente ", "", "1:1"]) == ["cliente", "1:1"])
    #expect(MeetingTags.normalize((1...12).map { "t\($0)" }).count == 10)
}

@Test func tagsJSONIsReadLeniently() {
    #expect(MeetingTags.decode(Data(#"["Daily", 3, "daily", "reunião"]"#.utf8)) == ["daily", "reunião"])
    #expect(MeetingTags.decode(Data(#"{"tags": ["x"]}"#.utf8)).isEmpty)
    #expect(MeetingTags.decode(Data("not json".utf8)).isEmpty)
}

@Test func removingEveryTagKeepsAnEmptyFileSoSyncCarriesIt() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    #expect(MeetingTags.read(dir).isEmpty)
    try MeetingTags.write(["1:1", "Cliente/ACME"], to: dir)
    #expect(try String(contentsOf: dir.appendingPathComponent(MeetingTags.file), encoding: .utf8) == #"["1:1","cliente/acme"]"#)
    #expect(MeetingTags.read(dir) == ["1:1", "cliente/acme"])
    try MeetingTags.write([], to: dir)
    #expect(try String(contentsOf: dir.appendingPathComponent(MeetingTags.file), encoding: .utf8) == "[]")
}

@Test func aSummaryFromPdiLabDecodes() throws {
    let json = """
    {"version": 1, "title": null, "about": ["Status do PDI"], "decisions": ["Manter a daily"],
     "next_steps": [{"who": "Marina", "what": "Revisar o rubric", "deadline": "2026-12-10"}, {"who": null, "what": "Marcar 1:1", "deadline": null}],
     "open_questions": [], "model": "claude-sonnet-5-5", "generated_at": "2026-12-03T14:00:00.000Z"}
    """
    let summary = try #require(MeetingSummary.decode(Data(json.utf8)))
    #expect(summary.title == nil)
    #expect(summary.nextSteps == [.init(who: "Marina", what: "Revisar o rubric", deadline: "2026-12-10"), .init(who: nil, what: "Marcar 1:1", deadline: nil)])
    #expect(summary.openQuestions.isEmpty && !summary.isEmpty)
    #expect(summary.generatedDate == Date(timeIntervalSince1970: 1_796_306_400))
    let noFraction = json.replacingOccurrences(of: "14:00:00.000Z", with: "14:00:00Z")
    #expect(MeetingSummary.decode(Data(noFraction.utf8))?.generatedDate == summary.generatedDate)
}

@Test func aSummaryCopiesAsTextWithOnlyItsNonEmptySections() {
    let summary = MeetingSummary(
        version: 1, title: nil, about: ["Status do PDI", "Daily"], decisions: [],
        nextSteps: [.init(who: "Marina", what: "Revisar o rubric", deadline: "2026-12-10"), .init(who: nil, what: "Marcar 1:1", deadline: "")],
        openQuestions: ["Quem apresenta?"], model: "m", generatedAt: "x")
    #expect(summary.copyText == """
    About
    - Status do PDI
    - Daily

    Next steps
    - Marina: Revisar o rubric (until 2026-12-10)
    - Marcar 1:1

    Open questions
    - Quem apresenta?
    """)
}

@Test func anUnknownOrBrokenSummaryIsIgnored() {
    #expect(MeetingSummary.decode(Data(#"{"version": 2, "about": [], "decisions": [], "next_steps": [], "open_questions": [], "model": "m", "generated_at": "x"}"#.utf8)) == nil)
    #expect(MeetingSummary.decode(Data(#"{"version": 1}"#.utf8)) == nil)
    #expect(MeetingSummary.decode(Data("[]".utf8)) == nil)
}

@Test func writingASummaryEncodesNullOptionalsAndRoundTrips() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }

    let summary = MeetingSummary(
        version: 1,
        title: nil,
        about: ["Weekly sync"],
        decisions: [],
        nextSteps: [.init(who: nil, what: "Follow up with design", deadline: nil)],
        openQuestions: [],
        model: "google/gemini-2.5-flash",
        generatedAt: "2026-12-04T13:00:00Z"
    )
    try MeetingSummary.write(summary, to: dir)
    let raw = try String(contentsOf: dir.appendingPathComponent(MeetingSummary.file), encoding: .utf8)
    // Sync server's cleanSummary requires explicit null rather than omitted keys.
    #expect(raw.contains("\"title\" : null"))
    #expect(raw.contains("\"who\" : null"))
    #expect(raw.contains("\"deadline\" : null"))
    #expect(MeetingSummary.read(dir) == summary)
}
