import array
import contextlib
import difflib
import fcntl
import json
import math
import re
import sqlite3
import sys
import time
import uuid
import wave
from pathlib import Path

import transcriber


class CaptureError(ValueError):
    pass


RATE = 16000
MAX_FRAMES = 3600 * RATE


def recording_path(data, identifier):
    try:
        if str(uuid.UUID(identifier)).lower() != identifier.lower():
            raise ValueError
    except (ValueError, AttributeError, TypeError):
        raise ValueError("Invalid recording identifier.") from None
    root = Path(data) / "recordings"
    folder = root / identifier
    if root.is_symlink() or folder.is_symlink() or folder.resolve().parent != root.resolve():
        raise ValueError("Invalid recording path.")
    return folder


def fixed_file(folder, name):
    path = folder / name
    if path.is_symlink() or path.resolve().parent != folder.resolve():
        raise ValueError("Invalid recording file.")
    return path


def manifest_for(folder):
    path = fixed_file(folder, "manifest.json")
    if path.stat().st_size > 65536:
        raise ValueError("Recording manifest is too large.")
    manifest = json.loads(path.read_text())
    if not isinstance(manifest, dict) or manifest.get("id") != folder.name:
        raise ValueError("Invalid recording manifest.")
    return manifest


def list_recordings(data):
    root = Path(data) / "recordings"
    recordings = []
    if not root.exists():
        return {"recordings": recordings}
    if root.is_symlink():
        raise ValueError("Invalid recording path.")
    for entry in sorted(root.iterdir()):
        try:
            folder = recording_path(data, entry.name)
            manifest = manifest_for(folder)
            state = manifest.get("state")
            if state == "processing":
                with fixed_file(folder, "processing.lock").open("a") as lock:
                    try:
                        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
                        state = "ready"
                    except BlockingIOError:
                        pass
            recordings.append({"id": entry.name, "state": state, "error": manifest.get("error"), "capture_error": manifest.get("capture_error"), "started_at": manifest.get("started_at", "")})
        except (ValueError, OSError):
            continue
    recordings.sort(key=lambda item: str(item["started_at"]), reverse=True)
    recordings.sort(key=lambda item: item["state"] == "recording" or bool(item["capture_error"]))
    return {"recordings": recordings}


SPEECH_RMS = 150
ECHO_WINDOW = 1.0
ECHO_SIMILARITY = 0.85
MERGE_GAP = 1.5
FILLER = re.compile(r"(sous-titres? réalisés? (par|pour) .*|sous-titrage .*|.*amara\.org.*|merci d'avoir regardé( cette vidéo)?|thanks? (you )?for watching( this video)?|subtitles by .*)[\s.!]*", re.IGNORECASE)
CHUNK = 65536


def has_signal(path):
    with wave.open(str(path), "rb") as reader:
        while raw := reader.readframes(CHUNK):
            if raw.strip(b"\0"):
                return True
    return False


def read_tracks(folder, manifest):
    if manifest.get("capture_error"):
        raise CaptureError("Recording capture failed: " + str(manifest["capture_error"])[:1000])
    duration = manifest.get("duration")
    if isinstance(duration, bool) or not isinstance(duration, (float, int)) or not math.isfinite(duration) or not 0 < duration <= 3600:
        raise CaptureError("Recording duration must be between 0 and 3600 seconds.")
    tracks = {}
    for name in ("remote", "microphone"):
        offset = manifest.get(name + "_offset")
        if isinstance(offset, bool) or not isinstance(offset, (float, int)) or not math.isfinite(offset) or not 0 <= offset < duration:
            raise CaptureError("Invalid recording stream offset.")
        path = fixed_file(folder, name + ".wav")
        with wave.open(str(path), "rb") as reader:
            if reader.getnchannels() != 1 or reader.getsampwidth() != 2 or reader.getframerate() != RATE or reader.getcomptype() != "NONE" or reader.getnframes() <= 0:
                raise CaptureError("Both recording streams must contain 16 kHz mono PCM audio.")
            frames = reader.getnframes()
            if round(offset * RATE) + frames > MAX_FRAMES or round(offset * RATE) + frames > round(duration * RATE) + RATE:
                raise CaptureError("Recording stream exceeds the duration limit.")
        if path.stat().st_size < frames * 2:
            raise CaptureError("Recording stream is truncated.")
        tracks[name] = (path, offset, has_signal(path))
    if not tracks["remote"][2]:
        raise CaptureError("No WhatsApp audio was captured. Check System Settings > Privacy & Security > Screen & System Audio Recording and make sure the other person is audible before recording again.")
    return tracks


def window_rms(reader, start, end):
    first = min(max(0, int(start * RATE)), reader.getnframes())
    last = min(max(first + 1, int(end * RATE)), reader.getnframes())
    if last <= first:
        return 0
    reader.setpos(first)
    samples = array.array("h", reader.readframes(last - first))
    if sys.byteorder != "little":
        samples.byteswap()
    return math.sqrt(sum(sample * sample for sample in samples) / len(samples)) if samples else 0


def normalized(text):
    return " ".join(re.sub(r"[^\w\s]", " ", text.lower()).split())


def speech_segments(processor, path, offset, signal, speaker):
    if not signal:
        return []
    result = []
    segments = processor.segments(path)
    with wave.open(str(path), "rb") as reader:
        for start, end, text in segments:
            text = " ".join(text.split())
            if not normalized(text) or re.fullmatch(r"[\[(].*[\])]", text) or FILLER.fullmatch(text):
                continue
            if window_rms(reader, start, end) < SPEECH_RMS:
                continue
            result.append((start + offset, end + offset, speaker, text))
    return result


def is_echo(segment, others):
    words = normalized(segment[3])
    if len(words) < 8:
        return False
    return any(abs(segment[0] - other[0]) <= ECHO_WINDOW and difflib.SequenceMatcher(None, words, normalized(other[3])).ratio() >= ECHO_SIMILARITY for other in others)


def speaker_transcript(caller, me):
    me = [segment for segment in me if not is_echo(segment, caller)]
    lines = []
    for start, end, speaker, text in sorted(caller + me):
        if lines and lines[-1][2] == speaker and start - lines[-1][1] <= MERGE_GAP:
            lines[-1] = (lines[-1][0], end, speaker, lines[-1][3] + " " + text)
        else:
            lines.append((start, end, speaker, text))
    return "\n".join(f"[{int(start) // 60:02d}:{int(start) % 60:02d}] {speaker}: {text}" for start, _, speaker, text in lines)


def call_contact(config, started_at):
    path = Path(config.get("store") or "") / "wacli.db"
    if not path.is_file():
        return None
    start = transcriber.timestamp(started_at)
    try:
        with contextlib.closing(sqlite3.connect(f"file:{path}?mode=ro", uri=True, timeout=2)) as db:
            rows = db.execute("SELECT e.call_id,e.chat_name,e.sender_name,e.chat_jid,e.media,EXISTS(SELECT 1 FROM call_events a WHERE a.call_id=e.call_id "
                              "AND (a.event_type='accept' OR a.reason='accepted_elsewhere' OR a.duration_secs>0)) FROM call_events e "
                              "WHERE e.event_type IN ('offer','call_log') AND e.ts BETWEEN ? AND ? ORDER BY abs(e.ts-?)",
                              (start - 180, start + 15, start)).fetchall()
    except sqlite3.Error:
        return None
    calls = {}
    for row in rows:
        calls.setdefault(row[0], row)
    connected = [row for row in calls.values() if row[5]]
    candidates = connected or list(calls.values())
    if len(candidates) != 1:
        return None
    _, chat_name, sender_name, jid, media, _ = candidates[0]
    name = (chat_name or sender_name or "").strip() or "+" + jid.split("@")[0]
    return {"name": name, "media": "video" if media == "video" else "audio", "jid": jid}


def process_recording(config, identifier, processor=None):
    data = Path(config["data"])
    folder = recording_path(data, identifier)
    key = "call:" + identifier.lower()
    queue = transcriber.Queue(data / "jobs.sqlite", "1970-01-01T00:00:00Z")
    try:
        row = queue.connection.execute("SELECT output FROM jobs WHERE key=? AND state='complete'", (key,)).fetchone()
        if row and not folder.exists():
            return {"id": identifier, "job_id": key, "output": row[0]}
        with fixed_file(folder, "processing.lock").open("a") as lock:
            try:
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                raise ValueError("Recording is already being processed.") from None
            manifest = manifest_for(folder)
            if manifest.get("state") not in ("ready", "processing", "failed"):
                raise ValueError("Stop recording before transcription.")
            try:
                if transcriber.STOP.is_set():
                    raise InterruptedError("Operation cancelled.")
                transcriber.timestamp(manifest["started_at"])
                contact = call_contact(config, manifest["started_at"])
                message = {"source": "call", "chat_jid": "local-calls@local", "chat_name": contact["name"] if contact else "WhatsApp", "msg_id": identifier.lower(), "timestamp": manifest["started_at"], "duration": manifest.get("duration"), "sender": "Call participants", "call_media": contact["media"] if contact else "audio"}
                if contact:
                    message["contact_jid"] = contact["jid"]
                destination = transcriber.output_path(config["output"], message)
                manifest.update(state="processing", error=None)
                transcriber.atomic_text(folder / "manifest.json", json.dumps(manifest))
                row = queue.connection.execute("SELECT output FROM jobs WHERE key=? AND state='complete'", (key,)).fetchone()
                if row:
                    destination = Path(row[0])
                elif not destination.is_file() or destination.stat().st_size == 0:
                    tracks = read_tracks(folder, manifest)
                    processor = processor or transcriber.Processor(config)
                    caller = speech_segments(processor, *tracks["remote"], contact["name"] if contact else "Caller")
                    me = speech_segments(processor, *tracks["microphone"], "Me")
                    body = speaker_transcript(caller, me)
                    if not body:
                        raise ValueError("No speech was recognized in this call. The recording is saved; retry when ready.")
                    header = f"Chat: {message['chat_name']}\nSender: Call participants\nReceived: {message['timestamp']}\nMessage: {identifier}\n\n"
                    transcriber.atomic_text(destination, header + body + "\n")
                if not destination.is_file() or destination.stat().st_size == 0:
                    raise ValueError("Call transcript was not saved.")
                with queue.connection:
                    queue.connection.execute("INSERT OR IGNORE INTO jobs(key,message,state,output,completed_at) VALUES (?,?,'complete',?,?)", (key, json.dumps(message), str(destination), time.time()))
                for name in ("remote.wav", "microphone.wav", "manifest.json"):
                    fixed_file(folder, name).unlink(missing_ok=True)
                fixed_file(folder, "processing.lock").unlink(missing_ok=True)
                with contextlib.suppress(OSError):
                    folder.rmdir()
                return {"id": identifier, "job_id": key, "output": str(destination)}
            except Exception as error:
                if isinstance(error, CaptureError):
                    manifest["capture_error"] = str(error)
                manifest.update(state="failed", error=str(error)[-2000:])
                transcriber.atomic_text(folder / "manifest.json", json.dumps(manifest))
                raise
    finally:
        queue.close()
