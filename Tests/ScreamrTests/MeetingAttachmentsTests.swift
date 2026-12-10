import AppKit
import CoreText
import Foundation
import Testing
@testable import Screamr

private func tempDir() throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

private func write(_ text: String, as name: String, in dir: URL) throws -> URL {
    let url = dir.appendingPathComponent(name)
    try Data(text.utf8).write(to: url)
    return url
}

private func summary(_ dir: URL) throws -> String {
    try String(contentsOf: dir.appendingPathComponent(MeetingAttachments.summaryFile), encoding: .utf8)
}

@Test func attachmentsRenderOneSectionPerFile() {
    let text = MeetingAttachments.render([("a.txt", "First"), ("b.md", "Second\n")])
    #expect(text == "# Attachments\n\n## a.txt\n\nFirst\n\n## b.md\n\nSecond\n")
}

@Test func aFileWithoutTextGetsAPlaceholder() {
    #expect(MeetingAttachments.render([("photo.png", nil), ("blank.txt", "  \n")])
        == "# Attachments\n\n## photo.png\n\n[no text extracted]\n\n## blank.txt\n\n[no text extracted]\n")
}

@Test func aLongDocumentIsCutAtFortyThousandCharactersAndMarked() {
    let text = MeetingAttachments.render([("big.txt", String(repeating: "x", count: 50_000)), ("small.txt", "ok")])
    #expect(text.contains(String(repeating: "x", count: 40_000) + "\n[truncated]\n\n## small.txt\n\nok"))
    #expect(!text.contains(String(repeating: "x", count: 40_001)))
    // A document that fits is not marked.
    #expect(!MeetingAttachments.render([("a.txt", String(repeating: "x", count: 40_000))]).contains("[truncated]"))
}

@Test func theWholeFileIsCutAtOneHundredTwentyThousandCharacters() {
    let doc = String(repeating: "y", count: 40_000)
    let text = MeetingAttachments.render((1...5).map { ("d\($0).txt", doc) })
    #expect(text.count <= MeetingAttachments.totalLimit)
    #expect(text.hasSuffix("\n[truncated]\n"))
    #expect(text.contains("## d1.txt") && text.contains("## d3.txt"))
    #expect(!text.contains("## d5.txt"))
}

@Test func clashingNamesGetANumberBeforeTheExtension() {
    #expect(MeetingAttachments.uniqueName("a.pdf", avoiding: []) == "a.pdf")
    #expect(MeetingAttachments.uniqueName("a.pdf", avoiding: ["a.pdf"]) == "a 2.pdf")
    #expect(MeetingAttachments.uniqueName("a.pdf", avoiding: ["a.pdf", "a 2.pdf"]) == "a 3.pdf")
    #expect(MeetingAttachments.uniqueName("notes", avoiding: ["notes"]) == "notes 2")
}

@Test func addingCopiesTheOriginalAndWritesTheSummary() throws {
    let meeting = try tempDir(), inbox = try tempDir(), other = try tempDir()
    defer { for dir in [meeting, inbox, other] { try? FileManager.default.removeItem(at: dir) } }
    let first = try write("Agenda", as: "plan.txt", in: inbox)
    let second = try write("Other plan", as: "plan.txt", in: other)

    let result = try MeetingAttachments.add([first, second], to: meeting)
    #expect(result.failures.isEmpty)
    #expect(MeetingAttachments.list(meeting).map(\.lastPathComponent) == ["plan 2.txt", "plan.txt"])
    #expect(FileManager.default.fileExists(atPath: first.path))
    #expect(try summary(meeting) == "# Attachments\n\n## plan 2.txt\n\nOther plan\n\n## plan.txt\n\nAgenda\n")
}

@Test func droppedFoldersAreSkipped() throws {
    let meeting = try tempDir(), inbox = try tempDir()
    defer { for dir in [meeting, inbox] { try? FileManager.default.removeItem(at: dir) } }
    let folder = inbox.appendingPathComponent("docs")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try MeetingAttachments.add([folder], to: meeting)
    #expect(MeetingAttachments.list(meeting).isEmpty)
    #expect(!FileManager.default.fileExists(atPath: meeting.appendingPathComponent(MeetingAttachments.summaryFile).path))
}

@Test func removingTheLastAttachmentKeepsAnEmptySummarySoSyncCarriesIt() throws {
    let meeting = try tempDir(), inbox = try tempDir()
    defer { for dir in [meeting, inbox] { try? FileManager.default.removeItem(at: dir) } }
    let a = try write("A", as: "a.txt", in: inbox), b = try write("B", as: "b.txt", in: inbox)
    try MeetingAttachments.add([a, b], to: meeting)

    try MeetingAttachments.remove(MeetingAttachments.list(meeting)[0], from: meeting)
    #expect(try summary(meeting) == "# Attachments\n\n## b.txt\n\nB\n")

    try MeetingAttachments.remove(MeetingAttachments.list(meeting)[0], from: meeting)
    #expect(MeetingAttachments.list(meeting).isEmpty)
    #expect(!FileManager.default.fileExists(atPath: meeting.appendingPathComponent(MeetingAttachments.folder).path))
    // Deleting the file would let the server's copy come back on the next sync.
    #expect(try summary(meeting) == "# Attachments\n")
}

@Test func plainTextFilesAreReadAndBinariesAreNot() throws {
    let dir = try tempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    #expect(MeetingAttachments.extractText(from: try write("a,b\n1,2\n", as: "t.csv", in: dir)) == "a,b\n1,2\n")
    #expect(MeetingAttachments.extractText(from: try write(#"{"k": "reunião"}"#, as: "t.json", in: dir)) == #"{"k": "reunião"}"#)
    #expect(MeetingAttachments.extractText(from: try write("no extension", as: "LICENSE", in: dir)) == "no extension")
    let binary = dir.appendingPathComponent("blob.bin")
    try Data([0x89, 0x50, 0x4E, 0x47, 0x00, 0xFF, 0xFE]).write(to: binary)
    #expect(MeetingAttachments.extractText(from: binary) == nil)
    #expect(MeetingAttachments.extractText(from: try write("  \n", as: "blank.txt", in: dir)) == nil)
}

@Test func aHugeTextFileIsReadOnlyPartially() throws {
    let dir = try tempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    // The read limit can land in the middle of a character: the multi-byte tail must not make the file unreadable.
    let url = try write(String(repeating: "ã", count: 300_000), as: "big.txt", in: dir)
    let text = try #require(MeetingAttachments.extractText(from: url))
    #expect(text.count >= 100_000)
}

@Test func rtfTextIsExtracted() throws {
    let dir = try tempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let source = NSAttributedString(string: "Ata da reunião")
    let rtf = try source.data(from: NSRange(location: 0, length: source.length),
                              documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
    let url = dir.appendingPathComponent("ata.rtf")
    try rtf.write(to: url)
    #expect(MeetingAttachments.extractText(from: url)?.trimmingCharacters(in: .whitespacesAndNewlines) == "Ata da reunião")
}

@Test func pdfTextIsExtracted() throws {
    let dir = try tempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let url = dir.appendingPathComponent("scope.pdf")
    var box = CGRect(x: 0, y: 0, width: 300, height: 200)
    let context = try #require(CGContext(url as CFURL, mediaBox: &box, nil))
    context.beginPDFPage(nil)
    let line = CTLineCreateWithAttributedString(NSAttributedString(string: "Project scope"))
    context.textPosition = CGPoint(x: 20, y: 100)
    CTLineDraw(line, context)
    context.endPDFPage()
    context.closePDF()
    #expect(MeetingAttachments.extractText(from: url)?.contains("Project scope") == true)
}

@Test func syncNeverListsTheAttachmentsFolderButListsTheSummary() async throws {
    let root = try tempDir(), inbox = try tempDir()
    defer { for dir in [root, inbox] { try? FileManager.default.removeItem(at: dir) } }
    let meeting = root.appendingPathComponent("2026-12-04 10.00.00")
    try FileManager.default.createDirectory(at: meeting, withIntermediateDirectories: true)
    try MeetingAttachments.add([try write("Agenda", as: "plan.txt", in: inbox)], to: meeting)
    #expect(FileManager.default.fileExists(atPath: meeting.appendingPathComponent("attachments/plan.txt").path))

    let engine = SyncEngine(root: root, stateFile: root.appendingPathComponent(".state.json"))
    let manifest = try await engine.manifest(meeting)
    #expect(Set(manifest.keys) == [MeetingAttachments.summaryFile])
}

@Test func summaryContextIsTheAttachmentsWithoutTheHeader() throws {
    let meeting = try tempDir(), inbox = try tempDir()
    defer { for dir in [meeting, inbox] { try? FileManager.default.removeItem(at: dir) } }
    #expect(MeetingAttachments.summaryContext(meeting) == nil)

    let agenda = try write("Agenda", as: "plan.txt", in: inbox)
    try MeetingAttachments.add([agenda], to: meeting)
    #expect(MeetingAttachments.summaryContext(meeting) == "## plan.txt\n\nAgenda")

    // After the last removal only the header is left, which is no context at all.
    try MeetingAttachments.remove(try #require(MeetingAttachments.list(meeting).first), from: meeting)
    #expect(MeetingAttachments.summaryContext(meeting) == nil)
}
