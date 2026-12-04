import AppKit
import ApplicationServices
import ScreamrCore

final class App: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let fn = FnKey()
    private let recorder = Recorder()
    private let flowBar = FlowBar()
    private let corrections = CorrectionWatcher()
    private let store = Store.shared
    private let dashboard = DashboardWindow()
    private var ptt = PushToTalk()
    private var recording = false
    private var targetApp: String?
    private var stateItem = NSMenuItem(title: "Hold Fn to dictate", action: nil, keyEquivalent: "")
    private lazy var meetingItem = item("Start Meeting Recording", #selector(toggleMeeting), "m", [.control, .option, .command])
    private lazy var videoItem: NSMenuItem = {
        let item = NSMenuItem(title: "Meeting Video", action: nil, keyEquivalent: "")
        let submenu = NSMenu(title: "Meeting Video")
        submenu.delegate = self
        item.submenu = submenu
        return item
    }()
    private var meeting: Meeting?
    /// The latest screen.mp4 finalization, which Quit waits for so the file isn't left unreadable.
    private var videoStop: Task<Void, Never>?
    private lazy var syncEngine = SyncEngine(root: Meeting.root, stateFile: Store.root.appendingPathComponent("sync-state.json"))
    private var syncing = false
    private var transcribingDir: String?

    func applicationDidFinishLaunching(_ note: Notification) {
        let menu = NSMenu()
        menu.addItem(stateItem)
        menu.addItem(.separator())
        menu.addItem(item("Open Dashboard", #selector(openDashboard), "d", [.control, .option, .command]))
        menu.addItem(meetingItem)
        menu.addItem(videoItem)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit Screamr", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        status.menu = menu
        setIcon("trayIdleTemplate")
        NSApp.mainMenu = mainMenu()
        flowBar.level = { [recorder] in recorder.level }
        syncNow()
        Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { [weak self] _ in self?.syncNow() }

        // Fn still gets set up without a key, so it works as soon as one is saved in Settings.
        if Store.apiKey() == nil {
            fail("No API key: add it in Dashboard > Settings")
            openDashboard()
        }
        // Event tap and synthetic Cmd+V both need Accessibility; this shows the system prompt once.
        let trusted = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue(): true] as CFDictionary)
        fn.onEvent = { [weak self] event in self?.handle(event) ?? false }
        if !trusted || !fn.start() {
            fail("Grant Accessibility in System Settings, then relaunch")
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // Quitting mid-meeting closes its files, so the audio can still be transcribed from the dashboard.
        if let current = meeting {
            _ = current.stop()
            meeting = nil
            queueVideoStop(current)
        }
        guard let pending = videoStop else { return .terminateNow }
        var replied = false
        let reply = { if !replied { replied = true; sender.reply(toApplicationShouldTerminate: true) } }
        Task { @MainActor in
            await pending.value
            reply()
        }
        // Quit must not hang on a capture that never finishes stopping.
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { reply() }
        return .terminateLater
    }

    /// Stops this meeting's capture right away; only waiting is chained, so Quit covers every pending stop.
    private func queueVideoStop(_ m: Meeting) {
        guard m.video != .none else { return }
        let stop = Task { await m.stopVideo() }
        let previous = videoStop
        videoStop = Task {
            await previous?.value
            await stop.value
            // The dashboard shows the play button only once screen.mp4 is written.
            await MainActor.run { store.refreshMeetings() }
        }
    }

    // Clicking the Dock icon while the dashboard is closed reopens it.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows { openDashboard() }
        return true
    }

    private func handle(_ event: FnKey.Event) -> Bool {
        let now = ProcessInfo.processInfo.systemUptime
        switch event {
        case .fnDown: perform(ptt.fnDown(at: now))
        case .fnUp:
            perform(ptt.fnUp(at: now))
            DispatchQueue.main.asyncAfter(deadline: .now() + PushToTalk.tapWindow) { [weak self] in
                guard let self else { return }
                self.perform(self.ptt.tick(at: ProcessInfo.processInfo.systemUptime))
            }
        case .space:
            guard ptt.space() else { return false }
            perform(.lock)
            return true
        case .escape:
            guard ptt.escape() else { return false }
            perform(.cancel)
            return true
        case .meetingToggle:
            toggleMeeting()
            return true
        case .dashboard:
            openDashboard()
            return true
        }
        return false
    }

    private func perform(_ action: PushToTalk.Action) {
        switch action {
        case .none: break
        case .start: begin()
        case .lock:
            NSSound(named: "Morse")?.play()
            flowBar.show(.locked)
            stateItem.title = "Hands-free: press Fn to finish, Esc to cancel"
        case .finish: finish()
        case .cancel:
            guard recording else { return }
            recording = false
            _ = recorder.stop()
            NSSound(named: "Basso")?.play()
            idle()
        }
    }

    private func begin() {
        guard !recording else { return }
        corrections.stop()
        do {
            try recorder.start()
            recording = true
            targetApp = NSWorkspace.shared.frontmostApplication?.localizedName
            NSSound(named: "Tink")?.play()
            flowBar.show(.listening)
            setIcon("trayListeningTemplate")
            stateItem.title = "Listening..."
        } catch {
            fail("Mic error: \(error.localizedDescription)")
        }
    }

    private func finish() {
        guard recording else { return }
        recording = false
        let take = recorder.stop()
        NSSound(named: "Pop")?.play()
        // Very short locked takes are accidental; don't bill a transcription for them.
        guard take.seconds > 0.3, let key = Store.apiKey() else { return idle() }
        setIcon("ellipsis")
        flowBar.show(.transcribing)
        stateItem.title = "Transcribing..."
        let app = targetApp
        Task { @MainActor in
            do {
                let raw = try await Scribe.transcribe(wav: take.wav, apiKey: key, keyterms: store.keyterms)
                let text = store.postProcess(raw)
                if !text.isEmpty {
                    Paster.insert(text.hasSuffix("\n") ? text : text + " ")
                    store.history.insert(Dictation(date: Date(), text: text, app: app, seconds: take.seconds), at: 0)
                    if UserDefaults.standard.object(forKey: CorrectionWatcher.enabledKey) as? Bool ?? true {
                        corrections.watch(dictated: text) { wrong, right in self.learn(wrong, right) }
                    }
                }
                idle()
            } catch {
                fail(error.localizedDescription)
            }
        }
    }

    /// A word fixed by hand right after dictating becomes a dictionary entry, so Scribe gets it next time.
    private func learn(_ wrong: String, _ right: String) {
        guard !store.dictionary.contains(where: { $0.phrase.lowercased() == wrong.lowercased() }) else { return }
        store.dictionary.append(DictionaryEntry(phrase: wrong, replacement: right))
        flowBar.flash("Added to dictionary", "\(wrong) \u{2192} \(right)")
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === videoItem.submenu else { return }
        menu.removeAllItems()
        let current = store.meetingVideo
        func add(_ title: String, _ video: MeetingVideo, icon: NSImage? = nil) {
            // No action while recording, which greys the item out: the source can't change mid-meeting.
            let item = NSMenuItem(title: title, action: meeting == nil ? #selector(pickVideo(_:)) : nil, keyEquivalent: "")
            item.target = self
            item.representedObject = video.stored
            item.image = icon
            item.state = video == current ? .on : .off
            menu.addItem(item)
        }
        add("Audio Only", .none)
        guard #available(macOS 15, *) else { return }
        add("Entire Screen", .screen)
        menu.addItem(.separator())
        var listed = Set<String>()
        for (video, icon) in MeetingVideo.running() {
            if case .app(let id, _) = video { listed.insert(id) }
            add(video.label, video, icon: icon)
        }
        // A chosen app that isn't open stays visible, so the menu shows what the next meeting will record.
        if case .app(let id, let name) = current, !listed.contains(id) { add("\(name) (not running)", current) }
    }

    @objc private func pickVideo(_ sender: NSMenuItem) {
        store.chooseVideo(MeetingVideo(sender.representedObject as? String ?? ""))
    }

    @objc private func toggleMeeting() {
        guard let current = meeting else {
            guard !store.transcribingMeeting else { return }
            do {
                // Audio keeps recording, so a screen failure is a notice, not a failed meeting.
                weak var this: Meeting?
                let started = try Meeting(video: store.meetingVideo) { [weak self] err in
                    NSLog("screamr: screen not recorded, %@", err)
                    DispatchQueue.main.async {
                        // A late failure from an earlier meeting would read as this one's video failing.
                        guard let self, self.meeting == nil || self.meeting === this else { return }
                        self.flowBar.flash("Screen not recorded", err)
                    }
                }
                this = started
                meeting = started
                store.meetingActive = true
                meetingItem.title = "Stop Meeting Recording"
                NSSound(named: "Hero")?.play()
                if let err = started.systemError { NSLog("screamr: recording mic only, %@", err) }
            } catch {
                fail("Meeting error: \(error.localizedDescription)")
            }
            return
        }
        let hasSystem = current.stop()
        meeting = nil
        store.meetingActive = false
        queueVideoStop(current)
        NSSound(named: "Bottle")?.play()
        transcribe(MeetingInfo(dir: current.dir, title: current.title), includeSystem: hasSystem, openWhenDone: true)
    }

    /// Picks an audio file from a voice recorder and transcribes it as a new meeting.
    private func importRecording() {
        // A transcription takes over the meeting menu item, which a running recording needs to stop.
        guard meeting == nil, !store.transcribingMeeting else { return fail("Finish the current meeting first") }
        guard Store.apiKey() != nil else { return fail("No API key") }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio]
        panel.message = "Choose a recording to transcribe as a meeting"
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let source = panel.url else { return }
        // Held through the conversion too, so no meeting or second import starts before transcription takes over.
        store.transcribingMeeting = true
        Task { @MainActor in
            do {
                let m = try await Meeting.importRecording(source)
                transcribe(m, includeSystem: false, openWhenDone: false)
            } catch {
                store.transcribingMeeting = false
                fail("Import failed: \(error.localizedDescription)")
            }
        }
    }

    private func transcribe(_ m: MeetingInfo, includeSystem: Bool, openWhenDone: Bool) {
        guard let key = Store.apiKey() else {
            store.transcribingMeeting = false // an import may hold it while converting
            return fail("No API key")
        }
        store.transcribingMeeting = true
        transcribingDir = m.dir.lastPathComponent
        meetingItem.title = "Transcribing Meeting..."
        meetingItem.isEnabled = false
        store.refreshMeetings()
        Task { @MainActor in
            defer {
                store.transcribingMeeting = false
                transcribingDir = nil
                syncNow()
                store.refreshMeetings()
                meetingItem.title = "Start Meeting Recording"
                meetingItem.isEnabled = true
            }
            do {
                let url = try await Meeting.transcribe(dir: m.dir, title: m.title, includeSystem: includeSystem, apiKey: key, store: store)
                if openWhenDone { NSWorkspace.shared.open(url) }
            } catch {
                // Audio stays on disk, so a failed transcription loses nothing; retry from the dashboard.
                fail("Meeting transcription failed: \(error.localizedDescription)")
            }
        }
    }

    @objc private func openDashboard() {
        dashboard.show(store: store, actions: DashboardActions(
            toggleMeeting: { [weak self] in self?.toggleMeeting() },
            importRecording: { [weak self] in self?.importRecording() },
            retranscribe: { [weak self] m in
                let system = m.dir.appendingPathComponent("system.m4a")
                self?.transcribe(m, includeSystem: FileManager.default.fileExists(atPath: system.path), openWhenDone: false)
            },
            syncNow: { [weak self] in self?.syncNow() },
            publishSummary: { [weak self] m, summary in self?.publishSummary(m, summary) },
            meetingDeleted: { [weak self] m in
                guard let self else { return }
                Task { @MainActor in
                    await self.syncEngine.markDeleted(m.dir.lastPathComponent)
                    self.syncNow()
                }
            }
        ))
    }

    /// Pushes local meetings and pulls the iPhone's. Pulled transcripts get speakers recognized here,
    /// and a second pass sends their labels back.
    private func syncNow() {
        guard !syncing, let config = Store.syncConfig() else { return }
        syncing = true
        store.syncStatus = "Syncing..."
        let skip = Set([meeting?.dir.lastPathComponent, transcribingDir].compactMap { $0 })
        Task { @MainActor in
            defer { syncing = false }
            do {
                var recognized = false
                for (dir, files) in try await syncEngine.run(config, skip: skip) {
                    if files.contains(where: { $0.hasSuffix(".words.json") }) {
                        await Meeting.identifySpeakers(dir: dir, store: store)
                        recognized = true
                    } else if !files.contains(MeetingTitle.file) {
                        continue
                    }
                    // A renamed meeting only needs its transcript heading rewritten.
                    _ = try? Meeting.render(dir: dir, title: "Meeting \(dir.lastPathComponent)", store: store)
                }
                if recognized { _ = try await syncEngine.run(config, skip: skip) }
                store.refreshMeetings()
                store.syncStatus = "Synced at \(Date().formatted(date: .omitted, time: .shortened))"
            } catch {
                store.syncStatus = "Sync failed: \(error.localizedDescription)"
            }
        }
    }

    /// Publishes a locally generated summary via `PUT /meetings/<id>/summary` so the sync server owns it
    /// and distributes it to the iPhone instead of overwriting it on the next sync.
    private func publishSummary(_ m: MeetingInfo, _ summary: MeetingSummary) {
        guard let config = Store.syncConfig() else { return }
        let id = m.dir.lastPathComponent
        Task { @MainActor in
            do {
                let data = try summary.encoded()
                guard data.count <= MeetingSummary.maxBytes else {
                    NSLog("screamr: summary for %@ exceeds %d bytes, keeping locally", id, MeetingSummary.maxBytes)
                    return
                }
                if try await syncEngine.publishSummary(data, for: id, config: config) {
                    syncNow()
                    return
                }
                guard !syncing else { return }
                syncing = true
                defer { syncing = false }
                let skip = Set([meeting?.dir.lastPathComponent, transcribingDir].compactMap { $0 })
                _ = try await syncEngine.run(config, skip: skip)
                if try await syncEngine.publishSummary(data, for: id, config: config) {
                    _ = try await syncEngine.run(config, skip: skip)
                }
                store.refreshMeetings()
                store.syncStatus = "Synced at \(Date().formatted(date: .omitted, time: .shortened))"
            } catch {
                NSLog("screamr: publishing summary failed, %@", error.localizedDescription)
                store.syncStatus = "Sync failed: \(error.localizedDescription)"
            }
        }
    }

    /// The dashboard puts screamr in the Dock, so it needs a real menu bar: without an Edit menu,
    /// Cmd+C/V/A don't work in its text fields.
    private func mainMenu() -> NSMenu {
        let main = NSMenu()
        func sub(_ title: String, _ items: [NSMenuItem]) {
            let menu = NSMenu(title: title)
            items.forEach(menu.addItem)
            let holder = NSMenuItem()
            holder.submenu = menu
            main.addItem(holder)
        }
        sub("screamr", [NSMenuItem(title: "Quit screamr", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")])
        sub("Edit", [
            NSMenuItem(title: "Undo", action: Selector(("undo:")), keyEquivalent: "z"),
            NSMenuItem(title: "Redo", action: Selector(("redo:")), keyEquivalent: "Z"),
            .separator(),
            NSMenuItem(title: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x"),
            NSMenuItem(title: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c"),
            NSMenuItem(title: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v"),
            NSMenuItem(title: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a"),
        ])
        sub("Window", [
            NSMenuItem(title: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w"),
            NSMenuItem(title: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m"),
        ])
        return main
    }

    private func item(_ title: String, _ action: Selector, _ key: String, _ mods: NSEvent.ModifierFlags) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = mods
        item.target = self
        return item
    }

    private func idle() {
        flowBar.hide()
        setIcon("trayIdleTemplate")
        stateItem.title = "Hold Fn to dictate"
    }

    private func fail(_ message: String) {
        NSLog("screamr: %@", message)
        flowBar.hide()
        setIcon("mic.slash")
        stateItem.title = message
    }

    /// Takes a tray asset bundled by build.sh (the "Template" suffix makes it tint with the menu bar) or an SF Symbol.
    private func setIcon(_ name: String) {
        let image = NSImage(named: name) ?? NSImage(systemSymbolName: name, accessibilityDescription: nil)
        image?.accessibilityDescription = "Screamr"
        status.button?.image = image
    }
}

let app = NSApplication.shared
let delegate = App()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
