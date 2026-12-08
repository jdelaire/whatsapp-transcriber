# WhatsApp Transcriber for Mac

A native menu bar app that automatically transcribes incoming WhatsApp voice notes and audio attachments. English and French are detected automatically. Whisper runs on your Mac, with no paid API or remote speech processing.

[Download version 1.5.0, build 8](https://github.com/jdelaire/whatsapp-transcriber/releases/tag/v1.5.0)

Apple Silicon, macOS 15 or later. The app bundles its tools and Python runtime, so Homebrew, Python and Terminal are not required to use it. The app is signed with Developer ID and notarized by Apple.

<img src="docs/images/inbox.png" alt="Transcriber menu with fictional English and French voice notes" width="360">

The screenshot uses sample data.

## Get started

1. Download [Transcriber-1.5.0-arm64.zip](https://github.com/jdelaire/whatsapp-transcriber/releases/download/v1.5.0/Transcriber-1.5.0-arm64.zip), extract it and move `Transcriber.app` to Applications.
2. Open the app, then click the waveform in the menu bar.
3. Download the 488 MB speech model. The app checks its size and SHA-256 before using it.
4. Enter your WhatsApp number with its country code and request a linking code. On your phone, open WhatsApp, Settings, Linked devices, Link a device, Link with phone number. Enter the code shown by Transcriber.
5. Receive a voice note. Open or copy its transcript from the menu, or open the transcript folder.

### Copy for an agent

The menu opens on the latest message, with **Copy** (⌘C). Below it, everyone who sent you voice notes or called you is listed newest first; type in the search field to filter by name. Open a person to see all their messages, tick several and choose **Copy**. Copied text starts each message with a header such as `## Julien · Call · Dec 7, 17:12 (5:41)` so an agent knows who said it, when, and how. It always copies the original transcript, never the summary. When the latest person sent other notes in the 30 minutes before, **+ N notes before** opens them preselected. Calls open as a conversation, with your lines on the right.

Call recording sits on one line at the bottom of the menu: the auto-record switch and **Record**. While a call records, the timer and **Stop & transcribe** stay visible on every screen. Pause, Open transcripts folder and Quit are in the gear menu.

Closing the menu keeps capture running. Pause is saved across launches. Quit stops capture and owned helper processes. Settings includes optional launch at login and notifications. Notification bodies do not contain message text or contact names.

Starting with 1.1.0, Settings includes Sparkle update checks. Automatic checks are enabled by default and can be turned off. Installation always requires confirmation. A download icon in the menu bar indicates an available update. Checks contact GitHub for release metadata and downloads. Users of 1.0.0 need to install a Sparkle-enabled release manually.

Version 1.2.0 adds automatic, on-device summaries through Apple Intelligence. New and existing completed voice notes receive up to three same-language bullets, with one for short notes. New notes take priority over historical backfill. The original transcript is published first and stays intact; summary generation never holds up transcription or notifications. Open a note and choose Show original to read its full text. Copy transcript always copies that original.

Generation requires macOS 26 or later, Apple Intelligence enabled, and its downloaded model ready. There is no cloud fallback or API key. macOS 15 remains supported for transcription and viewing saved summaries. Settings shows availability and backfill progress. Turning Automatic summaries off pauses generation and retains saved summaries; turning it on resumes notes received while paused. Failed notes offer Retry. Long notes are processed in chunks, so a summary can omit details. Use the original when accuracy matters.

### Forward to Telegram

Open **Settings → Telegram → Set up** and enter your BotFather token and the numeric chat ID. For a private chat, open the bot in Telegram and press **Start** first. For a group or channel, add the bot and give it permission to post. If you need the chat ID, look for `message.chat.id` or `channel_post.chat.id` in a corresponding [Telegram bot update](https://core.telegram.org/bots/api#getting-updates).

Transcriber forwards newly completed voice notes while the app is open. It sends the full text first and the on-device summary as a reply when ready. Both show the WhatsApp sender's name when available, or their number or WhatsApp ID. Long messages arrive in parts. If summaries are disabled or unavailable, full transcripts still go through. Delivery retries after connection failures. An interrupted request that Telegram already accepted can occasionally deliver a duplicate.

Use **Manage → Disconnect** to stop forwarding. Changing the chat or bot starts forwarding only newly completed voice notes to the new destination.

An existing installation of the command-line receiver can be migrated without pairing again. The app preserves its model, linked account, queue, starting date and transcripts, and backs up the old startup configuration before taking over.

### Agent access over MCP

Coming in the next release; version 1.5.0 does not include it. AI apps that support MCP, such as Claude Code and Claude Desktop, can read your transcripts through the app's bundled engine. Move Transcriber to Applications first, then open **Settings → Agent access**:

- **Copy command** copies a terminal command that registers the server for all projects in Claude Code, Codex, Gemini CLI or VS Code. Paste it in Terminal.
- **Copy JSON config** copies an `mcpServers` entry for Claude Desktop (`~/Library/Application Support/Claude/claude_desktop_config.json`), Cursor (`~/.cursor/mcp.json`) or any other MCP client.

The server opens the app's database read-only and offers four tools:

- `list_contacts`: people with voice notes or calls, with counts.
- `list_messages`: message IDs and metadata, filtered by contact, kind or date. Set `include_preview` to add summary bullets and a snippet.
- `read_transcripts`: full original transcripts with the same headers as **Copy**. Long text continues with `next_offset`.
- `search_transcripts`: case-insensitive text search, scanning up to 400 transcripts per call. Pass `next_cursor` to continue.

Any transcript text the client reads is sent to its model provider. Adding the server opts you in to that. If you move the app, copy the setup again and replace the old entry. If you registered the source version, run `claude mcp remove transcriber` in that project first. From source, run `python3 mcp_server.py` with an optional `--data-root`.

## Privacy and local files

WhatsApp linking and receiving messages require an internet connection. Speech processing stays on your Mac. No OpenAI API key or other paid transcription service is used.

Telegram forwarding is off by default. When enabled, the app sends transcript text, summaries and sender information to Telegram. The bot token is stored in an owner-only file in the app's local data folder. Disconnecting removes the local bot settings.

Linked-device credentials, downloaded audio, the queue, model and rotating logs live in `~/Library/Application Support/WhatsAppTranscriber`. New standalone installations save transcripts in `~/WhatsApp Transcripts`. Personal runtime data is not included in the app or this repository. Linking codes are temporary and are not written to diagnostic logs.

The receiver uses wacli, an unofficial WhatsApp linked-device client. It retains a local message archive. Only received audio from the installation starting date is scheduled for automatic transcription; existing history is not bulk-transcribed. Initial linking requests up to one day of history and 100 messages per chat, subject to what the phone supplies.

## Limits and validation

- Speech recognition can mishear names, accents, noise and mixed-language recordings.
- Audio must have a known duration below 60 minutes. Decoded audio is limited to 120 MB. Other failures retry with saved state and bounded backoff.
- Sleep and network loss delay reception. A revoked link requires linking again. Media recovery depends on the phone retaining the recording.
- Runtime checks were performed on macOS 27.2 on Apple Silicon. macOS 15 deployment targets and dependencies were audited, but execution on macOS 15 remains untested.
- Native views were rendered and native Quit/relaunch was verified. Automated menu interaction was unavailable during validation. A fresh incoming note after the final app migration remains a manual check.

Download `verification.json` from the release for its build and validation results. The [1.2.0 release verification report](docs/releases/1.2.0-verification.md) also records a successful Sparkle upgrade from 1.1.0.

## Source and builds

`NativeApp` contains the SwiftUI menu and supervised process host. `app_engine.py`, `app_state.py` and `app_pairing.py` expose the local receiver through versioned JSON. `transcriber.py` contains capture, queue and transcription logic. `manage.py` retains the original command-line setup.

```sh
python3 -m unittest discover -s tests -v
swift test --package-path NativeApp --build-system native -j 4
```

The build uses pinned portable wacli, FFmpeg/ffprobe, Whisper.cpp and Python artifacts under `.build/portable`. Sanitized preparation inputs are in `build-support/portable`. Download the release's `Transcriber-SourceMaterials.zip` for upstream source, licenses, portable build scripts and the build manifest. Restore those artifacts as described in that archive, then run:

```sh
python3 scripts/build_app.py
```

The builder freezes the engine, compiles the native app, audits every Mach-O dependency and deployment target, signs nested helpers before the app, and packages source materials. It rejects personal build paths in the final bundle. Notarization and stapling require an Apple Developer ID and account access.

Sparkle is pinned in `NativeApp/Package.resolved`. The builder embeds its framework and signs its nested helpers before signing the app. Local builds default to version 1.5.0, build 8. Override these with `--version`, `--build-number` and `--output-dir`. Building summaries requires a macOS 26 or later SDK; the framework is weak-linked to preserve the macOS 15 deployment target.

To prepare a release locally, use an existing notarytool Keychain profile:

```sh
python3 scripts/prepare_release.py --version 1.5.0 --build-number 8 \
  --keychain-profile YOUR_PROFILE --output-dir dist/1.5.0 \
  --build-root /private/tmp/agent-builds/transcriber-release
```

The output directory must be empty. Each release must increase the numeric build number. This command requires Developer ID signing, notarizes and staples the app, creates the final ZIP, generates and verifies its signed appcast, then writes SHA-256 hashes. Record the artifact checks in `verification.json` and include its hash in `SHA256SUMS.txt`. Upload all five files together to the matching GitHub release tag, such as `v1.5.0`, and mark it as latest. The stable feed is `https://github.com/jdelaire/whatsapp-transcriber/releases/latest/download/appcast.xml`. Enclosure URLs point to immutable version tags.

`build-support/sparkle.json` pins the public update key and Keychain account `com.jdelaire.transcriber.sparkle`. The private Ed25519 key remains in the build machine's login Keychain. Back it up securely before moving build machines. Release preparation fails if that account's key does not match the public key. Do not generate a replacement key for an existing release line. Source materials include Sparkle's license and application integration; Swift Package Manager downloads the pinned, checksum-verified upstream binary.

Bundled tools retain their upstream licenses. See [third-party materials](THIRD_PARTY.md). Keep the corresponding-source archive with the app when redistributing the bundled tools.

### Manual call recording

Open WhatsApp on this Mac and connect a call, then choose **Start recording** in Transcriber. Allow microphone and system audio recording access when macOS asks. **Stop & transcribe** saves a local transcript in the inbox. Call transcripts are never forwarded to Telegram.

Recording captures WhatsApp output and the Mac’s selected microphone. The microphone is recorded even when muted inside WhatsApp. Use headphones to reduce speaker echo. Recording stops after 59 minutes, on sleep, or when an audio source stops delivering data. Quit saves an active recording for transcription on the next launch.

Each side is transcribed separately, so call transcripts label who spoke: `[00:12] Me: …` and the contact's name for the other side. The name and call type come from WhatsApp's call log on the linked device; when no matching call is found, the transcript shows Caller and the list shows WhatsApp - Call. Echo of the other person picked up by the microphone is removed when it closely matches their words. The inbox lists every transcript as Name - Voice note, Call or Video call. After a call is transcribed, the call card offers Open transcript.

Audio is deleted after the transcript is saved. Failed transcription keeps the recording for Retry; incomplete capture can be inspected or deleted under **Show saved recordings**. Permission changes are under System Settings → Privacy & Security → Microphone and Screen & System Audio Recording.

Synthetic capture, audio conversion, mixing, and job recovery are tested. Capturing both sides of an actual WhatsApp call and Bluetooth route changes still require live validation.

### Automatic call recording

Turn on **Automatically record** in the call recording card to opt in. The preference is saved; it starts off. Transcriber waits for WhatsApp to be idle, then starts after two seconds of simultaneous microphone and playback activity in the WhatsApp process. It stops after three seconds with both inactive, or after five seconds when audio status cannot be read. Manual Stop suppresses restarting until WhatsApp is idle again. Turning the setting off stops an automatically started recording but leaves a manually started one alone.

Detection uses local audio activity, not a WhatsApp call event. Ringing, voice-note recording, or other WhatsApp audio activity may also trigger it if both streams are active. Phone-only calls do not activate the Mac’s WhatsApp audio streams. A call already active when the app starts or the setting is enabled is not recorded automatically; use Start recording. Recording can continue through mute while either stream stays active.

Call transcription runs separately, so the next recording can begin while the previous transcript is processing. Microphone and system audio permissions are still required. Detection timings and lifecycle transitions are tested with simulated activity; real incoming/outgoing calls, ringing, mute, and hangup remain unverified.
