import json
import os
import sqlite3
import tempfile
import time
import unittest
from pathlib import Path

from app_history import agent_text, completed_jobs, contact_key, contact_messages, kind_label, load_lid_map, message_kind, people
from app_summaries import SummaryStore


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


class AgentCopyTests(unittest.TestCase):
    def setUp(self):
        self.zone = os.environ.get("TZ")
        os.environ["TZ"] = "UTC"
        time.tzset()
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name)
        self.db = sqlite3.connect(self.root / "jobs.sqlite")
        self.db.execute("CREATE TABLE jobs (key TEXT PRIMARY KEY, message TEXT, state TEXT, output TEXT, completed_at REAL)")
        self.db.execute("CREATE TABLE aliases (alias TEXT PRIMARY KEY, target TEXT NOT NULL)")

    def tearDown(self):
        if self.zone is None:
            os.environ.pop("TZ", None)
        else:
            os.environ["TZ"] = self.zone
        time.tzset()

    def add(self, key, message, body, header=True):
        path = self.root / (key.replace(":", "_") + ".txt")
        path.write_text(("Chat: x\nSender: y\nReceived: z\nMessage: w\n\n" if header else "") + body + "\n")
        self.db.execute("INSERT INTO jobs VALUES (?,?,?,?,?)", (key, json.dumps(message), "complete", str(path), 0))
        return path

    def test_agent_text_formats_blocks_oldest_first(self):
        julien = "33631183148@s.whatsapp.net"
        self.add("call:1", {"source": "call", "chat_jid": "local-calls@local", "contact_jid": julien, "chat_name": "Julien CBD", "duration": 344.0, "timestamp": "2026-12-07T10:12:52Z"}, "[00:00] Julien CBD: Ça va ?")
        self.add("note", {"chat_jid": julien, "chat_name": "Julien CBD", "timestamp": "2026-12-07T10:02:12Z"}, "Dernière chose.")
        self.assertEqual(agent_text(self.db, self.root, ["call:1", "note"]), (
            "## Julien CBD · Voice note · Dec 7, 10:02\nDernière chose.\n\n"
            "## Julien CBD · Call · Dec 7, 10:12 (5:44)\n[00:00] Julien CBD: Ça va ?", 2))

    def test_agent_text_group_header_names_sender_and_group(self):
        self.add("g", {"chat_jid": "9@g.us", "chat_name": "Famille", "sender_name": "Julien", "timestamp": "2026-12-07T10:02:12Z"}, "Salut")
        self.assertTrue(agent_text(self.db, self.root, ["g"])[0].startswith("## Julien in Famille · Voice note"))

    def test_agent_text_marks_missing_file_and_keeps_full_long_body(self):
        long_body = "mot " * 50000
        self.add("long", {"chat_jid": "1@s.whatsapp.net", "chat_name": "A", "timestamp": "2026-12-07T10:00:00Z"}, long_body.strip())
        self.add("gone", {"chat_jid": "1@s.whatsapp.net", "chat_name": "A", "timestamp": "2026-12-07T11:00:00Z"}, "x").unlink()
        text, count = agent_text(self.db, self.root, ["long", "gone"])
        self.assertEqual(count, 2)
        self.assertIn(long_body.strip(), text)
        self.assertTrue(text.endswith("## A · Voice note · Dec 7, 11:00\n[Transcript unavailable]"))

    def test_agent_text_resolves_aliased_ids_and_counts_blocks(self):
        self.add("target", {"chat_jid": "1@s.whatsapp.net", "chat_name": "A", "timestamp": "2026-12-07T10:00:00Z"}, "Bonjour")
        self.db.execute("INSERT INTO aliases VALUES ('old','target')")
        self.assertEqual(agent_text(self.db, self.root, ["old", "unknown"]), ("## A · Voice note · Dec 7, 10:00\nBonjour", 1))
        self.assertEqual(agent_text(self.db, self.root, ["unknown"]), ("", 0))

    def test_contact_messages_lists_only_that_contact_newest_first(self):
        self.add("a1", {"chat_jid": "1@s.whatsapp.net", "chat_name": "A", "timestamp": "2026-12-07T10:00:00Z"}, "premier   message")
        self.add("a2", {"source": "call", "chat_jid": "local-calls@local", "contact_jid": "1@s.whatsapp.net", "chat_name": "A", "duration": 61.0, "timestamp": "2026-12-07T11:00:00Z"}, "[00:00] A: allô")
        self.add("b1", {"chat_jid": "2@s.whatsapp.net", "chat_name": "B", "timestamp": "2026-12-07T12:00:00Z"}, "autre")
        result = contact_messages(self.db, self.root, "1@s.whatsapp.net", {})
        self.assertEqual([(item["id"], item["kind"], item["duration"]) for item in result], [("a2", "call", 61.0), ("a1", "voice_note", None)])
        self.assertEqual(result[1]["snippet"], "premier message")
        self.assertTrue(result[1]["path"].endswith("a1.txt"))

    def test_transcript_detail_includes_kind_and_contact_name(self):
        self.db.execute("CREATE TABLE metadata (name TEXT PRIMARY KEY, value TEXT)")
        self.add("call:1", {"source": "call", "chat_jid": "local-calls@local", "contact_jid": "1@s.whatsapp.net", "chat_name": "Julien CBD", "timestamp": "2026-12-07T10:12:52Z"}, "[00:00] Julien CBD: Ça va ?")
        self.db.commit()
        detail = SummaryStore(self.root / "jobs.sqlite", self.root).handle("transcript", {"id": "call:1"})
        self.assertEqual((detail["kind"], detail["contact_name"]), ("call", "Julien CBD"))


class LidLoadingTests(unittest.TestCase):
    def test_lid_map_needed_for_call_contact_jid(self):
        from app_history import needs_lid_map
        db = jobs_db({"source": "call", "chat_jid": "local-calls@local", "contact_jid": "5@lid", "chat_name": "A", "timestamp": "2026-12-07T10:00:00Z"})
        self.assertTrue(needs_lid_map(completed_jobs(db)))
