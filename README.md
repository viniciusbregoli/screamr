<img src="assets/AppIcon.png" width="96" height="96" alt="screamr icon">

# screamr

Voice dictation and meeting recording for macOS, transcribed by ElevenLabs Scribe. Modeled on Wispr Flow.

## Screenshots

Shown with demo data.

![Home: dictation stats and history](assets/screenshot-home.png)

| Meetings | People |
|---|---|
| ![Meeting transcript with speakers recognized by voice](assets/screenshot-meetings.png) | ![People recognized across meetings](assets/screenshot-people.png) |
| **Dictionary** | **Flow bar** |
| ![Dictionary words and replacements](assets/screenshot-dictionary.png) | ![Flow bar while dictating, and after a word is added to the dictionary](assets/screenshot-flowbar.png) |

## Run

```sh
mkdir -p ~/.config/screamr && printf '%s' "$ELEVEN_LABS_API_KEY" > ~/.config/screamr/api_key && chmod 600 ~/.config/screamr/api_key
./build.sh install   # builds, copies to ~/Applications (Raycast/Spotlight) and launches
```

The key can also come from the `ELEVEN_LABS_API_KEY` environment variable. Requires macOS 14.4+.

First launch asks for **Accessibility** (hotkeys and pasting; relaunch after granting), then **Microphone** and **System Audio Recording** on first use. In System Settings > Keyboard, set "Press Globe key to" to "Do nothing" so Fn doesn't open the emoji picker.

## Shortcuts

| Keys | Action |
|---|---|
| Hold Fn | Dictate, release to paste |
| Double-tap Fn, or Fn+Space | Hands-free dictation, Fn again to finish |
| Esc | Cancel dictation |
| Ctrl+Opt+Cmd+M | Start or stop a meeting recording |
| Ctrl+Opt+Cmd+D | Open the dashboard (or open the app again) |
| Cmd+R | Rename the selected meeting (Meetings section) |
| T | Tag the selected meeting (Meetings section, outside text fields) |

## Dashboard

Home (stats and dictation history), Meetings (transcripts, re-transcribe), People, Dictionary, Snippets and Settings, in Catppuccin Mocha. Inside it: Cmd+1 to Cmd+6 switch sections, Cmd+K opens the command palette, `/` searches history, `?` lists shortcuts, Cmd+N adds an entry, Cmd+Plus / Cmd+Minus / Cmd+0 zoom, Esc closes.

Dictionary words are sent to Scribe as key terms. A replacement also rewrites what Scribe heard, which is how to fix names that sound like common words (Screamer to screamr). Snippets expand a spoken trigger phrase into text. Data lives in `~/Library/Application Support/Screamr/`.

Meetings are saved to `~/Library/Application Support/Screamr/Meetings/<date>/` as `mic.m4a`, `system.m4a` and `transcript.md`. Give a meeting a title with Cmd+R (or "Rename meeting" in the palette); it lives in the folder's `title.txt`, heads the transcript and syncs to the iPhone. An empty title goes back to the date. The mic channel is labeled "You" (or "Room N" when several people share the mic); call audio is diarized into "Speaker N". Use headphones on calls, otherwise the mic also picks up the other side. A meeting can also record the entire screen or one app (Meeting Video in the menu bar, or the picker next to Record meeting; macOS 15+, needs the Screen Recording permission). It is saved as `screen.mp4` with your mic and the sound being recorded: everything the Mac plays for the entire screen, only that app's sound for one app (record the call app itself to hear the other side in the video; `system.m4a` always has it). The video stays on this Mac (it is not synced).

Tag meetings (checkpoint, daily, 1:1, cliente...) from the field under the title: press T to focus it, Return adds the typed tag or the highlighted suggestion (tags already in use, then a few defaults), Backspace in the empty field removes the last one. Tags are lowercased, at most 32 characters and 10 per meeting, and live in the folder's `tags.json`, which syncs to the iPhone. The list shows each meeting's tags and can be filtered by one (the tag menu in the header, or "Filter meetings" in the palette). You can also auto-generate a meeting's title (**Auto-title**) or structured summary (**Summarize**, saved as `summary.json` and published to the sync server if configured) from its transcript using OpenRouter, with the text of the meeting's attached documents (`attachments.md`) sent along as context for the summary: add your OpenRouter API key (stored in `~/.config/screamr/openrouter_api_key`, or `OPENROUTER_API_KEY`) and optional model override in Settings > OpenRouter. When summarized (from OpenRouter or pdi-lab), `summary.json` shows as a collapsible Summary above the transcript: what it was about, decisions, next steps and open questions.

## People

After each meeting, every speaker with at least 3 seconds of speech gets a voice fingerprint, computed on this Mac with [FluidAudio](https://github.com/FluidInference/FluidAudio) (its Core ML models download once on first use). Fingerprints are matched against known people, so the same voice gets the same label in every meeting: "Unknown 3" until you name them in the People section, then their name, in past transcripts too. Unnamed people heard in two or more meetings are flagged as "Appears often". A lone voice on the mic starts out named "You". If one person gets split in two, merge them.

Each meeting folder keeps `mic.words.json` / `system.words.json` (Scribe's word timings) and `speakers.json` (speaker to person), so transcripts are re-rendered locally after renames, without paying Scribe again. Meetings recorded before this feature keep generic labels until re-transcribed.

## iPhone

`ios/` is a meeting recorder for in-person meetings: tap record, lock the phone, tap stop, and the recording is transcribed by Scribe with speakers separated. It shares the Scribe client, transcript rendering and palette with the Mac app, and keeps the same folder layout (`mic.m4a`, `mic.words.json`, `transcript.md`) under Documents/Meetings, which the Files app can browse. The API key goes in the app's Settings and is stored in the Keychain. Rename a meeting from the pencil button on its screen, and edit its tags from the tag button; a meeting's summary from pdi-lab shows above its transcript. Requires iOS 17 and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```sh
ios/run.sh          # booted simulator
ios/run.sh device   # connected iPhone (or DEVICE=<udid>)
```

## Sync

Meetings sync between the Mac and the iPhone through a small server you run yourself (`server/server.mjs`: Node, no dependencies, built-in SQLite). Each meeting is a record listing its files by SHA-256, and the files are uploaded once as blobs. Every file merges against the last synced version: a change on one device is pushed, a change on the other is downloaded, and files only disappear when the meeting is deleted.

- **iPhone recordings** reach the Mac, which recognizes the speakers; their names come back in `names.json`, so the phone shows them too.
- **Mac meetings** reach the iPhone as transcripts. Audio stays on the device that recorded it, plus the server.
- **When:** the Mac syncs on launch, every 5 minutes and after each transcription; the iPhone when opened, after a transcription and on pull-to-refresh.
- **Titles:** `title.txt` syncs like any other file, and the server can set one too (`PUT /meetings/<id>/title` with `{ "title": "..." }`, the same token), which is how pdi-lab renames meetings. `GET /metrics` returns each meeting's `title`.
- **Tags:** `tags.json` (a JSON array of lowercase strings) is edited on the devices and syncs like any other file; the server only stores it.
- **Summaries:** `summary.json` is written only by the server, through `PUT /meetings/<id>/summary` (same token) with `{ "version": 1, "title", "about": [...], "decisions": [...], "next_steps": [{ "who", "what", "deadline" }], "open_questions": [...], "model", "generated_at" }`, at most 64 KB. That is how pdi-lab publishes the summaries it generates. Devices download it and never upload it, and the server keeps its own entry whatever a device posts, so an old copy can't replace a newer one. `GET /metrics` lists the write endpoints in `features` (`title`, `summary`); an unknown meeting gets a 404 with `no such meeting`, unlike the generic `not found` of a server without the route.
- **Settings:** server URL and token, on the Mac in Settings > Sync (stored in `~/.config/screamr/sync.json`, mode 600), on the iPhone in Settings (token in the Keychain).

Deploying, as on munchkin: copy `server/server.mjs` to `~/services/screamr-sync/app/`, put `SCREAMR_SYNC_TOKEN=$(openssl rand -hex 32)` in `~/services/screamr-sync/.env`, run it as a read-only `node:26-alpine` container with `./screamr-sync/data` mounted at `/data`, and expose it to the tailnet only with `tailscale serve --bg --https=8796 http://127.0.0.1:8796`.

Backups: the data folder sits under `~/services`, which the nightly restic job already sends to B2. Restore `data/snapshot/sync.db` (a consistent copy refreshed hourly) as `data/sync.db`, plus `data/blobs/`. Devices notice the server is behind them and push back anything newer than the backup.

## MCP Server

`screamr-mcp` is a local stdio MCP server that reads screamr's on-disk data (`~/Library/Application Support/Screamr`) so coding agents on this Mac can query meetings, transcripts, summaries, people, dictation history, dictionary entries and snippets. `./build.sh install` bundles it at `~/Applications/Screamr.app/Contents/MacOS/screamr-mcp` alongside the app (or build it standalone with `swift build -c release --product screamr-mcp`).

Read-only tools (enabled by default):

- `list_meetings`: list meetings newest first (date, title, speakers, tags, summary/video availability), filtered by `tag`, `speaker`, `from`/`to` date, or `query`.
- `get_meeting`: fetch one meeting by `id` with its transcript as `[HH:MM:SS] Speaker: text` lines (or structured `segments`), `summary`, `tags`, and `meta`. A transcript longer than `max_chars` (default 50000) stops at a segment boundary and returns `next_offset` to pass back as `offset`, so results stay under Claude Code's MCP output limit.
- `search_transcripts`: search across transcripts with surrounding context lines, filtered by `tag`, `speaker`, or date range.
- `list_people`: list recognized people with display name, meeting counts, meeting IDs, last seen date, and sample quote (voice embeddings are omitted).
- `list_dictations`: list or search Fn dictation history by `query`, target `app`, or date range.
- `get_dictionary_and_snippets`: read custom dictionary terms/replacements and spoken text-expansion snippets.

Write tools are disabled by default. Pass `--allow-writes` to also expose `update_meeting_tags` and `rename_meeting`, which write through `MeetingTags.write` and `MeetingTitle.write` + `MeetingTitle.retitle` so changes stay consistent with the app and iOS sync. Use `--data-dir <path>` (or `SCREAMR_DATA_DIR`) to point at another data directory.

### Register with Claude Code

```sh
claude mcp add --scope user screamr -- ~/Applications/Screamr.app/Contents/MacOS/screamr-mcp
```

Pass `--allow-writes` after the binary path if you want agents to tag or rename meetings.

### Register with Codex

```sh
codex mcp add screamr -- ~/Applications/Screamr.app/Contents/MacOS/screamr-mcp
```

Or add it directly to `~/.codex/config.toml`:

```toml
[mcp_servers.screamr]
command = "/Users/<you>/Applications/Screamr.app/Contents/MacOS/screamr-mcp"
# args = ["--allow-writes"]
```

## Test

```sh
swift test
node --test server/
```
