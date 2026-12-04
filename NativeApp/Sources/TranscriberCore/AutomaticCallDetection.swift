import Foundation

public enum WhatsAppAudioActivity: Sendable {
    case unknown, inactive, input, output, duplex
}

public enum AutomaticCallAction: Equatable, Sendable { case none, start, stop }

public struct AutomaticCallDetection: Sendable {
    private var idleSince: TimeInterval?
    private var duplexSince: TimeInterval?
    private var unknownSince: TimeInterval?
    private var armed = false
    private var consumed = false

    public init() {}

    public mutating func suppress() {
        consumed = true
        armed = false
        duplexSince = nil
        idleSince = nil
    }

    public mutating func update(_ activity: WhatsAppAudioActivity, now: TimeInterval,
                                recording: Bool, canStart: Bool) -> AutomaticCallAction {
        if activity == .unknown {
            idleSince = nil
            duplexSince = nil
            armed = false
            if unknownSince == nil { unknownSince = now }
            if recording && now - (unknownSince ?? now) >= 5 { consumed = true; return .stop }
            return .none
        }
        unknownSince = nil
        if activity == .inactive {
            duplexSince = nil
            if idleSince == nil { idleSince = now }
            if now - (idleSince ?? now) >= 3 {
                armed = true
                consumed = false
                if recording { return .stop }
            }
            return .none
        }
        idleSince = nil
        guard activity == .duplex else { duplexSince = nil; return .none }
        guard armed, !consumed, !recording, canStart else { duplexSince = nil; return .none }
        if duplexSince == nil { duplexSince = now }
        if now - (duplexSince ?? now) >= 2 {
            consumed = true
            armed = false
            return .start
        }
        return .none
    }
}
