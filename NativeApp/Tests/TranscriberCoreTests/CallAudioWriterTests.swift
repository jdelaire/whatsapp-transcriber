import Foundation
import AVFoundation
import Testing
@testable import TranscriberCore

@Test(arguments: [false, true]) func callTrackConvertsAndFlushesStereoAudio(rightOnly: Bool) throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appendingPathComponent("track.wav")
    let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2))
    let writer = try CallTrackWriter(url: url, input: format.streamDescription.pointee)
    let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4800))
    buffer.frameLength = 4800
    let channels = try #require(buffer.floatChannelData)
    for frame in 0..<4800 {
        let value = Float(sin(2 * Double.pi * 440 * Double(frame) / 48000)) * 0.2
        channels[0][frame] = rightOnly ? 0 : value
        channels[1][frame] = value
    }
    for _ in 0..<10 { writer.write(buffer.audioBufferList, frames: buffer.frameLength, hostTime: 1234) }
    writer.close()
    #expect(writer.state.frames == 48000)
    #expect(writer.state.time == 1234)
    #expect(writer.state.error == 0)
    let file = try AVAudioFile(forReading: url)
    #expect(file.fileFormat.sampleRate == 16000)
    #expect(file.fileFormat.channelCount == 1)
    #expect(abs(file.length - 16000) < 64)
    let output = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
    try file.read(into: output)
    let samples = try #require(output.floatChannelData)[0]
    let peak = (0..<Int(output.frameLength)).map { abs(samples[$0]) }.max() ?? 0
    let expected: Float = rightOnly ? 0.1 : 0.2
    #expect(abs(peak - expected) < 0.025)
    writer.close()
}
