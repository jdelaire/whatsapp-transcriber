import json
import os
import sqlite3
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path
from unittest import mock

import mcp_server
from mcp_server import Archive, respond

ROOT = Path(__file__).resolve().parent.parent
JULIEN = "33631183148@s.whatsapp.net"


class ArchiveFixture(unittest.TestCase):
    def setUp(self):
        patcher = mock.patch.dict(os.environ, {"TZ": "UTC"})
        patcher.start()
        self.addCleanup(time.tzset)
        self.addCleanup(patcher.stop)
        time.tzset()
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.data = Path(folder.name) / "data"
        self.output = Path(folder.name) / "transcripts"
        self.data.mkdir()
        self.output.mkdir()
        (self.data / "app-config.json").write_text(json.dumps({"output": str(self.output), "store": str(self.data / "store")}))
        db = sqlite3.connect(self.data / "jobs.sqlite")
        db.execute("PRAGMA journal_mode=WAL")
        db.execute("CREATE TABLE jobs (key TEXT PRIMARY KEY, message TEXT, state TEXT, output TEXT, completed_at REAL)")
        db.execute("CREATE TABLE aliases (alias TEXT PRIMARY KEY, target TEXT NOT NULL)")
        self.db = db
        self.addCleanup(db.close)
        self.add("n1", {"chat_jid": JULIEN, "chat_name": "Julien CBD", "timestamp": "2026-12-01T10:00:00Z"}, "On livre le stock mardi.")
        self.add("c1", {"source": "call", "chat_jid": "local-calls@local", "contact_jid": JULIEN, "chat_name": "Julien CBD", "duration": 65.0,
                        "timestamp": "2026-12-05T09:00:00Z"}, "[00:00] Julien CBD: Le prix final est 40 euros.")
        self.add("p1", {"chat_jid": "1@s.whatsapp.net", "chat_name": "Patrick", "timestamp": "2026-12-07T08:00:00Z"}, "Rappelle-moi pour le prix.")
        db.execute("INSERT INTO aliases VALUES ('old-n1','n1')")
        db.commit()
        self.archive = Archive(self.data)

    def add(self, key, message, body):
        path = self.output / f"{key}.txt"
        path.write_text(f"Chat: x\nSender: y\nReceived: z\nMessage: {key}\n\n{body}\n")
        self.db.execute("INSERT INTO jobs VALUES (?,?,?,?,?)", (key, json.dumps(message), "complete", str(path), 0))

    def call(self, name, **arguments):
        reply = respond(self.archive, {"jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": {"name": name, "arguments": arguments}})
        return reply.get("error") or json.loads(reply["result"]["content"][0]["text"])


class ToolTests(ArchiveFixture):
    def test_list_contacts_filters_by_name(self):
        result = self.call("list_contacts", query="julien")
        self.assertEqual([(entry["key"], entry["calls"], entry["notes"]) for entry in result["contacts"]], [(JULIEN, 1, 1)])

    def test_list_messages_filters_and_pages(self):
        first = self.call("list_messages", contact="Julien", limit=1)
        self.assertEqual(([item["id"] for item in first["messages"]], first["total"]), (["c1"], 2))
        self.assertNotIn("snippet", first["messages"][0])
        self.add("n2", {"chat_jid": JULIEN, "chat_name": "Julien CBD", "timestamp": "2026-12-08T10:00:00Z"}, "Nouveau.")
        self.db.commit()
        second = self.call("list_messages", contact=JULIEN, limit=1, cursor=first["next_cursor"], include_preview=True)
        self.assertEqual(second["messages"][0]["snippet"], "On livre le stock mardi.")
        self.assertNotIn("next_cursor", second)
        self.assertEqual([item["id"] for item in self.call("list_messages", kind="call")["messages"]], ["c1"])
        self.assertEqual([item["id"] for item in self.call("list_messages", since="2026-12-02", until="2026-12-05")["messages"]], ["c1"])

    def test_contact_name_matches_older_labels(self):
        self.add("c2", {"source": "call", "chat_jid": "local-calls@local", "contact_jid": "77@lid", "chat_name": "+33 6 31",
                        "timestamp": "2026-12-08T09:00:00Z"}, "Allô")
        self.db.commit()
        with mock.patch("mcp_server.load_lid_map", return_value={"77": "33631183148"}):
            result = self.call("list_messages", contact="julien")
        self.assertEqual([item["id"] for item in result["messages"]], ["c2", "c1", "n1"])

    def test_read_transcripts_resolves_aliases_and_reports_unknown(self):
        result = self.call("read_transcripts", ids=["c1", "old-n1", "missing"])["transcripts"]
        self.assertEqual([item["id"] for item in result], ["old-n1", "c1", "missing"])
        self.assertEqual(result[0]["header"], "## Julien CBD · Voice note · Dec 1, 10:00")
        self.assertEqual(result[0]["text"], "On livre le stock mardi.")
        self.assertFalse(result[2]["found"])

    def test_read_transcripts_continues_long_text_by_offset(self):
        self.add("long", {"chat_jid": JULIEN, "chat_name": "Julien CBD", "timestamp": "2026-12-08T10:00:00Z"}, "a" * 25 + "b" * 25)
        self.db.commit()
        with mock.patch.object(mcp_server, "RESPONSE_CHARS", 30):
            first = self.call("read_transcripts", ids=["long"])["transcripts"][0]
            second = self.call("read_transcripts", ids=["long"], offset=first["next_offset"])["transcripts"][0]
        self.assertEqual((first["text"], first["next_offset"]), ("a" * 25 + "b" * 5, 30))
        self.assertEqual(second["text"], "b" * 20)
        self.assertNotIn("next_offset", second)

    def test_search_finds_case_insensitive_and_scans_in_bounded_batches(self):
        result = self.call("search_transcripts", query="PRIX")
        self.assertEqual([item["id"] for item in result["results"]], ["p1", "c1"])
        self.assertIn("40 euros", result["results"][1]["excerpt"])
        with mock.patch.object(mcp_server, "SCAN_FILES", 2):
            first = self.call("search_transcripts", query="mardi")
            second = self.call("search_transcripts", query="mardi", cursor=first["next_cursor"])
        self.assertEqual((first["results"], first["scanned"], first["remaining"]), ([], 2, 1))
        self.assertEqual([item["id"] for item in second["results"]], ["n1"])

    def test_invalid_arguments_return_invalid_params(self):
        self.assertEqual(self.call("search_transcripts", query="x")["code"], -32602)
        self.assertEqual(self.call("nope")["code"], -32602)
        self.assertEqual(self.call("read_transcripts", ids=["a", "b"], offset=3)["code"], -32602)

    def test_missing_setup_is_tool_error(self):
        self.archive = Archive(self.data / "absent")
        reply = respond(self.archive, {"jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": {"name": "list_contacts", "arguments": {}}})
        self.assertTrue(reply["result"]["isError"])


class StdioTests(ArchiveFixture):
    def test_stdio_session_over_wal_database(self):
        lines = [{"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"protocolVersion": "2099-01-01", "capabilities": {}, "clientInfo": {"name": "t"}}},
                 {"jsonrpc": "2.0", "method": "notifications/initialized"},
                 {"jsonrpc": "2.0", "id": 2, "method": "tools/list"},
                 {"jsonrpc": "2.0", "id": 3, "method": "tools/call", "params": {"name": "search_transcripts", "arguments": {"query": "stock"}}},
                 {"jsonrpc": "2.0", "id": 4, "method": "resources/list"}]
        before = self.db.execute("SELECT count(*) FROM jobs").fetchone()
        for entry in (["mcp_server.py"], ["app_engine.py", "mcp"]):
            with self.subTest(entry=entry):
                process = subprocess.run([sys.executable, *entry, "--data-root", str(self.data)], cwd=ROOT,
                                         input="\n".join(json.dumps(line) for line in lines) + "\nnot json\n", capture_output=True, text=True, timeout=30)
                replies = [json.loads(line) for line in process.stdout.splitlines()]
                self.assertEqual([reply["id"] for reply in replies], [1, 2, 3, 4, None])
                self.assertEqual(replies[0]["result"]["protocolVersion"], "2025-06-18")
                self.assertEqual(len(replies[1]["result"]["tools"]), 4)
                self.assertEqual(json.loads(replies[2]["result"]["content"][0]["text"])["results"][0]["id"], "n1")
                self.assertEqual((replies[3]["error"]["code"], replies[4]["error"]["code"]), (-32601, -32700))
                self.assertEqual(self.db.execute("SELECT count(*) FROM jobs").fetchone(), before)


if __name__ == "__main__":
    unittest.main()
