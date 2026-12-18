// Synthetic media only. No screen, network, phone or microphone access.
import Accelerate
import CoreMedia
import AVFAudio
import VideoToolbox
import Foundation
import ImageIO

func testJPEG() {
    let width = 1206, height = 2622
    var buffer: CVPixelBuffer?
    let status = CVPixelBufferCreate(
        nil, width, height, kCVPixelFormatType_32BGRA,
        [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &buffer)
    guard status == noErr, let buffer else { fatalError("Cannot create JPEG fixture") }
    // Opaque coral above turquoise. Respect the padded source stride and
    // sample the interiors so JPEG chroma bleed at the seam does not matter.
    let colors: [[UInt8]] = [[232, 72, 48], [24, 192, 216]]
    CVPixelBufferLockBaseAddress(buffer, [])
    let base = CVPixelBufferGetBaseAddress(buffer)!
    for y in 0..<height {
        let rgb = colors[y < height / 2 ? 0 : 1]
        let bgra: [UInt8] = [rgb[2], rgb[1], rgb[0], 255]
        memset_pattern4(base + y * CVPixelBufferGetBytesPerRow(buffer), bgra, width * 4)
    }
    CVPixelBufferUnlockBaseAddress(buffer, [])

    guard let bytes = ScreenEncoder.jpeg(image: buffer),
          let source = CGImageSourceCreateWithData(bytes as CFData, nil),
          CGImageSourceGetType(source) as String? == "public.jpeg",
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
    else { fatalError("Cannot decode JPEG fixture") }
    precondition(image.width == 804 && image.height == 1748, "Portrait aspect ratio changed")
    let ctx = CGContext(
        data: nil, width: 8, height: 16, bitsPerComponent: 8, bytesPerRow: 32,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: 8, height: 16))
    let rgba = ctx.data!.assumingMemoryBound(to: UInt8.self)
    for (row, color) in zip([4, 12], colors) {
        for channel in 0..<3 {
            let observed = rgba[row * 32 + 4 * 4 + channel]
            precondition(abs(Int(observed) - Int(color[channel])) <= 12,
                         "JPEG channel mismatch at row \(row), channel \(channel), got \(observed)")
        }
    }
    print("JPEG   804 × 1748 portrait, two color regions verified at quality 0.69")
}

func testVideo() {
    let encoder = ScreenEncoder()
    let decoder = LiveDecoder()
    let received = DispatchSemaphore(value: 0)
    encoder.failed = { reason in fatalError(reason) }
    var images = 0
    encoder.send = { data, key in
        do {
            let pic = try decoder.decode(data)
            precondition(pic.width == 804 && pic.height == 1748)
            if images == 0 || images == 32 {
                precondition(key)
                _ = try LiveDecoder().decode(data)
            }
            images += 1
            received.signal()
        } catch { fatalError("HEVC decoding failed. \(error)") }
    }
    precondition(StreamBudget.size(width: 1206, height: 2622)! == (804, 1748))
    precondition(StreamBudget.size(width: 1179, height: 2556)! == (804, 1744))
    precondition(StreamBudget.size(width: 320, height: 640)! == (320, 640))
    precondition(StreamBudget.size(width: 0, height: 0) == nil)
    precondition(StreamBudget.size(width: 800, height: 400) == nil)
    for i in 0..<64 {
        var pb: CVPixelBuffer?
        let rc = CVPixelBufferCreate(
            nil, 804, 1748, kCVPixelFormatType_32BGRA,
            [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &pb)
        precondition(rc == noErr)
        let pic = pb!
        CVPixelBufferLockBaseAddress(pic, [])
        memset(CVPixelBufferGetBaseAddress(pic)!, i < 32 ? 199 : 210, CVPixelBufferGetDataSize(pic))
        CVPixelBufferUnlockBaseAddress(pic, [])
        var format: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(
            allocator: nil, imageBuffer: pic, formatDescriptionOut: &format)
        var s: CMSampleBuffer?
        var t = CMSampleTimingInfo(
            duration: .invalid, presentationTimeStamp: CMTime(value: Int64(i), timescale: 15),
            decodeTimeStamp: .invalid)
        CMSampleBufferCreateReadyWithImageBuffer(
            allocator: nil, imageBuffer: pic, formatDescription: format!,
            sampleTiming: &t, sampleBufferOut: &s)
        if i == 32 { encoder.needKeyframe() }
        encoder.encode(s!)
        guard received.wait(timeout: .now() + 3) == .success else { fatalError("No frame at \(i)") }
        for j in 1...3 {
            var extra: CMSampleBuffer?
            t.presentationTimeStamp = CMTime(value: Int64(i * 4 + j), timescale: 60)
            CMSampleBufferCreateReadyWithImageBuffer(
                allocator: nil, imageBuffer: pic, formatDescription: format!,
                sampleTiming: &t, sampleBufferOut: &extra)
            encoder.encode(extra!)
        }
    }
    precondition(images == 64)
    print("HEVC   64/256 frames decoded at 804 × 1748, 15 fps, including a requested keyframe")
}

func testAudio(hz: Double) throws {
    var n = 0
    let voice = VoiceConverter { data, peak in
        n += data.count / 2
        precondition(data.count % 2 == 0 && data.count <= 3840)
        precondition(peak > 0.4 && peak < 0.7)
    }
    let fmt = AVAudioFormat(standardFormatWithSampleRate: hz, channels: 1)!
    for i in 0..<43 {
        var s: CMSampleBuffer?
        let input = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: 1024)!
        input.frameLength = 1024
        vDSP_vfill([Float(0.5)], input.floatChannelData![0], 1, 1024)
        var t = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: Int32(hz)),
            presentationTimeStamp: CMTime(value: Int64(i * 1024), timescale: Int32(hz)),
            decodeTimeStamp: .invalid)
        CMSampleBufferCreate(
            allocator: nil, dataBuffer: nil, dataReady: false, makeDataReadyCallback: nil,
            refcon: nil, formatDescription: fmt.formatDescription, sampleCount: 1024,
            sampleTimingEntryCount: 1, sampleTimingArray: &t,
            sampleSizeEntryCount: 0, sampleSizeArray: nil, sampleBufferOut: &s)
        CMSampleBufferSetDataBufferFromAudioBufferList(
            s!, blockBufferAllocator: nil, blockBufferMemoryAllocator: nil,
            flags: 0, bufferList: input.audioBufferList)
        CMSampleBufferSetDataReady(s!)
        try voice.convert(s!)
    }
    precondition(abs(Double(n) / 48000 - 43 * 1024 / hz) < 0.002)
    print("Audio  \(Int(hz)) Hz float → 48000 Hz PCM16, \(n) samples")
}

testVideo()
testJPEG()
try testAudio(hz: 44_100)
try testAudio(hz: 48_000)

func testVoiceLight() {
    let driver = VoiceLight()
    func step(_ time: Double, _ level: Double, active: Bool = true, paused: Bool = false, reduced: Bool = false) -> VoiceLightFrame {
        driver.sample(time: time, level: level, live: active, paused: paused, reduced: reduced)
    }
    precondition(step(0, 1, active: false).amplitude == 0)
    precondition(step(0.03, 0.07).amplitude == 0)
    let attack = step(0.07, 1.3)
    let crest = step(0.11, 1)
    let decay = step(0.15, 0)
    precondition(attack.amplitude > 0.25 && crest.amplitude > attack.amplitude && crest.amplitude < 1)
    precondition(decay.amplitude < crest.amplitude && decay.amplitude > attack.amplitude)
    let held = step(100, 1, paused: true)
    precondition(held.flow == decay.flow && held.elapsed == decay.elapsed)
    let resumed = step(200, 0)
    precondition(resumed.flow > held.flow && resumed.flow - held.flow < 0.1)
    let a = step(210, 0, reduced: true)
    let b = step(220, 1, reduced: true)
    precondition(a.elapsed == b.elapsed && a.flow == b.flow && a.amplitude == b.amplitude)
    print("Voice light envelope, quiet input, pause, resume and Reduce Motion passed")
}
testVoiceLight()
