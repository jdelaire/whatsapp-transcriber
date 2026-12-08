import AppKit
import SwiftUI
import TranscriberCore

struct AgentAccessRow: View {
    let location: EngineLocation
    @State private var copied: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Agent access · Copy setup").font(.system(size: 12))
                Text("Let AI apps such as Claude read your transcripts over MCP. Text they read is sent to their model provider.")
                    .font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                Button(copied == "command" ? "Copied" : "Claude Code command") { copy(location.claudeCodeCommand, as: "command") }
                Button(copied == "json" ? "Copied" : "JSON config") { copy(location.mcpConfigJSON, as: "json") }
            }.controlSize(.small)
            if !location.executable.path.hasPrefix("/Applications/") {
                Label("Move Transcriber to Applications first so this path keeps working.", systemImage: "exclamationmark.triangle")
                    .font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12).background(.quaternary.opacity(0.65), in: RoundedRectangle(cornerRadius: 8))
    }

    private func copy(_ text: String, as kind: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copied = kind
        Task {
            try? await Task.sleep(for: .seconds(2))
            if copied == kind { copied = nil }
        }
    }
}
