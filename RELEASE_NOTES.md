# Transcriber releases

## 1.6.1, build 10

Settings → Agent access no longer asks you to move Transcriber when it is already in the Applications folder inside your home folder. The warning now appears only when the app runs from a temporary location such as Downloads.

Requires an Apple Silicon Mac with macOS 15 or later. Automatic summaries require macOS 26 or later with Apple Intelligence ready.

Update through Settings → Check for Updates, or download the application ZIP below.

## 1.6.0, build 9

AI apps can now read your transcripts directly. Transcriber includes a local MCP server, so Claude Code, Codex, Gemini CLI, VS Code, Claude Desktop, Cursor and other MCP clients can list your contacts, browse messages, read full transcripts and search them. Open **Settings → Agent access** and choose **Copy command** for a terminal command, or **Copy JSON config** for apps configured through a file. Move Transcriber to Applications first so the copied path keeps working.

The server runs on your Mac and opens the app's data read-only. Any transcript text an AI app reads is sent to that app's model provider; adding the server opts you in to that. Searches scan a bounded batch per call and long transcripts arrive in parts, so large archives stay responsive.

**Copy for agent** is now **Copy**. It works the same way, with ⌘C.

Requires an Apple Silicon Mac with macOS 15 or later. Automatic summaries require macOS 26 or later with Apple Intelligence ready.

Update through Settings → Check for Updates, or download the application ZIP below.

## 1.5.0, build 8

The menu is rebuilt around copying transcripts into an AI agent. It opens on your latest message with **Copy for agent** (⌘C). Below it, everyone who sent you voice notes or called you is listed newest first, with a search field. Open a person to see their whole history, tick several messages and copy them together. Older messages are no longer limited to the last three.

Copied text starts each message with a header such as `## Julien · Call · Dec 7, 17:12 (5:41)`, so an agent knows who spoke, when, and whether it was a call or a voice note. Copy always uses the original transcript, never the summary. When someone sent other notes in the 30 minutes before their latest message, **+ N notes before** opens them preselected.

Call transcripts now label who spoke. Each side is transcribed separately and merged by time as `Me` and the contact's name, taken from WhatsApp's call log. Echo of the other person picked up by your microphone is removed when it closely matches their words, and common Whisper filler over silence is dropped. Calls open as a conversation. Transcription takes about twice as long because each side is processed on its own.

Call recording now sits on one line at the bottom of the menu. While a call records, the timer and Stop & transcribe stay visible on every screen. A recording that ends at hangup no longer shows a warning. Pause, Open transcripts folder and Quit moved to the gear menu.

Requires an Apple Silicon Mac with macOS 15 or later. Automatic summaries require macOS 26 or later with Apple Intelligence ready.

Speaker labels were checked end to end with real Whisper on two recorded voice notes standing in for call sides. Real incoming and outgoing calls, outgoing-call name matching, and speakerphone echo have not been validated for this release.

Update through Settings → Check for Updates, or download the application ZIP below.

## 1.4.0, build 5

Record WhatsApp calls on your Mac with Start recording and Stop & transcribe. Call transcripts stay local and are not forwarded to Telegram. Failed transcription retains the recording for retry.

Optional automatic recording uses WhatsApp microphone and playback activity. Enable Automatically record in the call card. It starts off; other WhatsApp audio activity may trigger it. Manual Stop suppresses restarting until WhatsApp is idle again. The next call can record while the previous transcript is processing.

Microphone and system audio recording permissions are required. Use headphones to reduce echo. The microphone remains recorded even when muted inside WhatsApp. Recording stops at 59 minutes, on sleep, or when an audio source becomes unavailable.

Requires an Apple Silicon Mac with macOS 15 or later. Automatic summaries require macOS 26 or later with Apple Intelligence ready.

Synthetic capture, audio conversion, transcription, recovery, and automatic-detection tests passed. Real incoming/outgoing calls, Bluetooth routing, and the installed Sparkle upgrade have not been validated for this release.

Update through Settings → Check for Updates, or download the application ZIP below.

## 1.3.0, build 4

Transcriber can now forward new WhatsApp voice notes to a Telegram chat through your bot. You'll get the full transcript first, then the on-device summary as a reply when it's ready. Both messages include the WhatsApp sender's name when available, or their number or WhatsApp ID.

Forwarding is off by default. To turn it on, open **Settings → Telegram → Set up** and enter your BotFather token and numeric chat ID. For a private chat, open the bot in Telegram and press **Start** first. Once configured, forwarding applies to newly completed transcripts while Transcriber is open.

Requires an Apple Silicon Mac running macOS 15 or later. Automatic summaries require macOS 26 or later with Apple Intelligence ready.

If you already use a Sparkle-enabled release, choose **Settings → Check for Updates**. The release also includes a direct download, source materials, and verification hashes.

## 1.2.0, build 3

Published on 2026-11-06. [Release](https://github.com/jdelaire/whatsapp-transcriber/releases/tag/v1.2.0) · [Download Transcriber-1.2.0-arm64.zip](https://github.com/jdelaire/whatsapp-transcriber/releases/download/v1.2.0/Transcriber-1.2.0-arm64.zip).

### Automatic on-device summaries

Transcriber now summarizes new and existing voice-note transcripts automatically, with up to three bullets in the transcript's language. The original transcript appears first and stays unchanged. Use Show original to read it and Copy full original to copy the complete text. Settings lets you pause summaries and retry failed summaries.

Summary generation requires macOS 26 or later with Apple Intelligence ready. Transcription still supports macOS 15 or later on Apple Silicon. Summaries run on your Mac with Apple's Foundation Models, with no cloud service or API key required.

### Validation and distribution

This release is signed with Developer ID, notarized by Apple, and includes a stapled notarization ticket. Release artifact checks cover signatures, the packaged engine, Sparkle's update signature, source materials, licenses, and SHA-256 hashes. See verification.json for the exact checks and limitations.

Before the release rebuild, 82 Python tests and 26 Swift tests passed. Actual on-device English, French, and long-transcript summary probes passed. The final release archive received independent packaging and isolated engine checks. macOS 15 deployment targets were audited, but actual macOS 15 execution remains untested. The installed Sparkle upgrade is a separate test in progress and remains unverified in this report.

Transcriber-SourceMaterials.zip contains matching application source and bundled dependency licenses, including Sparkle's license. SHA256SUMS.txt covers the application ZIP, source ZIP, appcast.xml, and verification.json.

Users of 1.0.0 must install a Sparkle-enabled release manually. Installing 1.2.0 enables future update checks.

See the [release verification report](docs/releases/1.2.0-verification.md) for the published source, hashes, recorded checks and remaining limits.

## 1.0.0

Automatically transcribe incoming WhatsApp voice notes and audio attachments from a native Mac menu bar app. English and French are detected automatically, with local Whisper processing and no paid transcription API.

### Install

Download Transcriber-1.0.0-arm64.zip, extract it, move Transcriber.app to Applications and open it. Click the waveform in the menu bar. First setup downloads a verified 488 MB speech model and links WhatsApp using a phone-number code. Homebrew, Python and Terminal are not required.

Requires Apple Silicon and macOS 15 or later. The app is Developer ID signed, Apple notarized and stapled.

### Included

Recent transcripts with Open and Copy, persistent pause/resume, optional launch at login, private notifications and recovery of an existing command-line installation. Closing the menu keeps capture running. Quitting the app stops capture and its helper processes.

Transcriber-SourceMaterials.zip contains matching application source, pinned upstream helper sources, dependency inventories, build scripts and licenses. SHA256SUMS.txt lists final asset hashes. Verification.json records checks performed on this release.

### Validation and limits

58 Python tests and 7 Swift tests cover application and packaging logic. The release verification file records portable-tool, engine and signature checks. Personal paths are remapped out of binaries and removed from build materials. No linked-device credentials, recordings, chat history, transcripts or private local Git history are included.

Runtime validation was performed on Apple Silicon with macOS 27.2. macOS 15 deployment targets were audited, but execution on macOS 15 remains untested. Automated menu interaction was unavailable during validation. A fresh incoming note after final migration remains a manual check. Speech recognition may mishear names, accents or noise.
