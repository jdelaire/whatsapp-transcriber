import SwiftUI
import TranscriberCore

struct CallConversationView: View {
    let lines: [CallLine]

    var body: some View {
        VStack(spacing: 6) {
            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                VStack(alignment: line.isMe ? .trailing : .leading, spacing: 2) {
                    Text("\(line.speaker) · \(line.time)").font(.caption2).foregroundStyle(.secondary)
                    Text(line.text)
                        .font(.system(size: 13))
                        .foregroundStyle(line.isMe ? Color.white : Color.primary)
                        .textSelection(.enabled)
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(line.isMe ? Color.accentColor : Color.secondary.opacity(0.18), in: RoundedRectangle(cornerRadius: 12))
                }
                .frame(maxWidth: 290, alignment: line.isMe ? .trailing : .leading)
                .frame(maxWidth: .infinity, alignment: line.isMe ? .trailing : .leading)
            }
        }
    }
}
