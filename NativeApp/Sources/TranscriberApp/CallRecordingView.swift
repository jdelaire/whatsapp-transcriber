import SwiftUI

struct CallRecordingView: View {
    let calls: CallRecordingController
    let open: (String) -> Void
    @State private var deletingID: String?
    @State private var confirmDelete = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 7) {
                Image(systemName: calls.isRecording ? "record.circle.fill" : "phone")
                    .foregroundStyle(calls.isRecording ? Color.red : Color.secondary)
                Text(calls.isRecording ? "Recording call" : "Call recording").font(.system(size: 12, weight: .semibold))
                Spacer()
                if calls.phase == .recording {
                    Text(String(format: "%02d:%02d", calls.elapsedSeconds / 60, calls.elapsedSeconds % 60))
                        .font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
                }
            }
            Toggle("Automatically record", isOn: Binding(get: { calls.automaticEnabled }, set: calls.setAutomaticEnabled))
                .toggleStyle(.switch).font(.caption)
            if calls.automaticEnabled {
                Text(calls.automaticStatus).font(.caption).foregroundStyle(.secondary)
                Text("Uses WhatsApp microphone and playback activity. Other WhatsApp audio activity may start a recording.")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            switch calls.phase {
            case .idle:
                Text("Record a WhatsApp call on this Mac. Headphones reduce echo.")
                    .font(.caption).foregroundStyle(.secondary)
                Button("Start recording", systemImage: "record.circle", action: calls.start)
                    .disabled(!calls.canStart)
            case .starting:
                HStack { ProgressView().controlSize(.small); Text("Waiting for audio access…").font(.caption) }
            case .recording:
                Text("Microphone stays recorded even when muted in WhatsApp.")
                    .font(.caption).foregroundStyle(.secondary)
                Button("Stop & transcribe", systemImage: "stop.fill") { calls.stop() }
                    .tint(.red)
            case .stopping:
                HStack { ProgressView().controlSize(.small); Text("Saving recording…").font(.caption) }
            case .transcribing:
                HStack { ProgressView().controlSize(.small); Text("Transcribing call on this Mac…").font(.caption) }
                Button("Start another recording", systemImage: "record.circle", action: calls.start).disabled(!calls.canStart)
            }
            if let transcriptID = calls.lastTranscriptID, calls.phase == .idle {
                HStack {
                    Label("Call transcript saved", systemImage: "checkmark.circle.fill")
                        .font(.caption).foregroundStyle(.green)
                    Spacer()
                    Button("Open transcript") { open(transcriptID) }
                }
            }
            if let error = calls.error {
                Text(error).font(.caption).foregroundStyle(.orange).textSelection(.enabled)
            }
            if !calls.pending.isEmpty && calls.phase == .idle {
                ForEach(calls.pending.prefix(3)) { item in
                    HStack {
                        Text(label(for: item))
                            .font(.caption).foregroundStyle(.secondary)
                            .help(item.error ?? "")
                        Spacer()
                        if item.state != "recording" && item.captureError == nil {
                            Button("Retry") { calls.retry(id: item.id) }.disabled(!calls.canStart)
                        }
                        Button("Delete", role: .destructive) { deletingID = item.id; confirmDelete = true }
                    }
                }
                Button("Show saved recordings", action: calls.showFiles).font(.caption)
            }
            if calls.phase == .idle {
                Text("Local only · Up to 59 minutes").font(.caption2).foregroundStyle(.secondary)
            }
        }
        .confirmationDialog("Delete this saved recording?", isPresented: $confirmDelete) {
            Button("Delete recording", role: .destructive) { if let deletingID { calls.discard(id: deletingID) } }
        } message: { Text("The saved audio will be permanently deleted.") }
        .buttonStyle(.bordered).controlSize(.small)
        .padding(12)
        .background(calls.isRecording ? Color.red.opacity(0.06) : Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
    }

    private func label(for item: CallRecordingItem) -> String {
        let name = item.state == "recording" ? "Interrupted recording" : item.captureError != nil ? "Failed capture" : "Saved call recording"
        guard let raw = item.startedAt, let date = try? Date(raw, strategy: .iso8601) else { return name }
        return "\(name) · \(date.formatted(date: .abbreviated, time: .shortened))"
    }
}
