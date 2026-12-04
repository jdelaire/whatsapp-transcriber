import Foundation
import CoreAudio
import AudioToolbox
import AVFoundation

public struct CallAudioStatus: Sendable {
    public let remoteFrames: Int64
    public let microphoneFrames: Int64
    public let error: String?
}

private func audioCheck(_ status: OSStatus) throws {
    guard status == noErr else { throw EngineError.message("Audio capture failed (\(status)). Check recording permissions and audio devices.") }
}

private func audioAddress(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
    .init(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
}

final class CallTrackWriter: @unchecked Sendable {
    private let lock = NSLock()
    private var file: ExtAudioFileRef?
    private var frames: Int64 = 0
    private var firstHostTime: UInt64?
    private var failure: OSStatus = noErr
    let sampleRate: Double
    private let channels: UInt32
    private let interleaved: Bool
    private let mixBuffer: AVAudioPCMBuffer?

    init(url: URL, input: AudioStreamBasicDescription) throws {
        sampleRate = input.mSampleRate
        channels = input.mChannelsPerFrame
        interleaved = input.mFormatFlags & kAudioFormatFlagIsNonInterleaved == 0
        guard input.mFormatID == kAudioFormatLinearPCM, input.mFormatFlags & kAudioFormatFlagIsFloat != 0,
              input.mBitsPerChannel == 32, channels > 0, sampleRate > 0 else {
            throw EngineError.message("The selected audio device must provide floating-point PCM audio.")
        }
        let monoFormat = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1)!
        mixBuffer = channels > 1 ? AVAudioPCMBuffer(pcmFormat: monoFormat, frameCapacity: 65536) : nil
        var output = AudioStreamBasicDescription(mSampleRate: 16000, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 2, mFramesPerPacket: 1, mBytesPerFrame: 2, mChannelsPerFrame: 1, mBitsPerChannel: 16, mReserved: 0)
        var handle: ExtAudioFileRef?
        try audioCheck(ExtAudioFileCreateWithURL(url as CFURL, kAudioFileWAVEType, &output, nil, AudioFileFlags.eraseFile.rawValue, &handle))
        guard let handle else { throw EngineError.message("Could not create the recording file.") }
        do {
            var client = channels > 1 ? monoFormat.streamDescription.pointee : input
            try audioCheck(ExtAudioFileSetProperty(handle, kExtAudioFileProperty_ClientDataFormat, UInt32(MemoryLayout.size(ofValue: client)), &client))
            try audioCheck(ExtAudioFileWriteAsync(handle, 0, nil))
            file = handle
        } catch { ExtAudioFileDispose(handle); throw error }
    }

    func write(_ buffers: UnsafePointer<AudioBufferList>, frames count: UInt32, hostTime: UInt64) {
        lock.withLock {
            guard failure == noErr, let file, count > 0 else { return }
            let result: OSStatus
            if let mixBuffer {
                guard count <= mixBuffer.frameCapacity else { failure = kAudio_ParamError; return }
                let inputs = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: buffers))
                guard inputs.count >= (interleaved ? 1 : Int(channels)),
                      inputs.allSatisfy({ $0.mData != nil && $0.mDataByteSize >= count * 4 * (interleaved ? channels : 1) }),
                      let output = mixBuffer.floatChannelData?[0] else { failure = kAudio_ParamError; return }
                for frame in 0..<Int(count) {
                    var sum: Float = 0
                    for channel in 0..<Int(channels) {
                        let input = inputs[interleaved ? 0 : channel].mData!.assumingMemoryBound(to: Float.self)
                        sum += input[interleaved ? frame * Int(channels) + channel : frame]
                    }
                    output[frame] = sum / Float(channels)
                }
                mixBuffer.frameLength = count
                result = ExtAudioFileWriteAsync(file, count, mixBuffer.audioBufferList)
            } else { result = ExtAudioFileWriteAsync(file, count, buffers) }
            if result != noErr { failure = result; return }
            if firstHostTime == nil { firstHostTime = hostTime }
            frames += Int64(count)
        }
    }

    var state: (frames: Int64, time: UInt64?, error: OSStatus) { lock.withLock { (frames, firstHostTime, failure) } }

    func close() {
        lock.withLock {
            if let file {
                let result = ExtAudioFileDispose(file)
                if failure == noErr { failure = result }
                self.file = nil
            }
        }
    }

    deinit { close() }
}

public actor CallAudioRecorder {
    private var tap: AudioObjectID = 0
    private var device: AudioObjectID = 0
    private var callback: AudioDeviceIOProcID?
    private var running = false
    private var engine: AVAudioEngine?
    private var remote: CallTrackWriter?
    private var microphone: CallTrackWriter?
    private var folder: URL?
    private var startedAt: Date?
    private var origin: UInt64 = 0

    public init() {}

    public static func requestMicrophone() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .audio)
        default: return false
        }
    }

    public func start(in root: URL) throws -> String {
        try Task.checkCancellation()
        guard folder == nil else { throw EngineError.message("A call is already recording.") }
        let targets = try Self.whatsAppProcesses()
        guard !targets.isEmpty else { throw EngineError.message("Open WhatsApp on this Mac and connect your call before recording.") }
        remote = nil
        microphone = nil
        let id = UUID().uuidString
        let directory = root.appendingPathComponent(id, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        folder = directory
        startedAt = Date()
        origin = mach_absolute_time()
        do {
            try writeManifest(state: "recording")
            let description = CATapDescription(monoMixdownOfProcesses: targets)
            description.name = "Transcriber WhatsApp call"
            description.isPrivate = true
            description.muteBehavior = .unmuted
            try audioCheck(AudioHardwareCreateProcessTap(description, &tap))
            var key = audioAddress(kAudioTapPropertyUID)
            var uid: Unmanaged<CFString>?
            var size = UInt32(MemoryLayout.size(ofValue: uid))
            try audioCheck(AudioObjectGetPropertyData(tap, &key, 0, nil, &size, &uid))
            guard let uid else { throw EngineError.message("WhatsApp audio is unavailable.") }
            let tapUID = uid.takeRetainedValue() as String
            key = audioAddress(kAudioTapPropertyFormat)
            var format = AudioStreamBasicDescription()
            size = UInt32(MemoryLayout.size(ofValue: format))
            try audioCheck(AudioObjectGetPropertyData(tap, &key, 0, nil, &size, &format))
            guard format.mFormatID == kAudioFormatLinearPCM, format.mSampleRate > 0, format.mBytesPerFrame > 0 else {
                throw EngineError.message("WhatsApp returned an unsupported audio format.")
            }
            let remote = try CallTrackWriter(url: directory.appendingPathComponent("remote.wav"), input: format)
            self.remote = remote
            let descriptionDictionary: [String: Any] = [
                kAudioAggregateDeviceNameKey: "Transcriber call capture", kAudioAggregateDeviceUIDKey: UUID().uuidString,
                kAudioAggregateDeviceIsPrivateKey: true, kAudioAggregateDeviceTapAutoStartKey: false,
                kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: tapUID, kAudioSubTapDriftCompensationKey: true]]
            ]
            try audioCheck(AudioHardwareCreateAggregateDevice(descriptionDictionary as CFDictionary, &device))
            let bytesPerFrame = format.mBytesPerFrame
            try audioCheck(AudioDeviceCreateIOProcIDWithBlock(&callback, device, nil) { _, input, time, _, _ in
                let frames = input.pointee.mBuffers.mDataByteSize / bytesPerFrame
                remote.write(input, frames: frames, hostTime: time.pointee.mHostTime)
            })
            let engine = AVAudioEngine()
            let input = engine.inputNode
            let microphoneFormat = input.outputFormat(forBus: 0)
            guard microphoneFormat.sampleRate > 0, microphoneFormat.channelCount > 0 else {
                throw EngineError.message("No microphone is available. Select an input device in System Settings.")
            }
            let microphone = try CallTrackWriter(url: directory.appendingPathComponent("microphone.wav"), input: microphoneFormat.streamDescription.pointee)
            self.microphone = microphone
            input.installTap(onBus: 0, bufferSize: 4096, format: microphoneFormat) { buffer, time in
                microphone.write(buffer.audioBufferList, frames: buffer.frameLength, hostTime: time.hostTime)
            }
            self.engine = engine
            origin = mach_absolute_time()
            startedAt = Date()
            try Task.checkCancellation()
            try engine.start()
            try Task.checkCancellation()
            try audioCheck(AudioDeviceStart(device, callback))
            running = true
            try writeManifest(state: "recording")
            return id
        } catch {
            cleanup()
            if error is CancellationError { try? FileManager.default.removeItem(at: directory) }
            else { try? writeManifest(state: "failed", error: error.localizedDescription) }
            folder = nil
            throw error
        }
    }

    public func discard() throws {
        guard let folder else { return }
        cleanup()
        self.folder = nil
        remote = nil
        microphone = nil
        try FileManager.default.removeItem(at: folder)
    }

    public func status() -> CallAudioStatus {
        let remoteState = remote?.state
        let micState = microphone?.state
        let failed = [remoteState?.error, micState?.error].compactMap { $0 }.first { $0 != noErr }
        return .init(remoteFrames: remoteState?.frames ?? 0, microphoneFrames: micState?.frames ?? 0,
                     error: failed.map { "Recording stopped because audio could not be saved (\($0))." })
    }

    public func stop(reason: String? = nil) throws -> String? {
        guard let folder else { return nil }
        let id = folder.lastPathComponent
        defer { self.folder = nil; remote = nil; microphone = nil }
        cleanup()
        let state = status()
        let failure = state.error ?? (state.remoteFrames == 0 || state.microphoneFrames == 0 ? "One audio source was unavailable. Check WhatsApp and microphone permissions before retrying." : nil)
        try writeManifest(state: failure == nil ? "ready" : "failed", error: failure ?? reason)
        self.folder = nil
        remote = nil
        microphone = nil
        if let failure { throw EngineError.message(failure) }
        return id
    }

    private func cleanup() {
        if running { AudioDeviceStop(device, callback); running = false }
        if let engine { engine.stop(); engine.inputNode.removeTap(onBus: 0); self.engine = nil }
        if let callback { AudioDeviceDestroyIOProcID(device, callback); self.callback = nil }
        if device != 0 { AudioHardwareDestroyAggregateDevice(device); device = 0 }
        if tap != 0 { AudioHardwareDestroyProcessTap(tap); tap = 0 }
        remote?.close()
        microphone?.close()
    }

    private func writeManifest(state: String, error: String? = nil) throws {
        guard let folder, let startedAt else { return }
        let remoteTime = remote?.state.time
        let microphoneTime = microphone?.state.time
        let first = min(remoteTime ?? origin, microphoneTime ?? origin)
        func offset(_ value: UInt64?) -> Double {
            guard let value, value >= first else { return 0 }
            return AVAudioTime.seconds(forHostTime: value - first)
        }
        var record: [String: Any] = ["id": folder.lastPathComponent, "started_at": startedAt.ISO8601Format(), "state": state,
            "remote_offset": offset(remoteTime), "microphone_offset": offset(microphoneTime),
            "duration": max(0, Date().timeIntervalSince(startedAt))]
        if let error { record["error"] = error; if state == "failed" { record["capture_error"] = error } }
        let url = folder.appendingPathComponent("manifest.json")
        try JSONSerialization.data(withJSONObject: record, options: [.sortedKeys]).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    public nonisolated static func whatsAppActivity() -> WhatsAppAudioActivity {
        do {
            let processes = try whatsAppProcesses()
            var input = false
            var output = false
            for process in processes {
                func active(_ selector: AudioObjectPropertySelector) throws -> Bool {
                    var key = audioAddress(selector)
                    var value: UInt32 = 0
                    var size = UInt32(MemoryLayout.size(ofValue: value))
                    try audioCheck(AudioObjectGetPropertyData(process, &key, 0, nil, &size, &value))
                    return value != 0
                }
                let recording = try active(kAudioProcessPropertyIsRunningInput)
                let playing = try active(kAudioProcessPropertyIsRunningOutput)
                if recording && playing { return .duplex }
                input = input || recording
                output = output || playing
            }
            if input { return .input }
            if output { return .output }
            return .inactive
        } catch { return .unknown }
    }

    private static func whatsAppProcesses() throws -> [AudioObjectID] {
        var key = audioAddress(kAudioHardwarePropertyProcessObjectList)
        var size: UInt32 = 0
        try audioCheck(AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &key, 0, nil, &size))
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        try audioCheck(AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &key, 0, nil, &size, &ids))
        return ids.filter { id in
            var key = audioAddress(kAudioProcessPropertyBundleID)
            var name: Unmanaged<CFString>?
            var size = UInt32(MemoryLayout.size(ofValue: name))
            guard AudioObjectGetPropertyData(id, &key, 0, nil, &size, &name) == noErr, let name else { return false }
            return name.takeRetainedValue() as String == "net.whatsapp.WhatsApp"
        }
    }
}
