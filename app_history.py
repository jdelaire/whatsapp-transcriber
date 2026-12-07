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


def contact_key(message, lid_map):
    jid = message.get("contact_jid") or message.get("chat_jid") or message.get("output_chat_jid") or ""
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
    return any((row[1].get("chat_jid") or "").endswith("@lid") for row in rows)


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
