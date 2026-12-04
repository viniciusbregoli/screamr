import Foundation
import Testing
@testable import Screamr

private func all(_: String) -> Bool { true }

@Test func localChangesWinAndRemoteChangesDownload() {
    let base = ["mic.m4a": "a1", "transcript.md": "t1"]
    let local = ["mic.m4a": "a1", "transcript.md": "t1", "mic.words.json": "w1"] // transcribed here
    let remote = ["mic.m4a": "a1", "transcript.md": "t2", "names.json": "n1"] // renamed on the other device
    let r = SyncEngine.merge(base: base, local: local, remote: remote, wants: all)
    #expect(r.merged == ["mic.m4a": "a1", "transcript.md": "t2", "names.json": "n1", "mic.words.json": "w1"])
    #expect(r.download == ["names.json", "transcript.md"])
}

@Test func bothSidesChangedKeepsThisDevicesFile() {
    let r = SyncEngine.merge(base: ["transcript.md": "t1"], local: ["transcript.md": "mine"], remote: ["transcript.md": "theirs"], wants: all)
    #expect(r.merged == ["transcript.md": "mine"])
    #expect(r.download.isEmpty)
}

@Test func unwantedFilesStayListedButAreNeverDownloadedOrDropped() {
    let noAudio: (String) -> Bool = { !$0.hasSuffix(".m4a") }
    let remote = ["mic.m4a": "a1", "mic.words.json": "w1"]
    let first = SyncEngine.merge(base: [:], local: [:], remote: remote, wants: noAudio)
    #expect(first.download == ["mic.words.json"])
    #expect(first.merged == remote)
    // Next run: audio still absent locally, which must not read as a local change.
    let next = SyncEngine.merge(base: first.merged, local: ["mic.words.json": "w1"], remote: first.merged, wants: noAudio)
    #expect(next.merged == remote)
    #expect(next.download.isEmpty)
}

@Test func missingLocalFileIsRestoredFromServer() {
    let r = SyncEngine.merge(base: ["a": "1"], local: [:], remote: ["a": "1"], wants: all)
    #expect(r.download == ["a"])
    #expect(r.merged == ["a": "1"])
}

@Test func retiredAudioWinsOverALocalCopyWhichGetsDeleted() {
    let r = SyncEngine.merge(base: ["mic.m4a": "a1"], local: ["mic.m4a": "a1", "mic.words.json": "w1"],
                             remote: ["mic.m4a": SyncEngine.retired, "mic.words.json": "w1"], wants: all)
    #expect(r.merged["mic.m4a"] == SyncEngine.retired)
    #expect(r.delete == ["mic.m4a"])
    #expect(r.download.isEmpty)
}

@Test func retiredStaysRetiredEvenIfTheServerHasTheFileAgain() {
    // e.g. the server restored from a backup older than the retirement: never download it again.
    let r = SyncEngine.merge(base: ["mic.m4a": SyncEngine.retired], local: [:], remote: ["mic.m4a": "a1"], wants: all)
    #expect(r.merged["mic.m4a"] == SyncEngine.retired)
    #expect(r.download.isEmpty)
    #expect(r.delete.isEmpty)
}

@Test func aDeviceOfflinePastRetentionDeletesItsAudioAndNeverReuploads() {
    // Offline for months: it still has the audio and last saw a hash; the server has since retired it.
    let r = SyncEngine.merge(base: ["system.m4a": "s1"], local: ["system.m4a": "s1"], remote: ["system.m4a": SyncEngine.retired], wants: all)
    #expect(r.delete == ["system.m4a"])
    #expect(r.merged == ["system.m4a": SyncEngine.retired])
    // And after deleting, the next run sees nothing to push or fetch.
    let next = SyncEngine.merge(base: r.merged, local: [:], remote: r.merged, wants: all)
    #expect(next.merged == r.merged && next.download.isEmpty && next.delete.isEmpty)
}

@Test func aTitleSetOnTheServerReachesEveryDeviceIncludingTheIPhone() {
    let noAudio: (String) -> Bool = { !$0.hasSuffix(".m4a") }
    let base = ["mic.m4a": "a1", "title.txt": "old"]
    let remote = ["mic.m4a": "a1", "title.txt": "new"]
    let r = SyncEngine.merge(base: base, local: ["title.txt": "old"], remote: remote, wants: noAudio)
    #expect(r.download == ["title.txt"])
    #expect(r.merged == remote)
}

@Test func aTitleRenamedOnThisDeviceIsPushed() {
    let r = SyncEngine.merge(base: ["title.txt": "old"], local: ["title.txt": "mine"], remote: ["title.txt": "old"], wants: all)
    #expect(r.merged == ["title.txt": "mine"])
    #expect(r.download.isEmpty)
}

@Test func screenRecordingsStayOutOfTheSync() {
    #expect(!SyncEngine.syncs("screen.mp4"))
    #expect(!SyncEngine.syncs(".DS_Store"))
    #expect(SyncEngine.syncs("mic.m4a"))
    // Never in any manifest, so merge leaves the file on disk alone.
    let r = SyncEngine.merge(base: ["mic.m4a": "a1"], local: ["mic.m4a": "a1"], remote: ["mic.m4a": "a1"], wants: all)
    #expect(r.delete.isEmpty && r.download.isEmpty)
    // A server entry for one, from any other writer, must not overwrite this Mac's recording.
    let pushed = SyncEngine.merge(base: [:], local: [:], remote: ["screen.mp4": "v1"], wants: all)
    #expect(pushed.download.isEmpty)
}

@Test func aSummaryFromTheServerIsDownloadedAndNeverPushed() {
    // A newer summary on the server replaces this device's copy, edited here or not.
    let newer = SyncEngine.merge(base: ["summary.json": "s1"], local: ["summary.json": "edited"], remote: ["summary.json": "s2"], wants: all)
    #expect(newer.merged == ["summary.json": "s2"])
    #expect(newer.download == ["summary.json"])
    // A local copy the server doesn't list (a backup restore, a stray file) is never offered to it.
    let stray = SyncEngine.merge(base: [:], local: ["summary.json": "s1", "tags.json": "t1"], remote: [:], wants: all)
    #expect(stray.merged == ["tags.json": "t1"])
    #expect(stray.download.isEmpty)
}

@Test func tagsSyncLikeTitles() {
    let pushed = SyncEngine.merge(base: ["tags.json": "t1"], local: ["tags.json": "t2"], remote: ["tags.json": "t1"], wants: all)
    #expect(pushed.merged == ["tags.json": "t2"])
    let pulled = SyncEngine.merge(base: ["tags.json": "t1"], local: ["tags.json": "t1"], remote: ["tags.json": "t3"], wants: all)
    #expect(pulled.download == ["tags.json"])
}

@Test func anEditTheServerRefusedAsStaleIsPushedAgainNextRun() {
    let theirs = ["title.txt": "t1", "tags.json": "g1"]
    let local = ["title.txt": "t1", "tags.json": "g2"] // tagged here
    let first = SyncEngine.merge(base: theirs, local: local, remote: theirs, wants: all)
    var state = SyncEngine.State()
    state.base["m"] = first.merged
    state.base["other"] = ["a": "1"]
    state.pendingDeletes = ["gone", "kept"]
    SyncEngine.settle(&state, stale: ["m", "kept"], postedFrom: ["m": theirs, "other": [:]])
    #expect(state.base["m"] == theirs)
    #expect(state.base["other"] == ["a": "1"], "landed writes keep their merged base")
    #expect(state.pendingDeletes == ["kept"])
    // Next run the server has a newer record (its summary); the tag edit still wins and is pushed.
    let next = SyncEngine.merge(base: state.base["m"]!, local: local, remote: theirs.merging(["summary.json": "s1"]) { $1 }, wants: all)
    #expect(next.merged == ["title.txt": "t1", "tags.json": "g2", "summary.json": "s1"])
    #expect(next.download == ["summary.json"])
}

@Test func summaryURLPercentEncodesMeetingIDsWithSpaces() {
    let config = SyncEngine.Config(url: URL(string: "https://sync.example.test:8796")!, token: "tok")
    let url = SyncEngine.summaryURL(for: "2026-12-04 10.15.00", config: config)
    #expect(url.absoluteString == "https://sync.example.test:8796/meetings/2026-12-04%2010.15.00/summary")
}
