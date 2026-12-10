import AppKit
import Foundation
import PDFKit

/// Documents attached to a meeting. The originals live in the folder's `attachments/` subfolder, which sync
/// ignores (it only lists top-level files), so they stay on this Mac. Their extracted text goes into
/// `attachments.md`, which does sync: pdi-lab reads it from the server as context for the meeting summary.
enum MeetingAttachments {
    static let folder = "attachments"
    static let summaryFile = "attachments.md"
    static let documentLimit = 40_000
    static let totalLimit = 120_000
    static let noText = "[no text extracted]"
    static let truncated = "[truncated]"
    private static let header = "# Attachments"
    /// Enough bytes for `documentLimit` characters even in 4-byte UTF-8, so a huge log isn't read whole.
    private static let readLimit = 400_000

    // MARK: Files

    /// The originals in name order, without hidden files like .DS_Store.
    static func list(_ dir: URL) -> [URL] {
        let items = (try? FileManager.default.contentsOfDirectory(
            at: dir.appendingPathComponent(folder, isDirectory: true), includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles])) ?? []
        return items.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    /// A name not yet taken in `existing`: "a.pdf" becomes "a 2.pdf", then "a 3.pdf".
    static func uniqueName(_ name: String, avoiding existing: Set<String>) -> String {
        guard existing.contains(name) else { return name }
        let ext = (name as NSString).pathExtension
        let stem = (name as NSString).deletingPathExtension
        var n = 2
        while true {
            let candidate = ext.isEmpty ? "\(stem) \(n)" : "\(stem) \(n).\(ext)"
            if !existing.contains(candidate) { return candidate }
            n += 1
        }
    }

    /// Copies each file into the meeting's `attachments/` and rewrites `attachments.md` once.
    /// A file that can't be copied is reported and the rest still go in. Folders are skipped, except
    /// packages like .rtfd, which are documents that happen to be directories.
    @discardableResult
    static func add(_ sources: [URL], to dir: URL) throws -> (added: [URL], failures: [String]) {
        let target = dir.appendingPathComponent(folder, isDirectory: true)
        var taken = Set(list(dir).map(\.lastPathComponent))
        var added: [URL] = []
        var failures: [String] = []
        for source in sources {
            let values = try? source.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
            if values?.isDirectory == true && values?.isPackage != true && source.pathExtension.lowercased() != "rtfd" { continue }
            let name = uniqueName(source.lastPathComponent, avoiding: taken)
            do {
                try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
                let copy = target.appendingPathComponent(name)
                try FileManager.default.copyItem(at: source, to: copy)
                taken.insert(name)
                added.append(copy)
            } catch {
                failures.append("\(source.lastPathComponent): \(error.localizedDescription)")
            }
        }
        if !added.isEmpty { try regenerate(dir) }
        return (added, failures)
    }

    static func remove(_ attachment: URL, from dir: URL) throws {
        try FileManager.default.removeItem(at: attachment)
        if list(dir).isEmpty { try? FileManager.default.removeItem(at: attachment.deletingLastPathComponent()) }
        try regenerate(dir)
    }

    /// Rewrites `attachments.md` from the originals. With none left it keeps a header-only file instead of
    /// deleting it: sync never propagates a removed file, so the server's copy would come back with the
    /// old text (the same reason `MeetingTags` writes `[]`). A meeting that never had attachments gets no file.
    static func regenerate(_ dir: URL) throws {
        let file = dir.appendingPathComponent(summaryFile)
        let docs = list(dir)
        if docs.isEmpty && !FileManager.default.fileExists(atPath: file.path) { return }
        let text = render(docs.map { (name: $0.lastPathComponent, text: extractText(from: $0)) })
        try Data(text.utf8).write(to: file, options: .atomic)
    }

    /// The attached documents' text for the summary prompt, without the `# Attachments` header. It reads
    /// `attachments.md` instead of the originals so a Mac that only has the synced copy gets the same context.
    /// Nil when the meeting never had attachments or the last one was removed.
    static func summaryContext(_ dir: URL) -> String? {
        guard let text = try? String(contentsOf: dir.appendingPathComponent(summaryFile), encoding: .utf8) else { return nil }
        var body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if body.hasPrefix(header) { body = String(body.dropFirst(header.count)).trimmingCharacters(in: .whitespacesAndNewlines) }
        return body.isEmpty ? nil : body
    }

    // MARK: Rendering

    /// The contents of `attachments.md`. `text` is nil for a file with nothing to extract. Each document is cut
    /// at `documentLimit` characters and the whole file at `totalLimit`; a cut document ends with `[truncated]`,
    /// and documents that no longer fit are left out.
    static func render(_ docs: [(name: String, text: String?)]) -> String {
        var out = header
        for doc in docs {
            let name = doc.name.split(whereSeparator: \.isNewline).joined(separator: " ")
            let head = "\n\n## \(name)\n\n"
            var body = doc.text.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
            if body.isEmpty { body = noText }
            else if body.count > documentLimit { body = String(body.prefix(documentLimit)) + "\n" + truncated }
            // The trailing newline is part of the budget.
            let room = totalLimit - out.count - 1
            if head.count + body.count <= room {
                out += head + body
                continue
            }
            let marker = "\n" + truncated
            let bodyRoom = room - head.count - marker.count
            if bodyRoom > 0 {
                let kept = body.hasSuffix(marker) ? String(body.dropLast(marker.count)) : body
                out += head + String(kept.prefix(bodyRoom)) + marker
            }
            break
        }
        return out + "\n"
    }

    // MARK: Extraction

    /// Text of a document, or nil when it has none (images, other binaries, unreadable files).
    /// The HTML importer uses WebKit and expects the main thread, which is where drops are handled.
    static func extractText(from url: URL) -> String? {
        let ext = url.pathExtension.lowercased()
        let text: String?
        switch ext {
        case "pdf": text = PDFDocument(url: url)?.string
        case "docx": text = attributed(url, .officeOpenXML)
        case "doc": text = attributed(url, .docFormat)
        case "rtf": text = attributed(url, .rtf)
        case "rtfd": text = attributed(url, .rtfd)
        case "html", "htm": text = attributed(url, .html)
        case "odt": text = attributed(url, .openDocument)
        default: text = plainText(url)
        }
        guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return text
    }

    private static func attributed(_ url: URL, _ type: NSAttributedString.DocumentType) -> String? {
        try? NSAttributedString(url: url, options: [.documentType: type], documentAttributes: nil).string
    }

    /// UTF-8 text such as txt, md, csv and json. A NUL byte or invalid UTF-8 means a binary.
    private static func plainText(_ url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard var data = try? handle.read(upToCount: readLimit), !data.contains(0) else { return nil }
        // The read can stop in the middle of a multi-byte character.
        for _ in 0..<4 {
            if let text = String(data: data, encoding: .utf8) { return text }
            guard !data.isEmpty else { break }
            data.removeLast()
        }
        return nil
    }
}
