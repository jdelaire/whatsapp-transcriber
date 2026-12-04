import AppKit
import AVFoundation
import Observation
import TranscriberCore

struct CallRecordingItem: Decodable, Identifiable, Sendable {
    let id: String
    let state: String
    let error: String?
    var captureError: String? = nil

    enum CodingKeys: String, CodingKey { case id, state, error; case captureError = "capture_error" }
}

private struct CallRecordingList: Decodable { let recordings: [CallRecordingItem] }
private struct CallResponse<Value: Decodable>: Decodable { let ok: Bool?; let data: Value?; let message: String? }

enum CallRecordingPhase { case idle, starting, recording, stopping, transcribing }

@MainActor @Observable
final class CallRecordingController {
    var phase = CallRecordingPhase.idle
    var startedAt: Date?
    var elapsedSeconds = 0
    var error: String?
    var pending: [CallRecordingItem] = []
    var modelReady = false
    var canStart: Bool { modelReady && phase == .idle && !shuttingDown }
    var isRecording: Bool { [.starting, .recording, .stopping].contains(phase) }
    private let location: EngineLocation
    private let root: URL
    private let preview: Bool
    private let recorder = CallAudioRecorder()
    private var task: Task<Void, Never>?
    private var ticker: Task<Void, Never>?
    private var process: EngineProcess?
    private var shuttingDown = false
    var completed: (() async -> Void)?
    private var sleepObserver: NSObjectProtocol?
    private var audioObserver: NSObjectProtocol?

    init(location: EngineLocation, preview: Bool) {
        self.location = location
        self.preview = preview
        root = (location.dataRoot ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/WhatsAppTranscriber"))
            .appendingPathComponent("recordings", isDirectory: true)
        sleepObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.stop(reason: "Recording stopped because this Mac is going to sleep.") }
        }
        audioObserver = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.stop(reason: "Recording stopped because the audio device changed.") }
        }
    }

    func start() {
        guard canStart else { return }
        error = nil
        if preview { setPreviewPhase(.recording); return }
        phase = .starting
        task = Task {
            do {
                guard await CallAudioRecorder.requestMicrophone() else {
                    throw EngineError.message("Allow microphone access for Transcriber in System Settings → Privacy & Security → Microphone.")
                }
                try Task.checkCancellation()
                _ = try await recorder.start(in: root)
                if shuttingDown || Task.isCancelled { _ = try? await recorder.stop(); phase = .idle; return }
                startedAt = Date()
                elapsedSeconds = 0
                phase = .recording
                startTimer()
            } catch {
                self.error = error.localizedDescription
                phase = .idle
                await refreshPending()
            }
        }
    }

    private func startTimer() {
        ticker = Task {
            var previous: (Int64, Int64) = (0, 0)
            var stalled = 0
            while !Task.isCancelled && phase == .recording {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, phase == .recording else { return }
                elapsedSeconds = Int(Date().timeIntervalSince(startedAt ?? Date()))
                let state = await recorder.status()
                if let failure = state.error { stop(reason: failure); return }
                if state.remoteFrames == previous.0 || state.microphoneFrames == previous.1 { stalled += 1 } else { stalled = 0 }
                previous = (state.remoteFrames, state.microphoneFrames)
                if stalled >= 10 { stop(reason: "Recording stopped because an audio source became unavailable."); return }
                if elapsedSeconds >= 3540 { stop(reason: "Recording stopped at the 59-minute limit."); return }
            }
        }
    }

    func stop(reason: String? = nil) {
        guard phase == .recording else { return }
        ticker?.cancel()
        phase = .stopping
        if preview { phase = .transcribing; return }
        task = Task {
            do {
                let id = try await recorder.stop(reason: reason)
                phase = .idle
                if let reason { error = reason }
                if let id, !shuttingDown { await transcribe(id: id) }
            } catch {
                self.error = error.localizedDescription
                phase = .idle
            }
            await refreshPending()
        }
    }

    func refreshPending() async {
        guard !preview, !shuttingDown else { return }
        let process = EngineProcess(location: location, command: "call-list")
        do {
            let data = try await Task.detached(priority: .utility) { try process.collect() }.value
            let result = try JSONDecoder().decode(CallResponse<CallRecordingList>.self, from: data)
            if result.ok == true { pending = result.data?.recordings ?? [] }
        } catch { self.error = error.localizedDescription }
    }

    func resumeSaved() {
        guard task == nil else { return }
        task = Task { await processSaved() }
    }

    private func processSaved() async {
        guard !preview else { return }
        await refreshPending()
        for item in pending where ["ready", "processing"].contains(item.state) {
            guard phase == .idle, modelReady, !shuttingDown else { break }
            await transcribe(id: item.id)
        }
        await refreshPending()
    }

    func retry(id: String) {
        guard canStart else { return }
        phase = .transcribing
        task = Task { await transcribe(id: id); await refreshPending() }
    }

    private func transcribe(id: String) async {
        phase = .transcribing
        let process = EngineProcess(location: location, command: "call-process", extra: ["--input", id])
        self.process = process
        let message = CallProcessResult()
        do {
            let result = try await Task.detached(priority: .utility) {
                try process.stream { event in
                    if event.event == "error" { message.set(event.message ?? "Call transcription failed.") }
                }
            }.value
            if result != 0 { throw EngineError.message(message.value ?? "Call transcription stopped. Your recording is saved; retry when ready.") }
            if !shuttingDown { await completed?() }
        } catch { if !shuttingDown { self.error = error.localizedDescription } }
        self.process = nil
        phase = .idle
    }

    func discard(id: String) {
        guard phase == .idle, UUID(uuidString: id) != nil else { return }
        do {
            try FileManager.default.removeItem(at: root.appendingPathComponent(id, isDirectory: true))
            pending.removeAll { $0.id == id }
            error = nil
        } catch { self.error = error.localizedDescription }
    }

    func showFiles() {
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        NSWorkspace.shared.open(root)
    }

    func shutdown() async {
        shuttingDown = true
        ticker?.cancel()
        task?.cancel()
        if let process { await Task.detached { process.stop() }.value }
        await task?.value
        if isRecording { _ = try? await recorder.stop(reason: "Recording saved when Transcriber quit.") }
        phase = .idle
        if let sleepObserver { NSWorkspace.shared.notificationCenter.removeObserver(sleepObserver) }
        if let audioObserver { NotificationCenter.default.removeObserver(audioObserver) }
    }

    func setPreviewPhase(_ phase: CallRecordingPhase) {
        guard preview else { return }
        modelReady = true
        self.phase = phase
        startedAt = Date().addingTimeInterval(-83)
        elapsedSeconds = 83
    }
}

private final class CallProcessResult: @unchecked Sendable {
    private let lock = NSLock()
    private var message: String?
    var value: String? { lock.withLock { message } }
    func set(_ value: String) { lock.withLock { message = value } }
}
