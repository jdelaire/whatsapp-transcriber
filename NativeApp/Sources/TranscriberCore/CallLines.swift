import Foundation

public struct CallLine: Equatable, Sendable {
    public let time: String
    public let speaker: String
    public let text: String
    public let isMe: Bool

    public init(time: String, speaker: String, text: String, isMe: Bool) {
        self.time = time; self.speaker = speaker; self.text = text; self.isMe = isMe
    }
}

public func parseCallLines(_ text: String, contact: String?) -> [CallLine]? {
    var result: [CallLine] = []
    for raw in text.split(separator: "\n", omittingEmptySubsequences: true) {
        let line = String(raw)
        guard let match = line.wholeMatch(of: /\[(\d{2}:\d{2})\] (.+)/) else { return nil }
        let time = String(match.1)
        let rest = String(match.2)
        let speaker: String
        if rest.hasPrefix("Me: ") { speaker = "Me" }
        else if let contact, !contact.isEmpty, rest.hasPrefix(contact + ": ") { speaker = contact }
        else if let range = rest.range(of: ": ") { speaker = String(rest[..<range.lowerBound]) }
        else { return nil }
        let body = String(rest.dropFirst(speaker.count + 2))
        result.append(CallLine(time: time, speaker: speaker, text: body, isMe: speaker == "Me"))
    }
    return result.isEmpty ? nil : result
}
