# Agent-copy panel redesign

## Intent

The owner opens the menu bar panel mostly to copy a transcript and paste it into an AI agent. Older transcripts are found by sender. Today the panel fails both jobs:

- The call recording card is the tallest block and pushes transcripts below the visible area.
- Only 3 recent transcripts show. The engine sends 10 (`app_state.py`, `LIMIT 10`). Anything older is reachable only through Finder.
- Copy is a small per-row icon that copies bare text with no sender, date or type.

Success: the latest exchange is copied in one click, any older message is reached in two (contact, then message), and what lands in the clipboard tells an agent who said it, when, and whether it was a call or a voice note.

## Goals

- Home screen: "latest on top" card with a prominent Copy for agent button, then a searchable list of people, then a one-line call recording status.
- Contact screen: all of that contact's transcripts, newest first, with multi-select and Copy N.
- Call detail: speaker-labelled lines shown as a conversation.
- Agent-ready clipboard format with a header per message.
- Full history reachable in the app, not just the last 10.

## Non-goals

- No separate window, no global hotkey launcher (possible later add-on).
- No full-text search of transcript bodies; search filters contact names only.
- No change to transcription, summaries, Telegram delivery or call capture behaviour.
- No change to setup, pairing, model download or settings screens beyond moving entry points.

## Anti-goals

- The call recording UI must never again push transcripts out of view.
- The panel must not get slower to open or poll: no reading every transcript file on each status poll.
- Copy must never silently copy a summary when the owner expects the original. Copy for agent copies the original transcript text.

## Constraints

- SwiftUI menu bar panel (`NativeApp/Sources/TranscriberApp/Views.swift`), about 400 pt wide, macOS 15+.
- Python engine exposes versioned JSON (`app_engine.py`, `app_state.py`, `app_summaries.py`); the app polls `status`. Keep the schema backwards compatible or bump `schemaVersion` with the app.
- Transcripts live as `.txt` files under the output folder; the jobs table in `jobs.sqlite` holds `key`, `message` JSON, `output` path, `completed_at`.
- Voice note messages carry `chat_jid`, `chat_name`, `sender`, `sender_name`, `timestamp`, `media_type`. Call messages carry `source: "call"`, `chat_jid: "local-calls@local"`, `chat_name` (contact name from the WhatsApp call log, or "WhatsApp"), `call_media`, `duration`.
- Titles already use `display_title` (`Name - Call / Video call / Voice note`).

## Approaches considered

- **A. Contact-first menu bar panel (picked).** Everything stays in the panel the owner already uses: latest exchange on top, people list, drill into a contact. Trade-off: narrow width for long calls.
- B. Panel for latest plus a Messages-style History window. More room, but two surfaces and roughly double the work.
- C. Global-hotkey copy launcher. Fastest for "grab one message", but covers only that case; kept as a possible later add-on.

Within A, two home layouts were mocked: "latest on top" (picked) and "people only" (each row with its own quick copy). Owner picked latest on top because the usual case is grabbing what just arrived.

## Design

### Home screen (top to bottom)

1. Header: app icon, "Transcriber", connection dot (green connected, amber reconnecting, grey stopped), gear menu.
2. Latest card: newest completed transcript. Shows contact name, type tag (`Call · 5:44`, `Video call · m:ss`, `Voice note`), time, 2-line snippet, a blue **Copy for agent** button (⌘C while the panel is focused), and when the same contact sent other messages in the 30 minutes before it, a "+ N notes before" link. For a group, N counts messages in the same group chat, from anyone. The link opens that contact's screen with the latest message and those N messages preselected.
3. Search field: filters the people list by name as you type.
4. People list, scrollable: one row per contact, ordered by most recent message. Row: initials avatar (colour derived from the contact key), name, "Call + 3 voice notes · today" style summary of recent activity, relative date, chevron. Clicking opens the contact screen.
5. Call status line, pinned at the bottom: "Auto-record calls · watching" with the toggle, and a small Start recording button whenever nothing is recording. Manual start stays available exactly as today, including when auto-record is off or WhatsApp audio status is unknown; it never depends on detection. While recording, the line grows to show a red dot, timer and Stop & transcribe. After a call is transcribed, it shows "Call transcript saved · Open". Failed or interrupted recordings show as one line ("1 saved recording needs attention ›") that opens the existing recordings list. Warnings use the same line, not a separate block.
6. Gear menu holds Settings, Pause/Resume transcription, Open folder, Quit. The bottom button bar goes away.

Setup-incomplete and empty-inbox states keep their current content in place of the latest card and people list.

### Contact screen

- Header: back chevron, avatar, name, message count.
- List of all that contact's transcripts, newest first: checkbox, type tag with duration when known, time, 2-line snippet. Clicking the row body opens the detail view; clicking the checkbox selects.
- Bottom bar appears when at least one is selected: "N selected", Select all, **Copy N**.
- A single message can also be copied from its detail view.

### Detail view

- Voice notes: existing transcript view (summary, Show original, copy) with Copy for agent as the primary button.
- Calls: lines of the form `[mm:ss] Name: text` render as chat bubbles, "Me" on the right in blue, the contact on the left in grey, with name and timestamp above each bubble. Older call transcripts without labels render as plain text. Saved summaries stay available through a Summary button that toggles the existing summary view, as for voice notes.

### Clipboard format

One block per message, oldest first when several are copied, separated by a blank line. For a group voice note the header names both: `## Julien in Famille · Voice note · Dec 7, 17:02`.

```
## Julien CBD · Call · Dec 7, 17:12 (5:44)
[00:00] Julien CBD: Ça va ?
[00:01] Me: J'entends, ouais, ça va et toi ?

## Julien CBD · Voice note · Dec 7, 17:02
Dernière chose, voir en termes d'IA…
```

Body is the original transcript text without the file's metadata header. Duration is shown when known; voice note duration is optional (see below). After copying, a brief "Copied N messages" confirmation shows in place.

### Grouping people

- Contact key for voice notes: `chat_jid`, resolved through the existing alias handling so a person's phone-number JID and `@lid` JID land in one row (the queue already maps these for individual messages; reuse that identity rather than grouping by raw JID). Group chats appear as one row under their group name.
- Calls: group under the contact's WhatsApp JID. `call_contact` in `app_recordings.py` already finds the matching call event; it must also store the contact JID in the call message (e.g. `contact_jid`). Calls without a match group under a "WhatsApp calls" entry.
- Backfill: a one-off local repair, not shipped with the app. Set `contact_jid` = `33631183148@s.whatsapp.net` on job key `call:4e45317a-e887-41c4-b1dc-8022775a1115` in the owner's `jobs.sqlite`.

### Engine data

- The status snapshot gains a compact people summary built from the jobs table only (no file reads): per contact key, display name, message count, latest timestamp, counts by type for the recent-activity line. The latest card keeps using the first entry of `recent`.
- A new engine command returns one contact's transcripts (id, type, timestamp, duration if known, snippet, path) on demand when the contact screen opens, and a command or request mode returns the clipboard-ready text for a list of ids, so formatting lives in one place.

## Decided by the owner

- Approach A, contact-first menu bar panel.
- Home layout "latest on top".
- Primary job: copy for an agent; older messages are found by sender.

## Calls made in this design (owner can override)

- Default copy is one message; multi-select on the contact screen for several.
- Header line per message in the clipboard; original text, never the summary.
- "+ N notes before" uses a 30-minute window and the same contact.
- Search filters names only.
- Gear menu absorbs Pause, Open folder and Quit.
- ⌘C copies the latest card while the panel is focused and no text is selected.
- Manual Start recording always available in the call status line.
- One row per person across JID forms; group chats as one row; group headers name sender and group.
- Call detail keeps the Summary toggle.

## Left to the builder

- Exact engine command names, JSON field names and schema version handling.
- Panel max height and scrolling behaviour, within the rule that the latest card and call status line stay visible.
- Avatar colour palette, relative date formatting, snippet length.
- Whether voice note durations are available from the wacli store cheaply; show them if so, omit otherwise.
- Accessibility labels and keyboard navigation details beyond ⌘C.
- Test coverage for meaningful logic: people grouping, clipboard formatting, call line parsing.
