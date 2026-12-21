import AVFAudio
import CoreMedia
import Foundation

/// The picker supplies the device's native mic format. WebRTC accepts 48 kHz
/// mono Int16. Confine the resampler to one serial queue to preserve continuity.
final class CaptureAudio {
    private let target = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 48_000,
                                       channels: 1, interleaved: true)!
    private var converter: AVAudioConverter?
    private var input: AVAudioPCMBuffer?
    private var output: AVAudioPCMBuffer?

    enum Failure: Error { case format, copy, conversion }

    func process(_ sample: CMSampleBuffer, send: (Data, Float) -> Void) throws {
        let n = sample.numSamples
        guard n > 0 else { return }
        guard n <= 96_000, let description = sample.formatDescription,
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(description),
              asbd.pointee.mFormatID == kAudioFormatLinearPCM,
              let source = AVAudioFormat(streamDescription: asbd),
              (8_000...192_000).contains(source.sampleRate),
              (1...8).contains(source.channelCount) else { throw Failure.format }
        if converter?.inputFormat != source {
            converter = AVAudioConverter(from: source, to: target)
            converter?.primeMethod = .none
            input = nil
        }
        let count = AVAudioFrameCount(n)
        let capacity = AVAudioFrameCount(ceil(Double(count) * target.sampleRate / source.sampleRate)) + 64
        if (input?.frameCapacity ?? 0) < count {
            input = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: count)
        }
        if (output?.frameCapacity ?? 0) < capacity {
            output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity)
        }
        guard let converter, let input, let output else { throw Failure.format }
        input.frameLength = count
        output.frameLength = 0
        guard CMSampleBufferCopyPCMDataIntoAudioBufferList(
            sample, at: 0, frameCount: Int32(count), into: input.mutableAudioBufferList
        ) == noErr else { throw Failure.copy }
        var consumed = false
        var error: NSError?
        let result = converter.convert(to: output, error: &error) { _, state in
            if consumed {
                state.pointee = .noDataNow
                return nil
            }
            consumed = true
            state.pointee = .haveData
            return input
        }
        guard result != .error else { throw Failure.conversion }
        guard let pcm = output.int16ChannelData?[0] else { throw Failure.conversion }
        let frames = Int(output.frameLength)
        for offset in stride(from: 0, to: frames, by: 960) {
            let slice = UnsafeBufferPointer(start: pcm + offset, count: min(960, frames - offset))
            var peak = 0
            for item in slice { peak = max(peak, abs(Int(item))) }
            send(Data(buffer: slice), Float(peak) / 32_768)
        }
    }
}
