import array
import contextlib
import fcntl
import json
import math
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


def mix_recording(folder, manifest, destination):
    if manifest.get("capture_error"):
        raise CaptureError("Recording capture failed: " + str(manifest["capture_error"])[:1000])
    duration = manifest.get("duration")
    if isinstance(duration, bool) or not isinstance(duration, (float, int)) or not math.isfinite(duration) or not 0 < duration <= 3600:
        raise CaptureError("Recording duration must be between 0 and 3600 seconds.")
    with contextlib.ExitStack() as stack:
        streams = []
        for name in ("remote", "microphone"):
            offset = manifest.get(name + "_offset")
            if isinstance(offset, bool) or not isinstance(offset, (float, int)) or not math.isfinite(offset) or not 0 <= offset < duration:
                raise CaptureError("Invalid recording stream offset.")
            reader = stack.enter_context(wave.open(str(fixed_file(folder, name + ".wav")), "rb"))
            if reader.getnchannels() != 1 or reader.getsampwidth() != 2 or reader.getframerate() != RATE or reader.getcomptype() != "NONE" or reader.getnframes() <= 0:
                raise CaptureError("Both recording streams must contain 16 kHz mono PCM audio.")
            start = round(offset * RATE)
            end = start + reader.getnframes()
            if end > MAX_FRAMES or end > round(duration * RATE) + RATE:
                raise CaptureError("Recording stream exceeds the duration limit.")
            streams.append((reader, start, end))
        total = max(end for _, _, end in streams)
        writer = stack.enter_context(wave.open(str(destination), "wb"))
        writer.setparams((1, 2, RATE, 0, "NONE", "not compressed"))
        remote_signal = False
        for position in range(0, total, 8192):
            if transcriber.STOP.is_set():
                raise InterruptedError("Operation cancelled.")
            count = min(8192, total - position)
            mixed = [0] * count
            for stream_index, (reader, start, end) in enumerate(streams):
                first = max(position, start)
                last = min(position + count, end)
                if first >= last:
                    continue
                raw = reader.readframes(last - first)
                if len(raw) != (last - first) * 2:
                    raise CaptureError("Recording stream is truncated.")
                samples = array.array("h", raw)
                if sys.byteorder != "little":
                    samples.byteswap()
                if stream_index == 0 and any(samples):
                    remote_signal = True
                for index, sample in enumerate(samples, first - position):
                    mixed[index] += sample
            samples = array.array("h", (max(-32768, min(32767, sample)) for sample in mixed))
            if sys.byteorder != "little":
                samples.byteswap()
            writer.writeframes(samples.tobytes())
        if not remote_signal:
            raise CaptureError("No WhatsApp audio was captured. Check System Settings > Privacy & Security > Screen & System Audio Recording and make sure the other person is audible before recording again.")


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
            mixed = fixed_file(folder, "mixed.wav")
            try:
                if transcriber.STOP.is_set():
                    raise InterruptedError("Operation cancelled.")
                transcriber.timestamp(manifest["started_at"])
                message = {"source": "call", "chat_jid": "local-calls@local", "chat_name": "WhatsApp call", "msg_id": identifier.lower(), "timestamp": manifest["started_at"], "duration": manifest.get("duration"), "sender": "Call participants"}
                destination = transcriber.output_path(config["output"], message)
                manifest.update(state="processing", error=None)
                transcriber.atomic_text(folder / "manifest.json", json.dumps(manifest))
                row = queue.connection.execute("SELECT output FROM jobs WHERE key=? AND state='complete'", (key,)).fetchone()
                if row:
                    destination = Path(row[0])
                elif not destination.is_file() or destination.stat().st_size == 0:
                    mix_recording(folder, manifest, mixed)
                    header = f"Chat: WhatsApp call\nSender: Call participants\nReceived: {message['timestamp']}\nMessage: {identifier}\n\n"
                    (processor or transcriber.Processor(config)).transcribe(mixed, destination, header)
                if not destination.is_file() or destination.stat().st_size == 0:
                    raise ValueError("Call transcript was not saved.")
                with queue.connection:
                    queue.connection.execute("INSERT OR IGNORE INTO jobs(key,message,state,output,completed_at) VALUES (?,?,'complete',?,?)", (key, json.dumps(message), str(destination), time.time()))
                for name in ("remote.wav", "microphone.wav", "mixed.wav", "manifest.json"):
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
                mixed.unlink(missing_ok=True)
    finally:
        queue.close()
