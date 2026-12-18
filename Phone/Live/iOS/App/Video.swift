import CoreImage
import Foundation
import ImageIO
import VideoToolbox

/// Bound both capture dimensions before encoding. Even dimensions keep 4:2:0
/// chroma aligned. Reserve enough resolution for text in a desktop-sized viewer.
enum StreamBudget {
  static let framesPerSecond = 15
  static let bitsPerSecond = 1_600_000
  static func size(width: Int, height: Int) -> (Int, Int)? {
    guard width >= 2, height > width else { return nil }
    let ratio = min(1, 804.0 / Double(width), 1920.0 / Double(height))
    return (max(2, 2 * Int((Double(width) * ratio / 2).rounded())),
            max(2, 2 * Int((Double(height) * ratio / 2).rounded())))
  }
}

/// ScreenCaptureKit owns the source buffers. Encode low-delay HEVC and
/// package complete Annex B access units for the existing Mac decoder.
final class ScreenEncoder {
  private var session: VTCompressionSession?
  private let lock = NSLock()
  private var forceNext = true
  private var previous = CMTime.invalid
  private var width = 0, height = 0
  private var pending = 0
  private var epoch = 0
  private var resetNeeded = false
  private var retryAt = 0.0
  private var lastReset = -100.0
  private var lastStill = -100.0
  private var failures = 0
  private let speedLimit = 0.16
  private(set) var recoveries = 0
  var send: ((Data, Bool) -> Void)?
  var failed: ((String) -> Void)?

  deinit { if let session { VTCompressionSessionInvalidate(session) } }
  func needKeyframe() { lock.withLock { forceNext = true } }

  // iOS can revoke a hardware compression session on leaving the foreground.
  // Never restart capture or touch the microphone for an encoder failure.
  private func markInvalid(_ token: Int) {
    lock.withLock { if token == epoch { resetNeeded = true } }
  }

  private func discard() {
    lock.withLock {
      epoch += 1
      pending = 0
      resetNeeded = false
      forceNext = true
    }
    if let session { VTCompressionSessionInvalidate(session) }
    session = nil
  }

  // CPU rendering remains available when Metal is suspended. This source is
  // still the same authorized SCStream, never a CoreDevice display request.
  private static let cpu = CIContext(options: [
    .useSoftwareRenderer: true, .cacheIntermediates: false,
  ])
  static func jpeg(image: CVPixelBuffer) -> Data? {
    let input = CIImage(cvPixelBuffer: image)
    let scale = min(1.0, 804.0 / input.extent.width)
    let scaled = input.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
    guard let rgb = CGColorSpace(name: CGColorSpace.sRGB),
      let out = cpu.createCGImage(
        scaled, from: scaled.extent.integral, format: .RGBA8, colorSpace: rgb)
    else { return nil }
    let data = NSMutableData()
    guard let dest = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil)
    else { return nil }
    CGImageDestinationAddImage(
      dest, out, [kCGImageDestinationLossyCompressionQuality: 0.69] as CFDictionary)
    guard CGImageDestinationFinalize(dest), data.length <= 4 * 1024 * 1024 else { return nil }
    return data as Data
  }

  private func still(_ image: CVPixelBuffer, at t: Double) {
    guard t - lastStill > speedLimit else { return }
    lastStill = t
    if let frame = Self.jpeg(image: image) {
      failures = 0
      send?(frame, true)
    } else {
      failures += 1
      if failures >= 5 { failed?("Video paused. Return to Mobile Dive and start again.") }
    }
  }

  func encode(_ sample: CMSampleBuffer) {
    guard let image = sample.imageBuffer else { return }
    let w = CVPixelBufferGetWidth(image)
    let h = CVPixelBufferGetHeight(image)
    guard w > 0, h > w else {
      failed?("Rotate your iPhone upright and start again.")
      return
    }
    let pts = sample.presentationTimeStamp
    guard pts.isNumeric else { return }
    let t = ProcessInfo.processInfo.systemUptime
    if lock.withLock({ resetNeeded }) {
      discard()
      recoveries += 1
      if t - lastReset < 3 { retryAt = t + 4 }
      lastReset = t
    }
    guard t >= retryAt else {
      still(image, at: t)
      return
    }
    if previous.isNumeric, pts >= previous, (pts - previous).seconds < 1.0 / Double(StreamBudget.framesPerSecond) - 0.003,
      !lock.withLock({ forceNext })
    {
      return
    }
    if session == nil || width != w || height != h {
      discard()
      guard configure(w, h) else {
        discard()
        retryAt = t + 4
        still(image, at: t)
        return
      }
    }
    guard let session else { return }
    let work: (Bool, Int)? = lock.withLock {
      guard pending < 3 else { return nil }
      pending += 1
      defer { forceNext = false }
      return (forceNext, epoch)
    }
    guard let (force, token) = work else { return }
    previous = pts
    let props: CFDictionary? =
      force ? [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary : nil
    let rc = VTCompressionSessionEncodeFrame(
      session, imageBuffer: image, presentationTimeStamp: pts, duration: .invalid,
      frameProperties: props, infoFlagsOut: nil
    ) { [weak self] status, flags, picture in
      guard let self else { return }
      guard
        self.lock.withLock({
          guard self.epoch == token else { return false }
          self.pending -= 1
          return !self.resetNeeded
        })
      else { return }
      guard status == noErr else {
        self.markInvalid(token)
        return
      }
      guard let picture, !flags.contains(.frameDropped) else {
        self.needKeyframe()
        return
      }
      guard let (data, sync) = Self.pack(picture) else {
        self.markInvalid(token)
        return
      }
      self.send?(data, sync)
    }
    if rc != noErr {
      markInvalid(token)
      still(image, at: t)
    }
  }

  private func configure(_ w: Int, _ h: Int) -> Bool {
    let rc = VTCompressionSessionCreate(
      allocator: nil, width: Int32(w), height: Int32(h), codecType: kCMVideoCodecType_HEVC,
      encoderSpecification: nil, imageBufferAttributes: nil, compressedDataAllocator: nil,
      outputCallback: nil, refcon: nil, compressionSessionOut: &session)
    guard rc == noErr, let session else {
      return false
    }
    width = w
    height = h
    let options: [CFString: Any] = [
      kVTCompressionPropertyKey_RealTime: true,
      kVTCompressionPropertyKey_AllowFrameReordering: false,
      kVTCompressionPropertyKey_ProfileLevel: kVTProfileLevel_HEVC_Main_AutoLevel,
      kVTCompressionPropertyKey_AverageBitRate: StreamBudget.bitsPerSecond,
      kVTCompressionPropertyKey_ExpectedFrameRate: StreamBudget.framesPerSecond,
      kVTCompressionPropertyKey_MaxKeyFrameInterval: StreamBudget.framesPerSecond * 2,
      kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration: 2.0,
    ]
    for (key, value) in options {
      let status = VTSessionSetProperty(session, key: key, value: value as CFTypeRef)
      if status != noErr && key == kVTCompressionPropertyKey_AllowFrameReordering {
        return false
      }
    }
    VTCompressionSessionPrepareToEncodeFrames(session)
    return true
  }

  static func pack(_ sample: CMSampleBuffer) -> (Data, Bool)? {
    guard let format = sample.formatDescription, let block = sample.dataBuffer else { return nil }
    let details =
      CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
      as? [[CFString: Any]]
    let sync = details?.first?[kCMSampleAttachmentKey_NotSync] as? Bool != true
    let start: [UInt8] = [0, 0, 0, 1]
    var out = Data()
    var header: Int32 = 0
    if sync {
      for i in 0..<3 {
        var ptr: UnsafePointer<UInt8>?
        var n = 0
        guard
          CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(
            format, parameterSetIndex: i, parameterSetPointerOut: &ptr,
            parameterSetSizeOut: &n, parameterSetCountOut: nil,
            nalUnitHeaderLengthOut: &header
          ) == noErr, let ptr, n > 1, header == 4
        else { return nil }
        out.append(contentsOf: start)
        out.append(ptr, count: n)
      }
    }
    let length = CMBlockBufferGetDataLength(block)
    guard length > 4 && length <= 4 * 1024 * 1024 else { return nil }
    let first = out.count
    out.count = first + length
    let ok = out.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) -> Bool in
      guard let p = bytes.baseAddress,
        CMBlockBufferCopyDataBytes(
          block, atOffset: 0, dataLength: length, destination: p + first
        ) == noErr
      else { return false }
      var index = first
      while index < bytes.count {
        guard bytes.count - index >= 4 else { return false }
        let n = Int(UInt32(bigEndian: bytes.loadUnaligned(fromByteOffset: index, as: UInt32.self)))
        guard n > 1 && index + 4 + n <= bytes.count else { return false }
        bytes[index] = 0
        bytes[index + 1] = 0
        bytes[index + 2] = 0
        bytes[index + 3] = 1
        index += 4 + n
      }
      return true
    }
    return ok ? (out, sync) : nil
  }
}
