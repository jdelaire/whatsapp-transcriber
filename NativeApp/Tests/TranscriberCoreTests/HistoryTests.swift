import Foundation
import Testing
@testable import TranscriberCore

private let snapshotJSON = """
{"schema_version": 1, "configured": true, "authenticated": true, "paused": false, "model_ready": true, "worker_alive": true,
 "connection": "connected", "processing": false, "counts": {}, "model_path": "", "output_folder": "", "migration_needed": false,
 "migration_phase": "none",
 "recent": [{"id": "n1", "title": "Julien CBD - Voice note", "timestamp": "2026-12-07T10:02:12Z", "text": "Salut", "path": "/t/n1.txt",
             "contact_key": "1@s.whatsapp.net", "kind": "voice_note", "duration": null, "before_ids": ["n0"]}],
 "people": [{"key": "1@s.whatsapp.net", "name": "Julien CBD", "count": 4, "calls": 1, "notes": 3, "latest": "2026-12-07T10:12:52Z"}]}
"""

@Test func snapshotDecodesPeopleAndOlderPayloads() throws {
    let state = try engineDecoder().decode(EngineSnapshot.self, from: Data(snapshotJSON.utf8))
    #expect(state.people == [Person(key: "1@s.whatsapp.net", name: "Julien CBD", count: 4, calls: 1, notes: 3, latest: "2026-12-07T10:12:52Z")])
    #expect(state.recent[0].beforeIDs == ["n0"])
    #expect(state.recent[0].contactKey == "1@s.whatsapp.net")
    #expect(state.recent[0].kind == "voice_note")
    let older = snapshotJSON.replacingOccurrences(of: #""contact_key": "1@s.whatsapp.net", "kind": "voice_note", "duration": null, "before_ids": ["n0"]"#, with: #""x": 0"#)
        .replacingOccurrences(of: #""people": [{"key": "1@s.whatsapp.net", "name": "Julien CBD", "count": 4, "calls": 1, "notes": 3, "latest": "2026-12-07T10:12:52Z"}]"#, with: #""unused": 0"#)
    #expect(!older.contains("before_ids") && !older.contains("people"))
    let legacy = try engineDecoder().decode(EngineSnapshot.self, from: Data(older.utf8))
    #expect(legacy.people.isEmpty)
    #expect(legacy.recent[0].beforeIDs.isEmpty)
    #expect(legacy.recent[0].kind == nil)
}

@Test func transcriptDetailDecodesKindAndContact() throws {
    let json = #"{"id": "c", "title": "t", "timestamp": "2026-12-07T10:12:52Z", "path": "/p", "text": "x", "source_hash": null, "summary": {"state": "pending"}, "kind": "call", "contact_name": "Julien CBD"}"#
    let detail = try engineDecoder().decode(TranscriptDetail.self, from: Data(json.utf8))
    #expect(detail.kind == "call")
    #expect(detail.contactName == "Julien CBD")
}

@Test func parsesLabelledCallLines() {
    let lines = parseCallLines("[00:00] Julien CBD: Ça va ?\n[00:01] Me: Oui", contact: "Julien CBD")
    #expect(lines == [CallLine(time: "00:00", speaker: "Julien CBD", text: "Ça va ?", isMe: false),
                      CallLine(time: "00:01", speaker: "Me", text: "Oui", isMe: true)])
}

@Test func speakerWithColonUsesKnownContactName() {
    let lines = parseCallLines("[00:03] Dr: Smith: Bonjour: oui", contact: "Dr: Smith")
    #expect(lines == [CallLine(time: "00:03", speaker: "Dr: Smith", text: "Bonjour: oui", isMe: false)])
}

@Test func unlabelledTranscriptReturnsNil() {
    #expect(parseCallLines("- Ça va ? - J'entends, ouais.\nOuais, et au final.", contact: "Julien CBD") == nil)
    #expect(parseCallLines("", contact: "Julien CBD") == nil)
}
