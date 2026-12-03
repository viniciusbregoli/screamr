import SwiftUI

/// Lays children out in rows, wrapping to the next row when one doesn't fit.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(width: proposal.width ?? .infinity, subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let frames = arrange(width: bounds.width, subviews).frames
        for (view, frame) in zip(subviews, frames) {
            view.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: ProposedViewSize(frame.size))
        }
    }

    private func arrange(width: CGFloat, _ subviews: Subviews) -> (frames: [CGRect], size: CGSize) {
        var frames: [CGRect] = []
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, maxX: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            frames.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
            maxX = max(maxX, x - spacing)
        }
        return (frames, CGSize(width: maxX, height: y + rowHeight))
    }
}

struct TagChip: View {
    let tag: String
    var body: some View {
        Text(tag)
            .font(.caption)
            .foregroundStyle(Theme.subtext0)
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(Theme.surface0, in: Capsule())
    }
}

/// Add and remove a meeting's tags. Each change is written right away; the meeting screen syncs on dismiss.
struct TagEditor: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(Library.self) private var library
    let meeting: MeetingFolder
    @State private var tags: [String]
    @State private var draft = ""
    @State private var error: String?
    @State private var invalid: String?
    @FocusState private var typing: Bool

    init(meeting: MeetingFolder) {
        self.meeting = meeting
        _tags = State(initialValue: meeting.tags)
    }

    /// Tags used in other meetings first (most used first), then the built-in ones, minus what's already on this meeting.
    private var suggestions: [String] {
        var counts: [String: Int] = [:]
        for m in library.meetings { for t in m.tags { counts[t, default: 0] += 1 } }
        let used = counts.keys.sorted { counts[$0]! != counts[$1]! ? counts[$0]! > counts[$1]! : $0 < $1 }
        var seen = Set(tags)
        return (used + MeetingTags.defaults).filter { seen.insert($0).inserted }
    }

    private var full: Bool { tags.count >= MeetingTags.maxCount }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(tags, id: \.self) { tag in
                        Text(tag).foregroundStyle(Theme.text)
                    }
                    .onDelete { offsets in
                        var next = tags
                        next.remove(atOffsets: offsets)
                        save(next)
                    }
                    TextField("Add a tag", text: $draft)
                        .focused($typing)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.done)
                        .disabled(full)
                        .onSubmit { add(draft) }
                        .onChange(of: draft) { invalid = nil }
                } header: {
                    Text("Tags")
                } footer: {
                    if let invalid {
                        Text(invalid).foregroundStyle(Theme.red)
                    } else {
                        Text(full ? "A meeting can have up to \(MeetingTags.maxCount) tags." : "Swipe a tag to remove it.")
                    }
                }
                .listRowBackground(Theme.surface0)
                if !full, !suggestions.isEmpty {
                    Section("Suggestions") {
                        FlowLayout(spacing: 8) {
                            ForEach(suggestions, id: \.self) { tag in
                                Button { add(tag) } label: {
                                    Text(tag)
                                        .font(.subheadline)
                                        .foregroundStyle(Theme.text)
                                        .padding(.horizontal, 10).padding(.vertical, 5)
                                        .background(Theme.surface1, in: Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                    .listRowBackground(Theme.surface0)
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.base)
            .navigationTitle("Tags")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() }.keyboardShortcut(.defaultAction) }
            .alert("Couldn't save tags", isPresented: .constant(error != nil)) { Button("OK") { error = nil } } message: { Text(error ?? "") }
        }
        .presentationDetents([.medium, .large])
        .onDisappear { Task { await library.syncNow() } }
    }

    private func add(_ raw: String) {
        guard !full, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        // Kept in the field so the user can shorten it.
        guard let tag = MeetingTags.clean(raw) else {
            invalid = "Tags are at most \(MeetingTags.maxLength) characters."
            return
        }
        draft = ""
        if !tags.contains(tag) { save(tags + [tag]) }
    }

    private func save(_ next: [String]) {
        do {
            try library.setTags(next, for: meeting)
            tags = MeetingTags.normalize(next)
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// The generated summary, above the transcript. Only the sections that have content are shown.
struct SummaryCard: View {
    @AppStorage("summaryExpanded") private var expanded = true
    let summary: MeetingSummary

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 14) {
                section("About", summary.about)
                section("Decisions", summary.decisions)
                section("Next steps", summary.nextSteps.map { step in
                    var line = step.who.map { "\($0): \(step.what)" } ?? step.what
                    if let deadline = step.deadline { line += " (\(deadline))" }
                    return line
                })
                section("Open questions", summary.openQuestions)
                Text("Generated by \(summary.model) on \(summary.generatedDate?.formatted(date: .abbreviated, time: .shortened) ?? summary.generatedAt)")
                    .font(.caption)
                    .foregroundStyle(Theme.overlay0)
            }
            .padding(.top, 8)
        } label: {
            Text("Summary").font(.headline).foregroundStyle(Theme.text)
        }
        .tint(Theme.mauve)
        .padding(12)
        .background(Theme.surface0, in: RoundedRectangle(cornerRadius: 10))
    }

    @ViewBuilder private func section(_ title: String, _ items: [String]) -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.subheadline).bold().foregroundStyle(Theme.subtext0)
                ForEach(items.indices, id: \.self) { i in
                    Text("\u{2022} \(items[i])").foregroundStyle(Theme.text).textSelection(.enabled)
                }
            }
        }
    }
}
