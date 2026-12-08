import AppKit
import SwiftUI
import TranscriberCore

struct AgentAccessRow: View {
    let location: EngineLocation
    @State private var copied: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Agent access").font(.system(size: 12))
                Text("Let AI apps read your transcripts over MCP. Copy a terminal command, or the JSON config for Claude Desktop, Cursor and other apps. Text they read is sent to their model provider.")
                    .font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                Menu(copied == "command" ? "Copied" : "Copy command") {
                    ForEach(AgentHarness.allCases, id: \.self) { harness in
                        Button(harness.rawValue) { copy(location.setupCommand(for: harness), as: "command") }
                    }
                }.fixedSize()
                Button(copied == "json" ? "Copied" : "Copy JSON config") { copy(location.mcpConfigJSON, as: "json") }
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
