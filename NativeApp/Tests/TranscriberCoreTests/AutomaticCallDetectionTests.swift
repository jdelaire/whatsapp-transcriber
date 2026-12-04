import Testing
@testable import TranscriberCore

private func armedDetector() -> AutomaticCallDetection {
    var detector = AutomaticCallDetection()
    _ = detector.update(.inactive, now: 0, recording: false, canStart: true)
    _ = detector.update(.inactive, now: 3, recording: false, canStart: true)
    return detector
}

@Test func automaticRecordingRequiresFreshIdleThenSustainedDuplex() {
    var detector = AutomaticCallDetection()
    #expect(detector.update(.duplex, now: 0, recording: false, canStart: true) == .none)
    #expect(detector.update(.duplex, now: 10, recording: false, canStart: true) == .none)
    _ = detector.update(.inactive, now: 11, recording: false, canStart: true)
    _ = detector.update(.inactive, now: 14, recording: false, canStart: true)
    #expect(detector.update(.duplex, now: 15, recording: false, canStart: true) == .none)
    #expect(detector.update(.duplex, now: 16, recording: false, canStart: true) == .none)
    #expect(detector.update(.duplex, now: 17, recording: false, canStart: true) == .start)
    #expect(detector.update(.duplex, now: 20, recording: false, canStart: true) == .none)
}

@Test func voiceNotesAndBriefDuplexDoNotStartRecording() {
    var detector = armedDetector()
    for time in 4...10 { #expect(detector.update(.output, now: Double(time), recording: false, canStart: true) == .none) }
    for time in 11...17 { #expect(detector.update(.input, now: Double(time), recording: false, canStart: true) == .none) }
    _ = detector.update(.duplex, now: 18, recording: false, canStart: true)
    _ = detector.update(.output, now: 19, recording: false, canStart: true)
    #expect(detector.update(.duplex, now: 20, recording: false, canStart: true) == .none)
}

@Test func muteAndBriefIdleDoNotEndRecording() {
    var detector = armedDetector()
    #expect(detector.update(.output, now: 4, recording: true, canStart: false) == .none)
    #expect(detector.update(.input, now: 5, recording: true, canStart: false) == .none)
    _ = detector.update(.inactive, now: 6, recording: true, canStart: false)
    #expect(detector.update(.inactive, now: 8, recording: true, canStart: false) == .none)
    _ = detector.update(.duplex, now: 9, recording: true, canStart: false)
    _ = detector.update(.inactive, now: 10, recording: true, canStart: false)
    #expect(detector.update(.inactive, now: 13, recording: true, canStart: false) == .stop)
}

@Test func manualStopSuppressesUntilConfirmedIdle() {
    var detector = armedDetector()
    detector.suppress()
    #expect(detector.update(.duplex, now: 4, recording: false, canStart: true) == .none)
    #expect(detector.update(.duplex, now: 100, recording: false, canStart: true) == .none)
    _ = detector.update(.inactive, now: 101, recording: false, canStart: true)
    _ = detector.update(.inactive, now: 104, recording: false, canStart: true)
    _ = detector.update(.duplex, now: 105, recording: false, canStart: true)
    #expect(detector.update(.duplex, now: 107, recording: false, canStart: true) == .start)
}

@Test func unknownActivityCannotStartOrRearmAndStopsAfterGrace() {
    var detector = armedDetector()
    _ = detector.update(.duplex, now: 4, recording: false, canStart: true)
    _ = detector.update(.unknown, now: 5, recording: false, canStart: true)
    #expect(detector.update(.duplex, now: 9, recording: false, canStart: true) == .none)
    _ = detector.update(.unknown, now: 10, recording: true, canStart: false)
    #expect(detector.update(.unknown, now: 14, recording: true, canStart: false) == .none)
    #expect(detector.update(.unknown, now: 15, recording: true, canStart: false) == .stop)
}

@Test func busyRecorderDoesNotConsumeNextCall() {
    var detector = armedDetector()
    #expect(detector.update(.duplex, now: 4, recording: false, canStart: false) == .none)
    #expect(detector.update(.duplex, now: 10, recording: false, canStart: true) == .none)
    #expect(detector.update(.duplex, now: 12, recording: false, canStart: true) == .start)
}

@Test func naturalHangupKeepsConfirmedIdleForQuickRedial() {
    var detector = armedDetector()
    _ = detector.update(.duplex, now: 4, recording: false, canStart: true)
    #expect(detector.update(.duplex, now: 6, recording: false, canStart: true) == .start)
    _ = detector.update(.inactive, now: 20, recording: true, canStart: false)
    #expect(detector.update(.inactive, now: 23, recording: true, canStart: false) == .stop)
    _ = detector.update(.duplex, now: 24, recording: false, canStart: true)
    #expect(detector.update(.duplex, now: 26, recording: false, canStart: true) == .start)
}
