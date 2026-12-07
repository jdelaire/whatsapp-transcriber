import json
import sqlite3
import unittest

from app_history import completed_jobs, contact_key, kind_label, load_lid_map, message_kind, people


def jobs_db(*messages):
    db = sqlite3.connect(":memory:")
    db.execute("CREATE TABLE jobs (key TEXT PRIMARY KEY, message TEXT, state TEXT, output TEXT, completed_at REAL)")
    for index, message in enumerate(messages):
        db.execute("INSERT INTO jobs VALUES (?,?,?,?,?)", (message.pop("key", f"k{index}"), json.dumps(message), "complete", f"/t/{index}.txt", None))
    return db


class ContactIdentityTests(unittest.TestCase):
    def test_contact_key_resolves_lid_to_phone_jid(self):
        self.assertEqual(contact_key({"chat_jid": "194321617838287@lid"}, {"194321617838287": "33627211597"}), "33627211597@s.whatsapp.net")

    def test_contact_key_falls_back_to_raw_jid_without_mapping(self):
        self.assertEqual(contact_key({"chat_jid": "1@lid"}, {}), "1@lid")
        self.assertEqual(load_lid_map("/nonexistent"), {})

    def test_contact_key_prefers_contact_then_current_chat_jid(self):
        self.assertEqual(contact_key({"chat_jid": "new@s.whatsapp.net", "output_chat_jid": "old@s.whatsapp.net"}, {}), "new@s.whatsapp.net")
        self.assertEqual(contact_key({"source": "call", "chat_jid": "local-calls@local", "contact_jid": "2@s.whatsapp.net"}, {}), "2@s.whatsapp.net")
        self.assertEqual(contact_key({"source": "call", "chat_jid": "local-calls@local"}, {}), "local-calls@local")

    def test_message_kind(self):
        self.assertEqual(message_kind({"source": "call", "call_media": "video"}), "video_call")
        self.assertEqual(message_kind({"source": "call"}), "call")
        self.assertEqual(message_kind({"chat_jid": "1@s.whatsapp.net", "media_type": "audio"}), "voice_note")
        self.assertEqual(kind_label("video_call"), "Video call")


class PeopleTests(unittest.TestCase):
    def test_people_merges_names_and_counts_by_type(self):
        julien = "33631183148@s.whatsapp.net"
        db = jobs_db({"chat_jid": julien, "chat_name": "conscience cbd Julien", "timestamp": "2026-11-01T10:00:00Z"},
                     {"chat_jid": julien, "chat_name": "Julien CBD", "timestamp": "2026-12-07T10:00:00Z"},
                     {"chat_jid": julien, "chat_name": "Julien CBD", "timestamp": "2026-12-07T10:01:00Z"},
                     {"source": "call", "chat_jid": "local-calls@local", "contact_jid": julien, "chat_name": "Julien CBD", "timestamp": "2026-12-07T10:12:52Z"},
                     {"chat_jid": "1@s.whatsapp.net", "chat_name": "Patrick", "timestamp": "2026-11-27T10:00:00Z"})
        result = people(completed_jobs(db), {})
        self.assertEqual(result[0], {"key": julien, "name": "Julien CBD", "count": 4, "calls": 1, "notes": 3, "latest": "2026-12-07T10:12:52Z"})
        self.assertEqual([entry["name"] for entry in result], ["Julien CBD", "Patrick"])

    def test_people_names_group_rows_by_group(self):
        db = jobs_db({"chat_jid": "9@g.us", "chat_name": "Famille", "sender_name": "Julien", "timestamp": "2026-12-07T10:00:00Z"},
                     {"source": "call", "chat_jid": "local-calls@local", "chat_name": "WhatsApp", "timestamp": "2026-12-06T10:00:00Z"})
        self.assertEqual([entry["name"] for entry in people(completed_jobs(db), {})], ["Famille", "WhatsApp calls"])
