import contextlib
import sqlite3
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
