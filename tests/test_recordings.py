import array
import json
import sqlite3
import tempfile
import unittest
import uuid
import wave
from pathlib import Path
from unittest.mock import Mock

import transcriber
from app_recordings import call_contact, list_recordings, process_recording, recording_path, speaker_transcript
from app_summaries import display_title


class RecordingTests(unittest.TestCase):
    def setUp(self):
        transcriber.STOP.clear()
        self.addCleanup(transcriber.STOP.clear)
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.data = Path(temporary.name)
        self.identifier = str(uuid.uuid4())
        self.folder = self.data / "recordings" / self.identifier
        self.folder.mkdir(parents=True)
        self.config = {"data": str(self.data), "output": str(self.data / "transcripts")}
        self.manifest = {"id": self.identifier, "state": "ready", "started_at": "2026-12-04T00:00:00Z", "duration": 0.001, "remote_offset": 0, "microphone_offset": 0}
        self.save()
        self.audio("remote", [1000] * 16)
        self.audio("microphone", [2000] * 16)

    def save(self):
        (self.folder / "manifest.json").write_text(json.dumps(self.manifest))

    def audio(self, name, samples):
        with wave.open(str(self.folder / (name + ".wav")), "wb") as output:
            output.setparams((1, 2, 16000, 0, "NONE", "not compressed"))
            output.writeframes(array.array("h", samples).tobytes())

    def processor(self):
        lines = {"remote.wav": [(0, 0.001, "Call transcript")], "microphone.wav": [(0, 0.001, "Salut")]}
        return Mock(segments=Mock(side_effect=lambda path: lines[Path(path).name]))

    def test_transcript_labels_speakers_in_time_order_and_drops_echo(self):
        caller = [(0.0, 2.0, "Julien", "Tu es où maintenant mon ami ?"), (5.0, 6.0, "Julien", "Ok.")]
        me = [(0.4, 2.2, "Me", "Tu es où maintenant, mon ami"), (2.5, 3.0, "Me", "Ok."), (3.2, 4.0, "Me", "À la maison.")]
        self.assertEqual(speaker_transcript(caller, me),
                         "[00:00] Julien: Tu es où maintenant mon ami ?\n[00:02] Me: Ok. À la maison.\n[00:05] Julien: Ok.")

    def test_silent_spans_and_non_speech_markers_are_skipped(self):
        self.audio("microphone", [0] * 8 + [2000] * 8)
        self.manifest["microphone_offset"] = 0.5
        self.manifest["duration"] = 1
        self.save()
        lines = {"remote.wav": [(0, 0.001, "[Music]"), (0, 0.001, "Sous-titres réalisés par la communauté d'Amara.org"), (0, 0.001, "Allô")],
                 "microphone.wav": [(0, 0.0004, "Allô"), (0.0005, 0.001, "Tu peux activer les sous-titres ?")]}
        result = process_recording(self.config, self.identifier, Mock(segments=Mock(side_effect=lambda path: lines[Path(path).name])))
        self.assertTrue(Path(result["output"]).read_text().endswith("[00:00] Caller: Allô\n[00:00] Me: Tu peux activer les sous-titres ?\n"))

    def test_call_uses_nearest_whatsapp_call_event_for_name_and_title(self):
        store = self.data / "store"
        store.mkdir()
        with sqlite3.connect(store / "wacli.db") as db:
            db.execute("CREATE TABLE call_events (call_id TEXT, chat_jid TEXT, chat_name TEXT, sender_name TEXT, media TEXT, event_type TEXT, reason TEXT, duration_secs INTEGER DEFAULT 0, ts INTEGER)")
            start = int(transcriber.timestamp(self.manifest["started_at"]))
            db.executemany("INSERT INTO call_events VALUES (?,?,?,?,?,?,?,0,?)", [
                ("a", "1@s.whatsapp.net", "Old", None, "audio", "offer", None, start - 900),
                ("b", "2@s.whatsapp.net", "Julien CBD", None, "video", "offer", None, start - 10),
                ("b", "me@s.whatsapp.net", "Me", "Julien CBD", "audio", "accept", None, start - 2),
                ("c", "3@s.whatsapp.net", "Bob", None, "audio", "offer", None, start + 5)])
        self.config["store"] = str(store)
        self.assertEqual(call_contact(self.config, self.manifest["started_at"]), {"name": "Julien CBD", "media": "video", "jid": "2@s.whatsapp.net"})
        with sqlite3.connect(store / "wacli.db") as db:
            db.execute("DELETE FROM call_events WHERE event_type='accept'")
        self.assertIsNone(call_contact(self.config, self.manifest["started_at"]))
        with sqlite3.connect(store / "wacli.db") as db:
            db.execute("INSERT INTO call_events VALUES ('b','2@s.whatsapp.net','Julien CBD',NULL,NULL,'terminate','accepted_elsewhere',0,?)", (start,))
        result = process_recording(self.config, self.identifier, self.processor())
        self.assertIn("] Julien CBD: Call transcript", Path(result["output"]).read_text())
        with sqlite3.connect(self.data / "jobs.sqlite") as db:
            message = json.loads(db.execute("SELECT message FROM jobs").fetchone()[0])
        self.assertEqual(message["contact_jid"], "2@s.whatsapp.net")
        self.assertEqual(display_title(message), "Julien CBD - Video call")
        self.assertEqual(display_title({"source": "call", "chat_name": "WhatsApp call"}), "WhatsApp - Call")
        self.assertEqual(display_title({"chat_name": "Alice", "media_type": "audio"}), "Alice - Voice note")

    def test_no_recognized_speech_keeps_recording_for_retry(self):
        with self.assertRaisesRegex(ValueError, "No speech"):
            process_recording(self.config, self.identifier, Mock(segments=Mock(return_value=[])))
        self.assertTrue((self.folder / "remote.wav").is_file())

    def test_success_creates_complete_local_job_and_removes_audio_idempotently(self):
        processor = self.processor()
        result = process_recording(self.config, self.identifier, processor)
        self.assertFalse(self.folder.exists())
        self.assertIn("Call transcript", Path(result["output"]).read_text())
        self.assertEqual(process_recording(self.config, self.identifier, processor), result)
        self.assertEqual(processor.segments.call_count, 2)
        with sqlite3.connect(self.data / "jobs.sqlite") as db:
            rows = db.execute("SELECT state,message FROM jobs").fetchall()
        self.assertEqual(len(rows), 1)
        self.assertEqual(rows[0][0], "complete")
        self.assertEqual(json.loads(rows[0][1])["source"], "call")

    def test_failure_retains_streams_and_explicit_retry_succeeds(self):
        with self.assertRaisesRegex(ValueError, "model unavailable"):
            process_recording(self.config, self.identifier, Mock(segments=Mock(side_effect=ValueError("model unavailable"))))
        self.assertTrue((self.folder / "remote.wav").is_file())
        self.assertEqual(list_recordings(self.data)["recordings"][0]["state"], "failed")
        result = process_recording(self.config, self.identifier, self.processor())
        self.assertTrue(Path(result["output"]).is_file())

    def test_saved_transcript_recovers_after_crash_before_database_commit(self):
        message = {"chat_jid": "local-calls@local", "msg_id": self.identifier, "timestamp": self.manifest["started_at"]}
        destination = transcriber.output_path(self.config["output"], message)
        transcriber.atomic_text(destination, "Saved call\n")
        self.manifest["state"] = "processing"
        self.save()
        self.assertEqual(list_recordings(self.data)["recordings"][0]["state"], "ready")
        processor = self.processor()
        result = process_recording(self.config, self.identifier, processor)
        processor.segments.assert_not_called()
        self.assertEqual(Path(result["output"]).read_text(), "Saved call\n")

    def test_rejects_paths_and_symlinked_stream_without_reading_target(self):
        with self.assertRaises(ValueError):
            recording_path(self.data, "../outside")
        target = self.data / "private.wav"
        (self.folder / "remote.wav").rename(target)
        (self.folder / "remote.wav").symlink_to(target)
        with self.assertRaisesRegex(ValueError, "Invalid recording file"):
            process_recording(self.config, self.identifier, self.processor())
        self.assertTrue(target.exists())

    def test_recording_and_empty_stream_never_transcribe(self):
        self.manifest["state"] = "recording"
        self.save()
        processor = self.processor()
        with self.assertRaisesRegex(ValueError, "Stop recording"):
            process_recording(self.config, self.identifier, processor)
        self.manifest["state"] = "ready"
        self.save()
        self.audio("microphone", [])
        with self.assertRaisesRegex(ValueError, "Both recording streams"):
            process_recording(self.config, self.identifier, processor)
        processor.segments.assert_not_called()

    def test_capture_failure_cannot_be_retried_as_a_complete_call(self):
        self.manifest["capture_error"] = "Microphone disconnected"
        self.save()
        processor = self.processor()
        with self.assertRaisesRegex(ValueError, "Microphone disconnected"):
            process_recording(self.config, self.identifier, processor)
        processor.segments.assert_not_called()
        self.assertTrue((self.folder / "remote.wav").exists())

    def test_silent_whatsapp_track_cannot_publish_microphone_only_call(self):
        self.audio("remote", [0] * 16)
        processor = self.processor()
        with self.assertRaisesRegex(ValueError, "No WhatsApp audio"):
            process_recording(self.config, self.identifier, processor)
        processor.segments.assert_not_called()
        self.assertTrue(list_recordings(self.data)["recordings"][0]["capture_error"])
        self.assertTrue((self.folder / "microphone.wav").exists())

    def test_cancellation_retains_recording(self):
        transcriber.STOP.set()
        with self.assertRaises(InterruptedError):
            process_recording(self.config, self.identifier, self.processor())
        self.assertTrue((self.folder / "microphone.wav").exists())
