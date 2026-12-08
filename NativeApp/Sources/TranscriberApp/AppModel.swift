import AppKit
import Observation
import ServiceManagement
import UserNotifications
import TranscriberCore

enum PanelRoute: Equatable {
    case inbox, setup, settings, telegram, detail(String), contact(String), recordings
}

@MainActor @Observable
final class AppModel {
    let updates = UpdateController()
    let calls: CallRecordingController
    var snapshot = EngineSnapshot.empty
    var route: PanelRoute = .inbox
    var isBusy = false
    var error: String?
    var notice: String?
    var pairingCode: String?
    var phone = ""
    var downloading = false
    var downloadProgress = 0.0
    var launchAtLogin = false
    var notifications = UserDefaults.standard.bool(forKey: "notifyWhenReady")
    var panelVisible = false
    var summaryAvailability: SummaryAvailability = .unavailable(.unknown)
    var transcriptVisit = TranscriptVisit()
    var contactMessages: [ContactMessage] = []
    var contactLoading = false
    var contactError: String?
    var contactSelection: Set<String> = []
    private var contactToken = UUID()
    private var detailReturn: PanelRoute = .inbox
    private var noticeToken = UUID()
    var summaryPreferenceSaving = false
    var summarySettingsError: String?
    var telegramChatID: String?
    var telegramSaving = false
    var telegramSettingsError: String?
    var telegramWorkerStatus: String?
    var telegramDeliveryStatus: String? { telegramSettingsError ?? telegramWorkerStatus }
    private(set) var shuttingDown = false
    private let preview: Bool
    private let isolated: Bool
    private let location: EngineLocation
    var engineLocation: EngineLocation { location }
    private let client: EngineClient
    private var worker: EngineProcess?
    private var pairing: EngineProcess?
    private var pairingToken: UUID?
    private var workerReady = false
    private var workerToken: UUID?
    private var monitor: Task<Void, Never>?
    private var startup: Task<Void, Never>?
    private var operation: Task<Void, Never>?
    private var downloader: ModelDownload?
    private var refreshing = false
    private var summaryWorker: SummaryWorker?
    private var copyToken = UUID()
    private var telegramSettingsRevision = 0
    private var telegramChange: Task<Void, Never>?
    private var telegramDelivery: Task<Void, Never>?
    private var telegramWorker: EngineProcess?

    private var summaryDataRoot: URL {
        location.dataRoot ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/WhatsAppTranscriber")
    }

    init() {
        preview = ProcessInfo.processInfo.arguments.contains("--preview")
        let root = ProcessInfo.processInfo.environment["TRANSCRIBER_DATA_ROOT"].map { URL(fileURLWithPath: $0) }
        isolated = root != nil
        location = EngineLocation(bundle: Bundle.main.bundleURL, dataRoot: root)
        client = EngineClient(location: location)
        calls = CallRecordingController(location: location, preview: preview)
        calls.completed = { [weak self] in await self?.refresh() }
        if preview {
            snapshot = .preview
            calls.modelReady = true
            summaryAvailability = .available
            if ProcessInfo.processInfo.arguments.contains("--preview-setup") {
                snapshot.authenticated = false
                snapshot.modelReady = false
                route = .setup
            }
        }
    }

    var phase: CapturePhase { snapshot.phase }
    var statusTitle: String { pairing != nil ? "Linking WhatsApp" : downloading ? "Downloading speech model" : phase.title }
    var canCapture: Bool { snapshot.modelReady && snapshot.authenticated && snapshot.authenticationError == nil }

    func start() {
        updates.start()
        startup = Task { [weak self] in await self?.bootstrap() }
    }

    private func bootstrap() async {
        if preview { return }
        isBusy = true
        defer { isBusy = false }
        do {
            snapshot = try await client.snapshot(command: "initialize")
            calls.modelReady = snapshot.modelReady
            calls.resumeSaved()
            try Task.checkCancellation()
            guard !shuttingDown else { return }
            telegramChatID = snapshot.telegramChatId
            startTelegramDelivery()
            let summaryWorker = SummaryWorker(store: client, model: makeSummaryModel(), dataRoot: summaryDataRoot) { [weak self] update in
                await self?.summaryUpdated(update)
            }
            self.summaryWorker = summaryWorker
            await summaryWorker.start()
            launchAtLogin = !isolated && SMAppService.mainApp.status == .enabled
            if canCapture && !snapshot.paused { try await startCapture() }
            else if !canCapture { route = .setup }
            try Task.checkCancellation()
            monitor = Task { [weak self] in
                while !Task.isCancelled {
                    guard let self else { return }
                    if !self.isBusy && !self.downloading && self.pairing == nil { await self.refresh() }
                    try? await Task.sleep(for: self.panelVisible ? .seconds(3) : .seconds(20))
                }
            }
        } catch is CancellationError {}
        catch { self.error = error.localizedDescription }
    }

    func refresh() async {
        guard !preview, !refreshing, !shuttingDown else { return }
        refreshing = true
        defer { refreshing = false }
        let telegramRevision = telegramSettingsRevision
        do {
            snapshot = try await client.snapshot()
            calls.modelReady = snapshot.modelReady
            if !telegramSaving && telegramRevision == telegramSettingsRevision {
                telegramChatID = snapshot.telegramChatId
                startTelegramDelivery()
            }
            await summaryWorker?.refreshAvailability()
            await summaryWorker?.wake()
            await refreshTranscriptStatus()
        }
        catch { self.error = error.localizedDescription }
    }

    private func perform(_ work: @escaping @MainActor () async throws -> Void) {
        guard !isBusy, !shuttingDown else { return }
        isBusy = true
        error = nil
        operation = Task { [weak self] in
            do { try await work() }
            catch is CancellationError {}
            catch { self?.error = error.localizedDescription }
            self?.isBusy = false
            self?.operation = nil
        }
    }

    func togglePause() {
        if preview { snapshot.paused.toggle(); return }
        perform { [self] in
            if snapshot.paused {
                try await client.action("resume")
                await refresh()
                try await startCapture()
            } else {
                try await client.action("pause")
                snapshot.paused = true
                await stopWorker()
                await refresh()
            }
        }
    }

    func resume() {
        if preview { snapshot.paused = false; return }
        perform { [self] in
            try await client.action("resume")
            await refresh()
            try await startCapture()
        }
    }

    private func startCapture() async throws {
        guard worker == nil, !shuttingDown else { return }
        let migrating = snapshot.migrationNeeded || ["prepared", "disabled"].contains(snapshot.migrationPhase)
        do {
            if migrating { try await client.action("migrate") }
            try Task.checkCancellation()
            guard !shuttingDown else { throw CancellationError() }
            workerReady = false
            let token = UUID()
            workerToken = token
            let process = EngineProcess(location: location, command: "run")
            worker = process
            Task.detached(priority: .utility) { [weak self] in
                do {
                    let result = try process.stream { [weak self] event in
                        Task { @MainActor in self?.receive(event, token: token) }
                    }
                    await self?.workerFinished(token: token, result: result)
                } catch { await self?.workerFailed(token: token, message: error.localizedDescription) }
            }
            let deadline = Date.now.addingTimeInterval(35)
            while Date.now < deadline {
                try Task.checkCancellation()
                guard worker != nil else { throw EngineError.message(error ?? "The receiver could not start.") }
                if workerReady {
                    await refresh()
                    try Task.checkCancellation()
                    guard !shuttingDown else { throw CancellationError() }
                    if snapshot.workerAlive && (snapshot.connection == "connected" || !migrating) {
                        if migrating { try await client.action("commit-migration") }
                        return
                    }
                }
                try await Task.sleep(for: .milliseconds(400))
            }
            throw EngineError.message("The receiver did not become ready. Please retry.")
        } catch {
            await stopWorker()
            if migrating {
                let command = shuttingDown || Task.isCancelled ? "restore-stopped" : "restore"
                let client = client
                await Task.detached(priority: .utility) { try? await client.action(command) }.value
            }
            throw error
        }
    }

    private func receive(_ event: EngineEvent, token: UUID) {
        guard workerToken == token else { return }
        if event.event == "ready" { workerReady = true }
        if event.event == "error" { error = event.message ?? "The local receiver needs attention." }
        if event.event == "transcript", notifications, !preview, !isolated {
            let content = UNMutableNotificationContent()
            content.title = "Transcript ready"
            content.body = "A new WhatsApp voice note was transcribed on this Mac."
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: event.id ?? UUID().uuidString, content: content, trigger: nil))
        }
        if ["ready", "connection", "processing", "transcript"].contains(event.event ?? "") {
            Task { await refresh() }
        }
        if event.event == "transcript" { Task { await summaryWorker?.wake(transcriptID: event.id) } }
    }

    private func summaryUpdated(_ update: SummaryWorkerUpdate) async {
        guard !shuttingDown else { return }
        switch update {
        case .availability(let availability): summaryAvailability = availability
        case .completed: await refresh()
        }
    }

    func wakeSummaries() {
        guard !preview, !shuttingDown else { return }
        Task {
            await summaryWorker?.refreshAvailability()
            await summaryWorker?.wake()
        }
    }

    private func workerFinished(token: UUID, result: Int32) {
        guard workerToken == token else { return }
        worker = nil
        workerReady = false
        if !shuttingDown && !snapshot.paused {
            error = "The receiver stopped. Click Resume to restart it."
        }
        Task { await refresh() }
    }

    private func workerFailed(token: UUID, message: String) {
        guard workerToken == token else { return }
        worker = nil
        workerReady = false
        error = message
    }

    private func stopWorker() async {
        let process = worker
        worker = nil
        workerToken = nil
        workerReady = false
        if let process { await Task.detached(priority: .utility) { process.stop() }.value }
    }

    func linkPhone() {
        if preview { pairingCode = "DEMO-CODE"; return }
        perform { [self] in
            await stopWorker()
            try Task.checkCancellation()
            guard !shuttingDown else { throw CancellationError() }
            let process = EngineProcess(location: location, command: "pair")
            pairing = process
            let token = UUID()
            pairingToken = token
            let payload = try JSONEncoder().encode(["phone": phone])
            defer { pairing = nil; pairingToken = nil; phone = "" }
            var paired = false
            let box = PairingResult()
            let result = try await Task.detached(priority: .utility) { [weak self] in
                try process.stream(payload: payload) { [weak self] event in
                    if event.event == "paired" { box.setPaired() }
                    Task { @MainActor in
                        guard self?.pairingToken == token, self?.shuttingDown == false else { return }
                        if event.event == "pair_code" { self?.pairingCode = event.code }
                        if event.event == "error" { self?.error = event.message }
                    }
                }
            }.value
            try Task.checkCancellation()
            paired = box.paired
            pairingCode = nil
            guard result == 0 && paired else { throw EngineError.message(error ?? "WhatsApp did not finish linking. Please retry.") }
            await refresh()
            route = .inbox
            if !snapshot.paused && snapshot.modelReady { try await startCapture() }
        }
    }

    func cancelLink() {
        let process = pairing
        pairing = nil
        pairingToken = nil
        pairingCode = nil
        phone = ""
        operation?.cancel()
        if let process { Task.detached(priority: .utility) { process.stop() } }
    }

    func downloadModel() {
        if preview { downloadProgress = 1; snapshot.modelReady = true; return }
        perform { [self] in
            downloading = true
            downloadProgress = 0
            let directory = URL(fileURLWithPath: snapshot.modelPath).deletingLastPathComponent()
            let download = ModelDownload(directory: directory) { [weak self] progress in
                Task { @MainActor in self?.downloadProgress = progress }
            }
            downloader = download
            defer { downloading = false; downloader = nil }
            let part = try await download.download()
            defer { try? FileManager.default.removeItem(at: part) }
            try await Task.detached(priority: .utility) { try ModelVerification.verifyFile(part) }.value
            try Task.checkCancellation()
            try await client.action("verify-model", extra: ["--input", part.path])
            await refresh()
            if snapshot.authenticated && !snapshot.paused { try await startCapture(); route = .inbox }
        }
    }

    func cancelDownload() { downloader?.cancel(); operation?.cancel() }

    func setLogin(_ enabled: Bool) {
        guard !preview, !isolated else { launchAtLogin = enabled; return }
        do {
            if enabled { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
            launchAtLogin = SMAppService.mainApp.status == .enabled
            if SMAppService.mainApp.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
        } catch { self.error = error.localizedDescription }
    }

    func setNotifications(_ enabled: Bool) {
        notifications = enabled
        guard !preview, !isolated else { return }
        UserDefaults.standard.set(enabled, forKey: "notifyWhenReady")
        if enabled {
            Task {
                let allowed = (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false
                if !allowed { notifications = false; UserDefaults.standard.set(false, forKey: "notifyWhenReady") }
            }
        }
    }

    func openFolder() {
        guard !snapshot.outputFolder.isEmpty else { return }
        NSWorkspace.shared.open(URL(fileURLWithPath: snapshot.outputFolder))
    }

    func person(for key: String?) -> Person? {
        guard let key else { return nil }
        return snapshot.people.first { $0.key == key }
    }

    func openContact(key: String, selected: Set<String> = []) {
        contactSelection = selected
        contactMessages = []
        contactError = nil
        contactLoading = true
        route = .contact(key)
        let token = UUID()
        contactToken = token
        Task {
            do {
                let messages = preview ? previewContactMessages(key: key) : try await client.contactHistory(key: key)
                guard contactToken == token, !shuttingDown else { return }
                contactMessages = messages
            } catch {
                if contactToken == token { contactError = "Messages could not be loaded. Please retry." }
            }
            if contactToken == token { contactLoading = false }
        }
    }

    func closeDetail() {
        route = detailReturn
        detailReturn = .inbox
    }

    func copyForAgent(ids: [String]) {
        guard !ids.isEmpty else { return }
        let token = UUID()
        copyToken = token
        Task {
            do {
                let copy = preview ? AgentCopy(text: ids.joined(separator: "\n\n"), count: ids.count) : try await client.agentText(ids: ids)
                guard !shuttingDown, copyToken == token else { return }
                guard copy.count > 0 else { showNotice("Transcript could not be copied."); return }
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(copy.text, forType: .string)
                showNotice(copy.count == 1 ? "Copied 1 message" : "Copied \(copy.count) messages")
            } catch {
                if !shuttingDown && copyToken == token { showNotice("Transcript could not be copied.") }
            }
        }
    }

    private func showNotice(_ text: String) {
        notice = text
        let token = UUID()
        noticeToken = token
        Task {
            try? await Task.sleep(for: .seconds(2))
            if noticeToken == token { notice = nil }
        }
    }

    private func previewContactMessages(key: String) -> [ContactMessage] {
        snapshot.recent.filter { $0.contactKey == key }.map {
            ContactMessage(id: $0.id, kind: $0.kind ?? "voice_note", timestamp: $0.timestamp, duration: $0.duration, snippet: $0.text, path: $0.path)
        }
    }

    func openTranscript(id: String) {
        if case .contact = route { detailReturn = route } else if case .detail = route {} else { detailReturn = .inbox }
        let token = transcriptVisit.open(id: id)
        route = .detail(id)
        Task { await loadTranscript(id: id, token: token) }
        if !preview { Task { await summaryWorker?.wake(transcriptID: id) } }
    }

    private func previewTranscript(id: String) -> TranscriptDetail? {
        guard let transcript = snapshot.recent.first(where: { $0.id == id }) else { return nil }
        return .init(id: id, title: transcript.title, timestamp: transcript.timestamp, path: transcript.path, text: transcript.text,
                     sourceHash: transcript.summary.sourceHash, sourceFingerprint: transcript.summary.sourceFingerprint, summary: transcript.summary,
                     kind: transcript.kind, contactName: person(for: transcript.contactKey)?.name)
    }

    private func loadTranscript(id: String, token: UUID) async {
        do {
            let detail: TranscriptDetail
            if preview {
                guard let sample = previewTranscript(id: id) else { return }
                detail = sample
            } else { detail = try await client.transcript(id: id) }
            guard !shuttingDown else { return }
            if transcriptVisit.receive(detail, requestedID: id, token: token), detail.kind == "call" || detail.kind == "video_call" {
                transcriptVisit.select(.original)
            }
        } catch {
            transcriptVisit.fail("Original text is unavailable. Please retry.", requestedID: id, token: token)
        }
    }

    private func refreshTranscriptStatus() async {
        guard case .detail(let id) = route, !preview, !shuttingDown else { return }
        let token = transcriptVisit.token
        if let summary = try? await client.summaryStatus(id: id) {
            if transcriptVisit.update(summary, requestedID: id, token: token) { await loadTranscript(id: id, token: token) }
        }
    }

    func setAutomaticSummaries(_ enabled: Bool) {
        guard !summaryPreferenceSaving, !shuttingDown else { return }
        let previous = snapshot.summarySettings
        snapshot.summarySettings.enabled = enabled
        summarySettingsError = nil
        if preview { return }
        summaryPreferenceSaving = true
        Task {
            defer { summaryPreferenceSaving = false }
            do {
                snapshot.summarySettings = try await client.summarySettings(enabled: enabled)
                SummaryWorker.notifySettingsChanged(dataRoot: summaryDataRoot)
                await summaryWorker?.settingsChanged()
                await summaryWorker?.wake()
            } catch {
                snapshot.summarySettings = previous
                summarySettingsError = "Summary setting could not be saved. Please retry."
            }
        }
    }

    func retrySummary(id: String) {
        guard snapshot.summarySettings.enabled, summaryAvailability == .available, !preview, !shuttingDown else { return }
        Task {
            _ = try? await client.summaryRetry(id: id)
            await summaryWorker?.wake(transcriptID: id)
            await refresh()
        }
    }

    func shutdown() async {
        shuttingDown = true
        await calls.shutdown()
        let summariesStopping = Task { await summaryWorker?.stop() }
        let telegramChanging = telegramChange
        telegramChanging?.cancel()
        let telegramStopping = Task { await stopTelegramDelivery() }
        monitor?.cancel()
        let starting = startup
        starting?.cancel()
        let pending = operation
        pending?.cancel()
        downloader?.cancel()
        let linking = pairing
        pairing = nil
        pairingToken = nil
        if let linking { await Task.detached(priority: .utility) { linking.stop() }.value }
        await stopWorker()
        await pending?.value
        await starting?.value
        await summariesStopping.value
        await telegramStopping.value
        await telegramChanging?.value
        await client.cancelAll()
    }

    func configureTelegram(token: String, chatID: String) {
        changeTelegram(token: token, chatID: chatID)
    }

    func disconnectTelegram() {
        changeTelegram(token: nil, chatID: nil)
    }

    private func changeTelegram(token: String?, chatID: String?) {
        guard !telegramSaving, !shuttingDown else { return }
        telegramSettingsError = nil
        if preview { telegramChatID = chatID; return }
        telegramSaving = true
        telegramSettingsRevision += 1
        telegramChange = Task { [weak self] in
            guard let self else { return }
            defer { telegramSaving = false; telegramChange = nil }
            do {
                let saved = try await client.setTelegram(token: token, chatID: chatID)
                guard !shuttingDown else { return }
                await stopTelegramDelivery()
                telegramChatID = saved
                telegramWorkerStatus = nil
                startTelegramDelivery()
            } catch is CancellationError {} catch {
                telegramSettingsError = error.localizedDescription
            }
        }
    }

    private func startTelegramDelivery() {
        guard telegramChatID != nil, telegramDelivery == nil, !shuttingDown else { return }
        telegramDelivery = Task { [weak self] in
            guard let self else { return }
            defer { telegramDelivery = nil }
            while !Task.isCancelled && !shuttingDown && telegramChatID != nil {
                let process = EngineProcess(location: location, command: "telegram-run")
                telegramWorker = process
                _ = await Task.detached(priority: .utility) { [weak self] in
                    try? process.stream { [weak self] event in
                        Task { @MainActor in
                            guard let self, self.telegramWorker === process else { return }
                            if event.event == "telegram-status" || event.event == "error" {
                                self.telegramWorkerStatus = event.message
                            }
                        }
                    }
                }.value
                telegramWorker = nil
                guard !Task.isCancelled, !shuttingDown, telegramChatID != nil else { return }
                if telegramWorkerStatus == nil { telegramWorkerStatus = "Telegram delivery stopped. The app will retry." }
                try? await Task.sleep(for: .seconds(15))
            }
        }
    }

    private func stopTelegramDelivery() async {
        let task = telegramDelivery
        task?.cancel()
        if let process = telegramWorker {
            telegramWorker = nil
            await Task.detached(priority: .utility) { process.stop() }.value
        }
        await task?.value
    }
}

private final class PairingResult: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var paired: Bool { lock.withLock { value } }
    func setPaired() { lock.withLock { value = true } }
}
