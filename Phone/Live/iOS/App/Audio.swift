import AVFAudio
import CoreMedia
import Foundation

/// Serial microphone pipeline. ScreenCaptureKit may give us 44.1 kHz float,
/// 48 kHz interleaved PCM, or the current audio accessory's native format.
final class VoiceConverter {
    private let target = AVAudioFormat(
        commonFormat: .pcmFormatInt16, sampleRate: 48_000, channels: 1, interleaved: true)!
    private var converter: AVAudioConverter?
    private let send: (Data, Float) -> Void
    enum Issue: Error { case format, buffer, convert }

    init(send: @escaping (Data, Float) -> Void) { self.send = send }

    func convert(_ sample: CMSampleBuffer) throws {
        guard let format = sample.formatDescription,
              let desc = CMAudioFormatDescriptionGetStreamBasicDescription(format),
              let source = AVAudioFormat(streamDescription: desc),
              source.sampleRate > 0, source.channelCount > 0, sample.numSamples > 0,
              sample.numSamples < 96_000 else { throw Issue.format }
        if converter?.inputFormat != source {
            converter = AVAudioConverter(from: source, to: target)
            converter?.primeMethod = .none
        }
        let frames = AVAudioFrameCount(sample.numSamples)
        let resultFrames = AVAudioFrameCount(ceil(Double(frames) * target.sampleRate / source.sampleRate)) + 64
        guard let converter,
              let input = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: frames),
              let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: resultFrames)
        else { throw Issue.buffer }
        input.frameLength = frames
        guard CMSampleBufferCopyPCMDataIntoAudioBufferList(
            sample, at: 0, frameCount: Int32(frames), into: input.mutableAudioBufferList
        ) == noErr else { throw Issue.buffer }
        var available = true
        var issue: NSError?
        let state = converter.convert(to: output, error: &issue) { _, status in
            if available {
                available = false
                status.pointee = .haveData
                return input
            }
            status.pointee = .noDataNow
            return nil
        }
        guard state != .error else { throw Issue.convert }
        guard let pcm = output.int16ChannelData?[0], output.frameLength > 0 else { return }
        // Cap each packet even if iOS groups multiple callbacks on a route change.
        for offset in stride(from: 0, to: Int(output.frameLength), by: 1920) {
            let n = min(1920, Int(output.frameLength) - offset)
            let bytes = UnsafeBufferPointer(start: pcm + offset, count: n)
            var peak = 0
            for s in bytes { peak = max(peak, abs(Int(s))) }
            send(Data(buffer: bytes), Float(peak) / 32768)
        }
    }
}
