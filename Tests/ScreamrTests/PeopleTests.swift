import Foundation
import Testing
@testable import Screamr

private func unit(_ v: [Float]) -> [Float] { VoicePrinter.mean([v]) }

@Test func matchesClosestPersonWithinThresholdOnly() {
    let ana = Person(number: 1, voice: unit([1, 0, 0]))
    let bia = Person(number: 2, voice: unit([0, 1, 0]))
    #expect(PeopleMatcher.match(unit([0.95, 0.1, 0]), in: [ana, bia]) == 0)
    #expect(PeopleMatcher.match(unit([0.1, 0.95, 0]), in: [ana, bia]) == 1)
    #expect(PeopleMatcher.match(unit([1, 1, 1]), in: [ana, bia]) == nil) // equally far from both, distance ~0.42
    #expect(PeopleMatcher.match(unit([1, 0, 0]), in: []) == nil)
}

@Test func absorbingKeepsVoiceNormalizedAndWeighted() {
    var p = Person(number: 1, voice: unit([1, 0]), samples: 3)
    PeopleMatcher.absorb(unit([0, 1]), into: &p)
    #expect(p.samples == 4)
    #expect(abs(p.voice[0] - 0.9487) < 0.001) // (3, 1) normalized: three old samples outweigh one new
    #expect(abs(p.voice.reduce(0) { $0 + $1 * $1 } - 1) < 0.0001)
}

@Test func mergeCombinesHistoryAndRemembersMergedIDs() {
    var target = Person(number: 1, voice: unit([1, 0]), meetings: ["a", "b"])
    let source = Person(number: 2, name: "Ana", voice: unit([1, 0]), meetings: ["b", "c"], quote: "hi")
    PeopleMatcher.merge(source, into: &target)
    #expect(target.meetings == ["a", "b", "c"])
    #expect(target.name == "Ana")
    #expect(target.quote == "hi")
    #expect(target.samples == 2)
    #expect(target.mergedIDs == [source.id])
}

@Test func speakerRangesMergeShortPausesPerSpeaker() {
    let words = [
        Transcript.Word(text: "a", start: 0, end: 1, type: "word", speaker_id: "speaker_0"),
        Transcript.Word(text: " ", start: 1, end: 1.2, type: "spacing", speaker_id: "speaker_0"),
        Transcript.Word(text: "b", start: 1.3, end: 2, type: "word", speaker_id: "speaker_0"),
        Transcript.Word(text: "c", start: 2.2, end: 3, type: "word", speaker_id: "speaker_1"),
        Transcript.Word(text: "d", start: 9, end: 10, type: "word", speaker_id: "speaker_0"),
    ]
    let r = PeopleMatcher.speakerRanges(words)
    #expect(r["speaker_0"]!.map(\.start) == [0, 9])
    #expect(r["speaker_0"]!.map(\.end) == [2, 10])
    #expect(r["speaker_1"]!.count == 1)
}

@Test func clipsSkipTooLittleSpeechAndCapWindows() {
    let rate = 16_000.0
    #expect(VoicePrinter.clips(samples: [Float](repeating: 0.1, count: Int(2 * rate))).isEmpty)
    let clips = VoicePrinter.clips(samples: [Float](repeating: 0.1, count: Int(25 * rate)))
    #expect(clips.map(\.count) == [Int(10 * rate), Int(10 * rate), Int(5 * rate)])
    #expect(VoicePrinter.clips(samples: [Float](repeating: 0.1, count: Int(21 * rate))).count == 2) // 1 s tail dropped
}

@Test func excerptsEndOnWordBoundary() {
    #expect(Meeting.excerpt("short") == "short")
    #expect(Meeting.excerpt("alpha beta gamma", limit: 12) == "alpha beta\u{2026}")
}

@Test func pruningDropsDeletedMeetingsAndForgetsOrphanedUnknowns() {
    let gone = Person(number: 1, voice: unit([1, 0]), meetings: ["deleted"])
    let zero = Person(number: 2, voice: unit([0, 1]), meetings: [])
    let partial = Person(number: 3, voice: unit([1, 1]), meetings: ["deleted", "kept"])
    let named = Person(number: 4, name: "Rodrigo", voice: unit([1, 0]), meetings: ["deleted"])
    let me = Person(number: 5, voice: unit([0, 1]), meetings: ["deleted"], isMe: true)

    let pruned = PeopleMatcher.prune([gone, zero, partial, named, me], keeping: ["kept"])
    #expect(pruned.map(\.number) == [3, 4, 5])
    #expect(pruned[0].meetings == ["kept"])
    #expect(pruned[1].meetings.isEmpty)
    #expect(pruned[1].voice == named.voice)
    #expect(pruned[2].meetings.isEmpty)
}

@Test func refreshingMeetingsPrunesOrphanedUnknownsFromStore() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let keptDir = root.appendingPathComponent("Meetings/2026-12-01 10.00.00")
    try FileManager.default.createDirectory(at: keptDir, withIntermediateDirectories: true)

    let stale = Person(number: 1, voice: unit([1, 0]), meetings: ["2026-11-01 10.00.00"])
    let active = Person(number: 2, voice: unit([0, 1]), meetings: ["2026-11-01 10.00.00", "2026-12-01 10.00.00"])
    let named = Person(number: 3, name: "Ana", voice: unit([1, 1]), meetings: ["2026-12-01 10.00.00"])
    try JSONEncoder().encode([stale, active, named]).write(to: root.appendingPathComponent("people.json"))

    let store = Store(dir: root)
    #expect(store.people.map(\.number) == [2, 3])
    #expect(store.people[0].meetings == ["2026-12-01 10.00.00"])

    // Deleting the remaining meeting removes the now-orphaned unknown, while keeping Ana.
    try FileManager.default.removeItem(at: keptDir)
    store.refreshMeetings()
    #expect(store.people.map(\.number) == [3])
    #expect(store.people[0].meetings.isEmpty)

    let saved = try JSONDecoder().decode([Person].self, from: Data(contentsOf: root.appendingPathComponent("people.json")))
    #expect(saved.map(\.number) == [3])
}
