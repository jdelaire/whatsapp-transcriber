import Foundation
import Testing
@testable import TranscriberCore

@Test func claudeCodeCommandQuotesBundlePathAndKeepsDataRoot() {
    let location = EngineLocation(bundle: URL(fileURLWithPath: "/Applications/Bob's Apps/Transcriber.app"), dataRoot: URL(fileURLWithPath: "/tmp/data root"))
    #expect(location.claudeCodeCommand == "claude mcp add --scope user transcriber -- '/Applications/Bob'\\''s Apps/Transcriber.app/Contents/Helpers/Engine.app/Contents/MacOS/WAEngine' mcp --data-root '/tmp/data root'")
}

@Test func mcpConfigJSONNamesEngineAndMcpArguments() throws {
    let location = EngineLocation(bundle: URL(fileURLWithPath: "/Applications/Transcriber.app"))
    let config = try JSONSerialization.jsonObject(with: Data(location.mcpConfigJSON.utf8)) as? [String: [String: [String: Any]]]
    let server = try #require(config?["mcpServers"]?["transcriber"])
    #expect(server["command"] as? String == "/Applications/Transcriber.app/Contents/Helpers/Engine.app/Contents/MacOS/WAEngine")
    #expect(server["args"] as? [String] == ["mcp"])
    #expect(location.claudeCodeCommand.hasSuffix("/Applications/Transcriber.app/Contents/Helpers/Engine.app/Contents/MacOS/WAEngine mcp"))
}
