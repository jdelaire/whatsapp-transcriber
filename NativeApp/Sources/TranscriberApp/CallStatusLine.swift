import SwiftUI
import TranscriberCore

struct CallStatusLine: View {
    let model: AppModel
    private var calls: CallRecordingController { model.calls }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            if calls.isRecording { recording } else { idle }
            if let transcriptID = calls.lastTranscriptID, calls.phase == .idle {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    Text("Call transcript saved").foregroundStyle(.secondary)
                    Spacer()
                    Button("Open") { model.openTranscript(id: transcriptID) }.buttonStyle(.link)
                }.font(.caption)
            }
            if let error = calls.error {
                Text(error).font(.caption).foregroundStyle(.orange).lineLimit(2).textSelection(.enabled)
            }
            if !calls.pending.isEmpty && calls.phase == .idle {
                Button {
                    model.route = .recordings
                } label: {
                    HStack(spacing: 4) {
                        Text(calls.pending.count == 1 ? "1 saved recording needs attention" : "\(calls.pending.count) saved recordings need attention")
                        Image(systemName: "chevron.right").font(.caption2)
                    }
                }.buttonStyle(.link).font(.caption)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(calls.isRecording ? Color.red.opacity(0.07) : Color.clear)
    }

    private var idle: some View {
        HStack(spacing: 8) {
            Image(systemName: calls.automaticEnabled ? "phone.badge.waveform" : "phone").font(.caption).foregroundStyle(.secondary)
            Group {
                if calls.phase == .transcribing {
                    HStack(spacing: 5) { ProgressView().controlSize(.mini); Text("Transcribing call…") }
                } else {
                    Text(calls.automaticEnabled ? "Auto-record on" : "Auto-record off")
                }
            }.font(.caption).foregroundStyle(.secondary).lineLimit(1)
            .help(calls.automaticEnabled ? calls.automaticStatus : "Turn on to record WhatsApp calls on this Mac automatically")
            Spacer(minLength: 4)
            Button("Record", systemImage: "record.circle", action: calls.start)
                .controlSize(.small).disabled(!calls.canStart)
                .help("Record a WhatsApp call on this Mac now")
            Toggle("Auto-record calls", isOn: Binding(get: { calls.automaticEnabled }, set: calls.setAutomaticEnabled))
                .toggleStyle(.switch).controlSize(.mini).labelsHidden()
                .help("Automatically record WhatsApp calls on this Mac")
        }
    }

    private var recording: some View {
        HStack(spacing: 8) {
            Circle().fill(.red).frame(width: 8, height: 8)
            Text(calls.phase == .recording ? "Recording call" : calls.phase == .stopping ? "Saving recording…" : "Starting…")
                .font(.system(size: 12, weight: .medium))
            if calls.phase == .recording {
                Text(String(format: "%02d:%02d", calls.elapsedSeconds / 60, calls.elapsedSeconds % 60))
                    .font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
            }
            Spacer()
            if calls.phase == .recording {
                Button("Stop & transcribe", systemImage: "stop.fill") { calls.stop() }
                    .controlSize(.small).tint(.red)
            } else {
                ProgressView().controlSize(.small)
            }
        }
    }
}
