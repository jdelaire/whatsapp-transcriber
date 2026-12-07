# Agent-copy Panel Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Replace the inbox panel with a contact-first panel: latest message on top with one-click Copy for agent, a searchable people list, a contact screen with multi-select copy, and call transcripts shown as a conversation.

**Architecture:** The Python engine gains `app_history.py`, which groups completed jobs into people, lists one contact's messages, and formats agent-ready clipboard text. `status` carries a compact people summary built from `jobs.sqlite` only; two new on-demand commands serve the contact screen and copy. The SwiftUI app gets new focused view files and routes; the call card shrinks to a bottom status line.

**Tech Stack:** Python 3 stdlib (sqlite3, json), SwiftUI on macOS 15+, Swift Testing, unittest.

**Spec:** `docs/superpowers/specs/2026-12-07-agent-copy-panel-design.md`

## Global Constraints

- macOS 15 deployment target; panel about 400 pt wide.
- `status` must not read transcript files beyond what it does today (`recent` keeps its existing 10-row, 64 KB reads). People summary comes from the jobs table and the lid map only.
- Copy for agent copies the original transcript body (metadata header stripped via `transcript_body`), never the summary, and never truncated.
- Clipboard block header: `## <Name> · <Type> · <Mon d, HH:mm>` plus ` (<m:ss>)` when duration is known. Group voice note: `## <Sender> in <Group> · Voice note · …`. Blocks oldest first, separated by one blank line.
- Type labels exactly: `Call`, `Video call`, `Voice note`.
- "+ N notes before": same contact key, completed within the 30 minutes before the latest message.
- Voice note durations are not available cheaply (no duration column in the wacli `messages` table); omit them. Calls use `message["duration"]`.
- Manual Start recording stays available whenever nothing is recording, independent of auto-record and detection.
- No code comments. Test only meaningful logic.
- Ordering: "latest" and all newest-first lists sort by message `timestamp` (when it was sent), not by insertion `rowid` or `completed_at`. "+ N notes before" also uses message timestamps, across the contact's full history.
- Swift decodes engine JSON with `.convertFromSnakeCase`; any field whose snake form doesn't round-trip (e.g. `before_ids` → `beforeIDs`) gets an explicit `CodingKey`, and tests decode with the production decoder.
- Contact identity: `contact_jid`, then current `chat_jid` (`Queue.move` updates it; `output_chat_jid` is only for file names), then lid-map resolution. Unmatched calls group under the name `WhatsApp calls`.
- Recording controls are panel-level: the compact recording line (timer + Stop & transcribe) shows on every route while recording. Manual Start uses `calls.canStart`. The idle line shows `calls.automaticStatus` text as is.
- Poll budget: `status` runs about every 3 s while the panel is open. People, `before_ids` and `recent` come from one pass over job metadata; the lid map loads only if some key ends in `@lid`, with a 1 s SQLite timeout. History snippets read at most the first 4 KB of each file. Only copy and detail read whole files.
- Build/test commands reuse one scratch path: `swift test --package-path NativeApp --build-system native -j 4 --scratch-path "$SCRATCH/spm"`; Python: `python3 -m unittest discover -s tests`.

## Review Focus

1. Same person saved under two names (real data: "Julien CBD" and "conscience cbd Julien" share `33631183148@s.whatsapp.net`) → one row showing the most recent name. Test in Task 2.
2. A selected message whose transcript file was deleted → copy the others; that block body reads `[Transcript unavailable]`. Test in Task 3.
3. A 59-minute call copied → full text, no 64 KB cut. Test in Task 3.
4. Contact name containing `: ` (e.g. `Dr: Smith`) or an old unlabeled call transcript → parser keeps the first `: ` after the speaker name it expects, or falls back to plain text. Test in Task 4.
5. `@lid` JID with no lid-map entry or no readable `session.db` → falls back to the raw JID; panel still loads. Test in Task 1.

---

### Task 1: Contact identity and call contact JID

**Files:**
- Create: `app_history.py`
- Modify: `app_recordings.py` (`call_contact`, message construction in `process_recording`)
- Test: `tests/test_history.py`, `tests/test_recordings.py`

**Interfaces:**
- Produces: `load_lid_map(store: str | Path) -> dict[str, str]` (lid user part → phone user part; `{}` on any error), `contact_key(message: dict, lid_map: dict) -> str` (`"local-calls@local"` for unmatched calls, displayed as `WhatsApp calls`), `message_kind(message: dict) -> str` returning `"call" | "video_call" | "voice_note"`, `kind_label(kind: str) -> str`. Call messages gain `contact_jid`.

- [ ] **Step 1: Write failing tests** in `tests/test_history.py`:
  - `test_contact_key_resolves_lid_to_phone_jid`: `contact_key({"chat_jid": "194321617838287@lid"}, {"194321617838287": "33627211597"}) == "33627211597@s.whatsapp.net"`.
  - `test_contact_key_falls_back_to_raw_jid_without_mapping`: unmapped `@lid` returns the raw JID; `load_lid_map("/nonexistent") == {}`.
  - `test_contact_key_prefers_contact_then_current_chat_jid`: message with both `chat_jid` (new) and `output_chat_jid` (old) uses `chat_jid`; call message with `contact_jid` uses it; call without returns `"local-calls@local"`.
  - `test_message_kind`: `{"source": "call", "call_media": "video"}` → `"video_call"`; `{"source": "call"}` → `"call"`; voice note → `"voice_note"`; `kind_label("video_call") == "Video call"`.
  In `tests/test_recordings.py` update `test_call_uses_nearest_whatsapp_call_event_for_name_and_title`: `call_contact(...)` now equals `{"name": "Julien CBD", "media": "video", "jid": "2@s.whatsapp.net"}`, and the stored message has `contact_jid == "2@s.whatsapp.net"`.
- [ ] **Step 2: Run** `python3 -m unittest tests.test_history tests.test_recordings` from `tests/` discovery (`python3 -m unittest discover -s tests -p 'test_history.py'`). Expected: FAIL, module missing.
- [ ] **Step 3: Implement** in `app_history.py`. `load_lid_map` opens `<store>/session.db` read-only (`file:…?mode=ro`, uri) and reads `whatsmeow_lid_map`. `contact_key` priority: `contact_jid`, `output_chat_jid`, `chat_jid`; if it ends with `@lid`, map the user part. `call_contact` returns `{"name", "media", "jid"}` (jid = the matched row's `chat_jid`); `process_recording` stores it as `contact_jid` when present.
- [ ] **Step 4: Run** the full Python suite. Expected: PASS.
- [ ] **Step 5: One-off local repair** (not shipped): `sqlite3 ~/Library/Application\ Support/WhatsAppTranscriber/jobs.sqlite "UPDATE jobs SET message=json_set(message,'$.contact_jid','33631183148@s.whatsapp.net') WHERE key='call:4e45317a-e887-41c4-b1dc-8022775a1115'"`.
- [ ] **Step 6: Commit** `app_history.py app_recordings.py tests/` — "Group transcripts by contact identity".

### Task 2: People summary and enriched recent list in `status`

**Files:**
- Modify: `app_history.py`, `app_state.py` (`snapshot`)
- Test: `tests/test_history.py`, `tests/test_app_engine.py`

**Interfaces:**
- Consumes: Task 1 functions.
- Produces: `people(db: sqlite3.Connection, lid_map: dict) -> list[dict]` with keys `key, name, count, calls, notes, latest` (ISO timestamp), ordered by `latest` desc. Snapshot gains `"people": [...]`. Each `recent` entry gains `contact_key`, `kind`, `duration` (float or null), `before_ids` (ids of same-contact completed jobs whose message timestamp is within the 30 minutes before it, newest first). `recent` is ordered by message timestamp desc.

- [ ] **Step 1: Write failing tests:**
  - `test_people_merges_names_and_counts_by_type`: three jobs for `33631183148@s.whatsapp.net` (names "conscience cbd Julien" older, "Julien CBD" newer) plus one call with that `contact_jid` → one entry `{"name": "Julien CBD", "count": 4, "calls": 1, "notes": 3}`; second contact ordered after.
  - `test_people_names_group_rows_by_group`: a group voice note (`chat_jid` ending `@g.us`, `chat_name` "Famille") → entry name "Famille".
  - `test_snapshot_recent_includes_kind_and_notes_before`: in `test_app_engine.py`, latest note at 17:02 with same-contact notes at 17:01 and 16:20 → `before_ids` equals `[id_of_17_01]`; `kind == "voice_note"`.
  - `test_recent_orders_by_message_time_not_completion`: a 16:00 note completed after a 17:00 note → `recent[0]` is the 17:00 note.
- [ ] **Step 2: Run** them. Expected: FAIL.
- [ ] **Step 3: Implement** `people`, `before_ids` and the `recent` ordering from one pass over `SELECT key,message,output FROM jobs WHERE state='complete'` (replacing the current `ORDER BY rowid DESC LIMIT 10` query; still read files only for the top 10); name = `display name` of the newest message for that key (calls: `chat_name`; voice notes: `chat_name or sender_name or key user part`). In `snapshot`, load the lid map once from `config["store"]`, add `people`, and enrich `recent`.
- [ ] **Step 4: Run** the full Python suite, including the existing no-write snapshot tests. Expected: PASS.
- [ ] **Step 5: Commit** — "Add people summary to engine status".

### Task 3: `contact-history` and `agent-copy` engine commands

**Files:**
- Modify: `app_history.py`, `app_engine.py` (argparse choices and dispatch)
- Test: `tests/test_history.py`

**Interfaces:**
- Produces: `contact_messages(db, output_root: Path, key: str, lid_map: dict) -> list[dict]` with `id, kind, timestamp, duration, snippet, path` (snippet: first 200 chars of the body from at most a 4 KB read, whitespace collapsed), newest first by message timestamp. `agent_text(db, output_root: Path, ids: list[str]) -> tuple[str, int]` (text, number of blocks). Ids resolve through the queue `aliases` table the same way the `transcript` command does. Engine commands read JSON from stdin: `contact-history` `{"key": str}` → `{"messages": [...]}`; `agent-copy` `{"ids": [str]}` → `{"text": str, "count": int}`. `transcript` additionally returns `kind` and `contact_name`.

- [ ] **Step 1: Write failing tests:**
  - `test_agent_text_formats_blocks_oldest_first`: a call (`duration` 344.0, name "Julien CBD", 2026-12-07T10:12:52Z) and a voice note at 10:02:12Z, ids passed newest first → text equals
    ```
    ## Julien CBD · Voice note · Dec 7, 10:02
    <note body>

    ## Julien CBD · Call · Dec 7, 10:12 (5:44)
    <call body>
    ```
    Times format in the local time zone; the test sets `TZ=UTC` via `time.tzset()`.
  - `test_agent_text_group_header_names_sender_and_group`: header starts `## Julien in Famille · Voice note`.
  - `test_agent_text_marks_missing_file_and_keeps_full_long_body`: one missing file → body `[Transcript unavailable]`; one 200 KB body copied whole.
  - `test_contact_messages_lists_only_that_contact_newest_first`.
  - `test_agent_text_resolves_aliased_ids_and_counts_blocks`: an aliased id copies its target; an unknown id is skipped and the count reflects only real blocks.
  - `test_transcript_detail_includes_kind_and_contact_name`.
- [ ] **Step 2: Run.** Expected: FAIL.
- [ ] **Step 3: Implement.** Bodies via `transcript_body` on full file reads, path must resolve under `output_root` (same check as `app_state`). Unknown ids are skipped. Dispatch in `app_engine.py` follows the `transcript` command pattern (read config, open `jobs.sqlite` read-only).
- [ ] **Step 4: Run** the full Python suite. Expected: PASS.
- [ ] **Step 5: Commit** — "Add contact history and agent copy commands".

### Task 4: Swift models, client calls and call-line parser

**Files:**
- Modify: `NativeApp/Sources/TranscriberCore/Models.swift`, `NativeApp/Sources/TranscriberCore/EngineClient.swift`
- Create: `NativeApp/Sources/TranscriberCore/CallLines.swift`
- Test: `NativeApp/Tests/TranscriberCoreTests/HistoryTests.swift`

**Interfaces:**
- Produces: `TranscriptDetail` gains `kind: String?` and `contactName: String?` (decodeIfPresent). `public struct Person: Codable, Identifiable, Sendable, Equatable { key, name, count, calls, notes, latest }` (`id = key`); `Transcript` gains optional `contactKey: String?`, `kind: String?`, `duration: Double?`, `beforeIDs: [String]` (default `[]`, explicit `CodingKey` `beforeIds` so it survives `.convertFromSnakeCase`, decoded with `decodeIfPresent`); `EngineSnapshot.people: [Person]` (default `[]`); `public struct ContactMessage: Codable, Identifiable, Sendable, Equatable { id, kind, timestamp, duration: Double?, snippet }`; `EngineClient.contactHistory(key: String) async throws -> [ContactMessage]`; `EngineClient.agentText(ids: [String]) async throws -> AgentCopy` where `public struct AgentCopy: Decodable, Sendable { text: String; count: Int }`; `public struct CallLine: Equatable, Sendable { time: String, speaker: String, text: String, isMe: Bool }`; `public func parseCallLines(_ text: String, contact: String) -> [CallLine]?`.

- [ ] **Step 1: Write failing tests:**
  - `snapshotDecodesPeopleAndOlderPayloads`: snake_case JSON with `people` and `before_ids`, decoded with the same decoder configuration `EngineClient` uses, fills `people` and `beforeIDs`; JSON without them still decodes with defaults.
  - `parsesLabelledCallLines`: `"[00:00] Julien CBD: Ça va ?\n[00:01] Me: Oui"` → two lines, second `isMe == true`.
  - `speakerWithColonUsesKnownContactName`: contact `"Dr: Smith"`, line `"[00:03] Dr: Smith: Bonjour: oui"` → speaker `"Dr: Smith"`, text `"Bonjour: oui"`.
  - `unlabelledTranscriptReturnsNil`: plain text → `nil`.
- [ ] **Step 2: Run** swift test. Expected: FAIL.
- [ ] **Step 3: Implement.** Parser: each non-empty line must match `^\[(\d{2}:\d{2})\] (.+)$`; speaker is `Me` or `contact` when the remainder starts with `"Me: "` / `"<contact>: "`, otherwise split at the first `": "`; any non-matching line → `nil`. Client methods follow the `transcript(id:)` request pattern with JSON payloads.
- [ ] **Step 4: Run** swift test. Expected: PASS.
- [ ] **Step 5: Commit** — "Add people, contact history and call line models".

### Task 5: App model routes, copy for agent, gear menu

**Files:**
- Modify: `NativeApp/Sources/TranscriberApp/AppModel.swift`, `NativeApp/Sources/TranscriberApp/Views.swift` (`PanelHeader`, `PanelView` route switch)

**Interfaces:**
- Consumes: Task 4 client methods.
- Produces: `PanelRoute.contact(key: String, selected: Set<String>)` and `PanelRoute.recordings` (saved recordings list, the existing pending list from `CallRecordingView`); the `PanelView` switch gets both cases in this task, `.contact` temporarily showing a placeholder until Task 7; `AppModel.openContact(key: String, selected: Set<String> = [])`; `AppModel.contactMessages: [ContactMessage]`, `AppModel.contactLoading: Bool`; `AppModel.copyForAgent(ids: [String])`: writes the clipboard only when `count > 0`; sets `notice` to `"Copied 1 message"` / `"Copied N messages"`, or `"Transcript could not be copied."` (clipboard untouched); `notice` shows on home, contact and detail and clears after 2 s; `AppModel.returnRoute` so Back and Done from a detail opened in a contact return to `.contact` with its selection intact; `PanelHeader` gains `menu: Bool` that shows a gear `Menu` with Settings, Pause/Resume transcription, Open folder, Quit Transcriber.

- [ ] **Step 1: Implement** the routes, panel-level recording line (move the `model.calls.isRecording` block in `PanelView` to the compact line from Task 6's `CallStatusLine`), loading (stale responses ignored by key, like `transcriptVisit`), copy via `agentText`, and the gear menu reusing existing `togglePause`/`resume`, `openFolder`, `NSApplication.shared.terminate`.
- [ ] **Step 2: Build** with swift test. Expected: PASS, no new warnings.
- [ ] **Step 3: Commit** — "Add contact route, agent copy and gear menu".

### Task 6: Home screen

**Files:**
- Create: `NativeApp/Sources/TranscriberApp/HomeView.swift` (`HomeView`, `LatestCard`, `PersonRow`, `Avatar`), `NativeApp/Sources/TranscriberApp/CallStatusLine.swift`
- Modify: `NativeApp/Sources/TranscriberApp/Views.swift` (route `.inbox` → `HomeView`; remove `InboxView`, `TranscriptRow`, bottom button bar), `CallRecordingView.swift` (kept only as the recordings list opened from the status line)

**Interfaces:**
- Consumes: `snapshot.recent.first`, `snapshot.people`, Task 5 model API, `CallRecordingController`.

- [ ] **Step 1: Implement** per spec "Home screen": header with connection dot and gear menu; `LatestCard` (name, type tag with `m:ss` for calls, relative time, 2-line snippet, prominent "Copy for agent" with `.keyboardShortcut("c", modifiers: .command)` (only on the home route, where no text is selectable, so standard ⌘C copy of selected text elsewhere is unaffected), "+ N notes before" link → `openContact(key:selected: Set([latest.id] + beforeIDs))`); search `TextField` filtering `people` by case- and diacritic-insensitive name match; scrollable people list (max panel height such that header, latest card and status line stay visible); `Avatar` initials with colour from a stable hash of `key` over a 6-colour palette. `CallStatusLine`: idle "Auto-record calls · watching" + toggle + small Start; recording: red dot, timer, Stop & transcribe; after transcription: "Call transcript saved · Open"; pending recordings: "1 saved recording needs attention ›" opening the recordings list; errors as one orange line. Setup and empty states reuse `EmptyInboxView`.
- [ ] **Step 2: Build.** Expected: PASS.
- [ ] **Step 3: Render** with the preview snapshot (`EngineSnapshot.preview`, extended with two people) and check it against mockup 1.
- [ ] **Step 4: Commit** — "Replace inbox with contact-first home".

### Task 7: Contact screen

**Files:**
- Create: `NativeApp/Sources/TranscriberApp/ContactView.swift`

**Interfaces:**
- Consumes: `PanelRoute.contact`, `AppModel.contactMessages`, `copyForAgent`, `openTranscript`.

- [ ] **Step 1: Implement** header (back, avatar, name, count), rows with checkbox (toggles selection) and body (opens detail), type tag, time, 2-line snippet; bottom bar when selection is non-empty: "N selected", Select all, "Copy N". Preselected ids from the route start checked.
- [ ] **Step 2: Build and render.** Expected: matches mockup 3.
- [ ] **Step 3: Commit** — "Add contact screen with multi-select copy".

### Task 8: Call conversation detail

**Files:**
- Create: `NativeApp/Sources/TranscriberApp/CallConversationView.swift`
- Modify: `Views.swift` (`TranscriptView`: primary button "Copy for agent" calling `copyForAgent(ids: [id])`; back returns to the previous route)

**Interfaces:**
- Consumes: `parseCallLines`, `TranscriptDetail`.

- [ ] **Step 1: Implement**: calls (`detail.kind` is `call`/`video_call`) open on the conversation even when a summary exists; when `parseCallLines(original, contact: detail.contactName)` returns lines, show bubbles (Me right/blue, contact left/grey, `Name · mm:ss` above), otherwise current text. Summary button toggles the existing summary view. Back from a detail opened inside a contact returns to that contact.
- [ ] **Step 2: Build and render.** Expected: matches mockup 4.
- [ ] **Step 3: Commit** — "Show call transcripts as a conversation".

### Task 9: Ship locally

- [ ] **Step 1:** Run both suites. Expected: all pass.
- [ ] **Step 2:** Add `app_history.py` to the source-archive allowlist in `scripts/build_app.py`. Extend the existing preview exporter in `TranscriberApp.swift` with two people, a contact route and a call fixture; export home, contact and call previews as the "after" screenshots, and the previous build's inbox as "before".
- [ ] **Step 3:** `python3 scripts/build_app.py --no-sources --version 1.5.0 --build-number 7 --output-dir "$SCRATCH/app-build"`; quit the app, replace `~/Applications/Transcriber.app` (keep previous as backup), relaunch, confirm `status` lists `people` with Julien CBD first.
- [ ] **Step 4:** Update README (panel section) and commit — "Document agent-copy panel".
