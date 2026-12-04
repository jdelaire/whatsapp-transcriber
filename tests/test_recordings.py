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
from app_recordings import list_recordings, mix_recording, process_recording, recording_path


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
        def save(source, destination, header):
            transcriber.atomic_text(destination, header + "Call transcript\n")
            return destination
        return Mock(transcribe=Mock(side_effect=save))

    def test_mix_preserves_offsets_and_clips_overlapping_samples(self):
        self.audio("remote", [30000, -30000, 7, 8])
        self.audio("microphone", [-30000, 30000, 9])
        self.manifest["microphone_offset"] = 1 / 16000
        output = self.folder / "mixed.wav"
        mix_recording(self.folder, self.manifest, output)
        with wave.open(str(output), "rb") as reader:
            self.assertEqual(list(array.array("h", reader.readframes(10))), [30000, -32768, 30007, 17])

    def test_success_creates_complete_local_job_and_removes_audio_idempotently(self):
        processor = self.processor()
        result = process_recording(self.config, self.identifier, processor)
        self.assertFalse(self.folder.exists())
        self.assertIn("Call transcript", Path(result["output"]).read_text())
        self.assertEqual(process_recording(self.config, self.identifier, processor), result)
        self.assertEqual(processor.transcribe.call_count, 1)
        with sqlite3.connect(self.data / "jobs.sqlite") as db:
            rows = db.execute("SELECT state,message FROM jobs").fetchall()
        self.assertEqual(len(rows), 1)
        self.assertEqual(rows[0][0], "complete")
        self.assertEqual(json.loads(rows[0][1])["source"], "call")

    def test_failure_retains_streams_and_explicit_retry_succeeds(self):
        with self.assertRaisesRegex(ValueError, "model unavailable"):
            process_recording(self.config, self.identifier, Mock(transcribe=Mock(side_effect=ValueError("model unavailable"))))
        self.assertTrue((self.folder / "remote.wav").is_file())
        self.assertEqual(list_recordings(self.data)["recordings"][0]["state"], "failed")
        self.assertFalse((self.folder / "mixed.wav").exists())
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
        processor.transcribe.assert_not_called()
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
        processor.transcribe.assert_not_called()

    def test_capture_failure_cannot_be_retried_as_a_complete_call(self):
        self.manifest["capture_error"] = "Microphone disconnected"
        self.save()
        processor = self.processor()
        with self.assertRaisesRegex(ValueError, "Microphone disconnected"):
            process_recording(self.config, self.identifier, processor)
        processor.transcribe.assert_not_called()
        self.assertTrue((self.folder / "remote.wav").exists())

    def test_silent_whatsapp_track_cannot_publish_microphone_only_call(self):
        self.audio("remote", [0] * 16)
        processor = self.processor()
        with self.assertRaisesRegex(ValueError, "No WhatsApp audio"):
            process_recording(self.config, self.identifier, processor)
        processor.transcribe.assert_not_called()
        self.assertTrue(list_recordings(self.data)["recordings"][0]["capture_error"])
        self.assertTrue((self.folder / "microphone.wav").exists())

    def test_cancellation_retains_recording(self):
        transcriber.STOP.set()
        with self.assertRaises(InterruptedError):
            process_recording(self.config, self.identifier, self.processor())
        self.assertTrue((self.folder / "microphone.wav").exists())
