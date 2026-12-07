import AppKit
import AVFoundation
import Observation
import TranscriberCore

struct CallRecordingItem: Decodable, Identifiable, Sendable {
    let id: String
    let state: String
    let error: String?
    var captureError: String? = nil
    var startedAt: String? = nil

    enum CodingKeys: String, CodingKey { case id, state, error; case captureError = "capture_error"; case startedAt = "started_at" }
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
    private(set) var lastTranscriptID: String?
    private var currentRecordingID: String?
    var pending: [CallRecordingItem] = []
    var modelReady = false
    var canStart: Bool { modelReady && (phase == .idle || phase == .transcribing) && !shuttingDown }
    private(set) var automaticEnabled = false
    private(set) var automaticStatus = "Automatic recording is off"
    private(set) var automaticRecording = false
    var isRecording: Bool { [.starting, .recording, .stopping].contains(phase) }
    private let location: EngineLocation
    private let root: URL
    private let preview: Bool
    private let recorder = CallAudioRecorder()
    private var task: Task<Void, Never>?
    private var ticker: Task<Void, Never>?
    private var process: EngineProcess?
    private var processingTask: Task<Void, Never>?
    private var recoveryTask: Task<Void, Never>?
    private var queuedIDs: [String] = []
    private var processingID: String?
    private var automaticMonitor: Task<Void, Never>?
    private var detection = AutomaticCallDetection()
    private var automaticGeneration = UUID()
    private let persistPreference: Bool
    private var shuttingDown = false
    var completed: (() async -> Void)?
    private var sleepObserver: NSObjectProtocol?
    private var audioObserver: NSObjectProtocol?

    init(location: EngineLocation, preview: Bool) {
        self.location = location
        self.preview = preview
        persistPreference = !preview && location.dataRoot == nil
        automaticEnabled = persistPreference && UserDefaults.standard.bool(forKey: "automaticCallRecording")
        root = (location.dataRoot ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/WhatsAppTranscriber"))
            .appendingPathComponent("recordings", isDirectory: true)
        sleepObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.stop(reason: "Recording stopped because this Mac is going to sleep.") }
        }
        audioObserver = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in await self?.audioConfigurationChanged() }
        }
    }

    func start() { beginRecording(automatically: false) }

    private func audioConfigurationChanged() async {
        guard phase == .recording, let startedAt else { return }
        try? await Task.sleep(for: .seconds(1.5))
        guard phase == .recording, self.startedAt == startedAt else { return }
        let activity = await Task.detached { CallAudioRecorder.whatsAppActivity() }.value
        guard phase == .recording, self.startedAt == startedAt else { return }
        stop(reason: activity == .inactive ? nil : "Recording stopped because the audio device changed.")
    }

    private func beginRecording(automatically: Bool) {
        guard canStart else { return }
        automaticRecording = automatically
        let generation = automaticGeneration
        error = nil
        lastTranscriptID = nil
        currentRecordingID = nil
        if preview { setPreviewPhase(.recording); return }
        phase = .starting
        task = Task {
            do {
                guard await CallAudioRecorder.requestMicrophone() else {
                    throw EngineError.message("Allow microphone access for Transcriber in System Settings → Privacy & Security → Microphone.")
                }
                try Task.checkCancellation()
                if automatically {
                    let activity = await Task.detached { CallAudioRecorder.whatsAppActivity() }.value
                    try Task.checkCancellation()
                    guard !shuttingDown, automaticEnabled, automaticGeneration == generation, activity == .duplex else {
                        automaticRecording = false
                        phase = processingID == nil ? .idle : .transcribing
                        return
                    }
                }
                _ = try await recorder.start(in: root)
                if shuttingDown || Task.isCancelled || (automatically && (!automaticEnabled || automaticGeneration != generation)) {
                    try? await recorder.discard()
                    automaticRecording = false
                    phase = processingID == nil ? .idle : .transcribing
                    await refreshPending()
                    return
                }
                startedAt = Date()
                elapsedSeconds = 0
                phase = .recording
                startTimer()
            } catch {
                self.error = error.localizedDescription
                automaticRecording = false
                phase = processingID == nil ? .idle : .transcribing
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

    func stop(reason: String? = nil, suppressAutomatic: Bool = true) {
        if suppressAutomatic { detection.suppress() }
        automaticGeneration = UUID()
        if phase == .starting && automaticRecording { task?.cancel(); return }
        guard phase == .recording else { return }
        automaticRecording = false
        ticker?.cancel()
        phase = .stopping
        if preview { phase = .transcribing; return }
        task = Task {
            do {
                let id = try await recorder.stop(reason: reason)
                phase = processingID == nil ? .idle : .transcribing
                if let reason { error = reason }
                if let id, !shuttingDown { currentRecordingID = id; enqueue(id: id) }
            } catch {
                self.error = error.localizedDescription
                phase = processingID == nil ? .idle : .transcribing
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
        guard recoveryTask == nil else { return }
        startAutomaticMonitor()
        recoveryTask = Task { await processSaved() }
    }

    private func processSaved() async {
        guard !preview else { return }
        await refreshPending()
        for item in pending where ["ready", "processing"].contains(item.state) {
            guard modelReady, !shuttingDown else { break }
            enqueue(id: item.id)
        }
        await refreshPending()
    }

    func retry(id: String) {
        guard canStart else { return }
        error = nil
        enqueue(id: id)
    }

    private func enqueue(id: String) {
        guard !shuttingDown, processingID != id, !queuedIDs.contains(id) else { return }
        queuedIDs.append(id)
        guard processingTask == nil else { return }
        processingTask = Task {
            while !queuedIDs.isEmpty && !Task.isCancelled && !shuttingDown {
                let next = queuedIDs.removeFirst()
                processingID = next
                await transcribe(id: next)
                processingID = nil
                await refreshPending()
            }
            processingTask = nil
        }
    }

    private func transcribe(id: String) async {
        if phase == .idle { phase = .transcribing }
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
            if !shuttingDown {
                if id == currentRecordingID { lastTranscriptID = "call:" + id.lowercased() }
                await completed?()
            }
        } catch { if !shuttingDown { self.error = error.localizedDescription } }
        self.process = nil
        if phase == .transcribing { phase = .idle }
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
        automaticMonitor?.cancel()
        recoveryTask?.cancel()
        processingTask?.cancel()
        task?.cancel()
        let waitingForStart = phase == .starting
        if !waitingForStart {
            if isRecording { _ = try? await recorder.stop(reason: "Recording saved when Transcriber quit.") }
            await task?.value
        }
        if let process { await Task.detached { process.stop() }.value }
        await recoveryTask?.value
        await processingTask?.value
        phase = .idle
        if let sleepObserver { NSWorkspace.shared.notificationCenter.removeObserver(sleepObserver) }
        if let audioObserver { NotificationCenter.default.removeObserver(audioObserver) }
    }

    func setAutomaticEnabled(_ enabled: Bool) {
        automaticEnabled = enabled
        if persistPreference { UserDefaults.standard.set(enabled, forKey: "automaticCallRecording") }
        automaticGeneration = UUID()
        detection = AutomaticCallDetection()
        automaticMonitor?.cancel()
        automaticMonitor = nil
        if enabled {
            automaticStatus = "Waiting for WhatsApp to be idle"
            startAutomaticMonitor()
        }
        else {
            automaticStatus = "Automatic recording is off"
            if automaticRecording { stop(reason: "Automatic recording was turned off.") }
        }
    }

    private func startAutomaticMonitor() {
        guard automaticEnabled, automaticMonitor == nil, !preview, !shuttingDown else { return }
        automaticStatus = "Waiting for WhatsApp to be idle"
        automaticMonitor = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, !self.shuttingDown, self.automaticEnabled else { return }
                let activity = await Task.detached(priority: .utility) { CallAudioRecorder.whatsAppActivity() }.value
                guard !Task.isCancelled, self.automaticEnabled else { return }
                switch activity {
                case .unknown: self.automaticStatus = "WhatsApp audio status is unavailable"
                case .inactive: self.automaticStatus = "Watching for the next call"
                default: self.automaticStatus = self.automaticRecording ? "Automatically recording WhatsApp audio" : "Watching WhatsApp audio activity"
                }
                let action = self.detection.update(activity, now: ProcessInfo.processInfo.systemUptime,
                    recording: self.automaticRecording && self.isRecording, canStart: self.canStart)
                switch action {
                case .start: self.beginRecording(automatically: true)
                case .stop: self.stop(reason: activity == .unknown ? "Recording stopped because WhatsApp audio status was lost." : nil, suppressAutomatic: activity == .unknown)
                case .none: break
                }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    func setPreviewPhase(_ phase: CallRecordingPhase) {
        guard preview else { return }
        modelReady = true
        self.phase = phase
        if automaticEnabled {
            automaticRecording = phase == .recording
            automaticStatus = automaticRecording ? "Automatically recording WhatsApp audio" : "Watching for the next call"
        }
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
