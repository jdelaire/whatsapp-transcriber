import Foundation
import Testing
@testable import TranscriberCore

@Test func claudeCodeCommandQuotesBundlePathAndKeepsDataRoot() {
    let location = EngineLocation(bundle: URL(fileURLWithPath: "/Applications/Bob's Apps/Transcriber.app"), dataRoot: URL(fileURLWithPath: "/tmp/data root"))
    #expect(location.setupCommand(for: .claudeCode) == "claude mcp add --scope user transcriber -- '/Applications/Bob'\\''s Apps/Transcriber.app/Contents/Helpers/Engine.app/Contents/MacOS/WAEngine' mcp --data-root '/tmp/data root'")
}

@Test func mcpConfigJSONNamesEngineAndMcpArguments() throws {
    let location = EngineLocation(bundle: URL(fileURLWithPath: "/Applications/Transcriber.app"))
    let config = try JSONSerialization.jsonObject(with: Data(location.mcpConfigJSON.utf8)) as? [String: [String: [String: Any]]]
    let server = try #require(config?["mcpServers"]?["transcriber"])
    #expect(server["command"] as? String == "/Applications/Transcriber.app/Contents/Helpers/Engine.app/Contents/MacOS/WAEngine")
    #expect(server["args"] as? [String] == ["mcp"])
}

@Test func harnessCommandsUseEachCLISyntax() {
    let engine = "/Applications/Transcriber.app/Contents/Helpers/Engine.app/Contents/MacOS/WAEngine"
    let location = EngineLocation(bundle: URL(fileURLWithPath: "/Applications/Transcriber.app"))
    #expect(location.setupCommand(for: .codex) == "codex mcp add transcriber -- \(engine) mcp")
    #expect(location.setupCommand(for: .gemini) == "gemini mcp add --scope user transcriber \(engine) mcp")
    #expect(location.setupCommand(for: .vsCode) == "code --add-mcp '{\"args\":[\"mcp\"],\"command\":\"\(engine)\",\"name\":\"transcriber\"}'")
    let isolated = EngineLocation(bundle: URL(fileURLWithPath: "/Applications/Transcriber.app"), dataRoot: URL(fileURLWithPath: "/tmp/d"))
    #expect(isolated.setupCommand(for: .gemini).hasSuffix("WAEngine mcp -- --data-root /tmp/d"))
}

@Test func installedInSystemOrUserApplications() {
    let home = URL(fileURLWithPath: "/Users/me")
    #expect(EngineLocation(bundle: URL(fileURLWithPath: "/Applications/Transcriber.app")).isInstalled(home: home))
    #expect(EngineLocation(bundle: URL(fileURLWithPath: "/Users/me/Applications/Transcriber.app")).isInstalled(home: home))
    #expect(!EngineLocation(bundle: URL(fileURLWithPath: "/Users/me/Downloads/Transcriber.app")).isInstalled(home: home))
}
