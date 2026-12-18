import Foundation

/// Cross-queue gate for admission, dispatch and resumed media. Each pause
/// invalidates every input ticket issued on a previous pair of streams.
final class VoiceFreshness: @unchecked Sendable {
  private let lock = NSLock()
  private var audio: Double?
  private var video: Double?
  private var audioSince: Double?
  private var held = false
  private var epoch = 0

  func heard(at t: Double) {
    lock.withLock {
      if audio.map({ t - $0 > 0.30 }) ?? true { audioSince = t }
      audio = t
    }
  }
  func displayed(at t: Double) { lock.withLock { video = t } }

  func pause() {
    lock.withLock {
      epoch += 1
      held = true
      audio = nil
      audioSince = nil
      video = nil
    }
  }

  func resume(at t: Double) -> Bool {
    lock.withLock {
      guard held, let audio, let audioSince, let video,
        audio - audioSince >= 0.20, (0..<0.30).contains(t - audio),
        (0..<1).contains(t - video) else { return false }
      held = false
      return true
    }
  }

  func ticket(at t: Double) -> Int? {
    lock.withLock {
      guard !held, let audio, let video, (0..<0.65).contains(t - audio),
        (0..<4.0).contains(t - video) else { return nil }
      return epoch
    }
  }
  func canSend(at t: Double) -> Bool { ticket(at: t) != nil }
}
