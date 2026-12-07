import contextlib
import json
import sqlite3
from datetime import datetime
from pathlib import Path

CALLS_KEY = "local-calls@local"
LABELS = {"call": "Call", "video_call": "Video call", "voice_note": "Voice note"}


def load_lid_map(store):
    path = Path(store or "") / "session.db"
    if not path.is_file():
        return {}
    try:
        with contextlib.closing(sqlite3.connect(f"file:{path}?mode=ro", uri=True, timeout=1)) as db:
            return dict(db.execute("SELECT lid, pn FROM whatsmeow_lid_map"))
    except sqlite3.Error:
        return {}


def effective_jid(message):
    return message.get("contact_jid") or message.get("chat_jid") or message.get("output_chat_jid") or ""


def contact_key(message, lid_map):
    jid = effective_jid(message)
    if jid.endswith("@lid"):
        phone = lid_map.get(jid.split("@")[0])
        if phone:
            return phone + "@s.whatsapp.net"
    return jid


def message_kind(message):
    if message.get("source") == "call":
        return "video_call" if message.get("call_media") == "video" else "call"
    return "voice_note"


def kind_label(kind):
    return LABELS[kind]


def epoch(value):
    return datetime.fromisoformat(value.replace("Z", "+00:00")).timestamp()


def completed_jobs(db):
    rows = []
    for key, raw, output in db.execute("SELECT key,message,output FROM jobs WHERE state='complete'"):
        try:
            message = json.loads(raw)
            when = epoch(message["timestamp"])
        except (ValueError, KeyError, TypeError):
            continue
        rows.append((key, message, output, when))
    rows.sort(key=lambda row: row[3], reverse=True)
    return rows


def needs_lid_map(rows):
    return any(effective_jid(row[1]).endswith("@lid") for row in rows)


def contact_name(message, key):
    if key == CALLS_KEY:
        return "WhatsApp calls"
    name = (message.get("chat_name") or "").strip()
    if not name and message.get("source") != "call":
        name = (message.get("sender_name") or "").strip()
    return name or key.split("@")[0]


def people(rows, lid_map):
    result = {}
    for _, message, _, _ in rows:
        key = contact_key(message, lid_map)
        entry = result.get(key)
        if entry is None:
            entry = result[key] = {"key": key, "name": contact_name(message, key), "count": 0, "calls": 0, "notes": 0, "latest": message["timestamp"]}
        entry["count"] += 1
        entry["notes" if message_kind(message) == "voice_note" else "calls"] += 1
    return list(result.values())


def notes_before(rows, index, lid_map, window=1800):
    _, message, _, when = rows[index]
    key = contact_key(message, lid_map)
    return [row[0] for row in rows[index + 1:] if when - window <= row[3] < when and contact_key(row[1], lid_map) == key]


def safe_path(output, output_root):
    if not output:
        return None
    path = Path(output)
    try:
        resolved = path.resolve(strict=True)
    except OSError:
        return None
    if path.suffix != ".txt" or resolved.suffix != ".txt" or not resolved.is_relative_to(Path(output_root).resolve()) or not resolved.is_file():
        return None
    return resolved


def read_body(output, output_root, limit=None):
    from app_summaries import transcript_body
    path = safe_path(output, output_root)
    if path is None:
        return None
    try:
        with path.open("rb") as handle:
            raw = handle.read(limit) if limit else handle.read()
    except OSError:
        return None
    return transcript_body(raw.decode("utf-8", errors="ignore")).strip()


def contact_messages(db, output_root, key, lid_map):
    result = []
    for job_key, message, output, _ in completed_jobs(db):
        if contact_key(message, lid_map) != key:
            continue
        body = read_body(output, output_root, 4096)
        result.append({"id": job_key, "kind": message_kind(message), "timestamp": message["timestamp"], "duration": message.get("duration"),
                       "snippet": " ".join((body or "").split())[:200], "path": output or ""})
    return result


def block_header(message):
    kind = message_kind(message)
    name = contact_name(message, contact_key(message, {}))
    if kind == "voice_note" and (message.get("chat_jid") or "").endswith("@g.us"):
        sender = (message.get("sender_name") or "").strip() or (message.get("sender") or "").split("@")[0] or "Someone"
        name = f"{sender} in {name}"
    moment = datetime.fromtimestamp(epoch(message["timestamp"]))
    header = f"## {name} · {kind_label(kind)} · {moment:%b} {moment.day}, {moment:%H:%M}"
    duration = message.get("duration")
    if isinstance(duration, (int, float)) and duration > 0:
        seconds = int(round(duration))
        header += f" ({seconds // 60}:{seconds % 60:02d})"
    return header


def agent_text(db, output_root, ids):
    blocks = []
    for job_id in ids:
        target = db.execute("SELECT target FROM aliases WHERE alias=?", (job_id,)).fetchone()
        row = db.execute("SELECT message,output FROM jobs WHERE key=? AND state='complete'", (target[0] if target else job_id,)).fetchone()
        if row is None:
            continue
        message = json.loads(row[0])
        body = read_body(row[1], output_root)
        blocks.append((epoch(message["timestamp"]), block_header(message) + "\n" + (body or "[Transcript unavailable]")))
    blocks.sort(key=lambda block: block[0])
    return "\n\n".join(block for _, block in blocks), len(blocks)


def open_jobs(database):
    db = sqlite3.connect(Path(database).resolve().as_uri() + "?mode=ro", uri=True, timeout=1, isolation_level=None)
    if hasattr(db, "setconfig"):
        db.setconfig(sqlite3.SQLITE_DBCONFIG_NO_CKPT_ON_CLOSE, True)
    db.execute("PRAGMA query_only=ON")
    return db


def handle(command, request, database, output_root, store):
    if not Path(database).is_file():
        raise ValueError("Complete app setup first.")
    with contextlib.closing(open_jobs(database)) as db:
        if command == "contact-history":
            key = request.get("key")
            if not isinstance(key, str) or not key:
                raise ValueError("Invalid contact.")
            return {"messages": contact_messages(db, output_root, key, load_lid_map(store))}
        ids = request.get("ids")
        if not isinstance(ids, list) or not all(isinstance(value, str) for value in ids) or len(ids) > 500:
            raise ValueError("Invalid selection.")
        text, count = agent_text(db, output_root, ids)
        return {"text": text, "count": count}
