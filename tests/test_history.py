import unittest

from app_history import contact_key, kind_label, load_lid_map, message_kind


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
