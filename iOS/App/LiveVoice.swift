import Foundation

/// Turns the shared microphone into what a service takes, in pieces of 50 ms.
final class LiveVoice: VoiceInput, @unchecked Sendable {
    private let lock = NSLock()
    private var on = false, stopped = false
    private var piece = [Int16]()
    private var sum: Int32 = 0, taken: Int32 = 0
    private let every: Int32, whole: Int
    init(rate: Int) { every = Int32(48_000 / rate); whole = rate / 20 }
    private var delivered: UInt = 0, dropped: UInt = 0, loud = 0.0
    private var output: ((Data) -> Void)?

    var send: ((Data) -> Void)? {
        get { lock.withLock { output } }
        set { lock.withLock { output = newValue } }
    }
    var enabled: Bool {
        get { lock.withLock { on } }
        set { lock.withLock { on = newValue && !stopped; if !on { piece.removeAll(); sum = 0; taken = 0 } } }
    }
    func stop() { lock.withLock { on = false; stopped = true; output = nil; piece.removeAll() } }
    var deliveredFrames: UInt { lock.withLock { delivered } }
    var droppedFrames: UInt { lock.withLock { dropped } }
    /// When something was last loud enough to be speech.
    var lastLoud: Double { lock.withLock { loud } }

    func pushPCM(_ pcm: Data) {
        let ready: [Data] = lock.withLock {
            guard on, output != nil else { return [] }
            var pieces = [Data](), peak: Int32 = 0
            pcm.withUnsafeBytes { raw in
                for sample in raw.bindMemory(to: Int16.self) {
                    let value = Int32(Int16(littleEndian: sample))
                    peak = max(peak, abs(value))
                    sum += value
                    taken += 1
                    guard taken == every else { continue }
                    piece.append(Int16(clamping: sum / every).littleEndian)
                    sum = 0
                    taken = 0
                    if piece.count == whole {
                        pieces.append(piece.withUnsafeBufferPointer { Data(buffer: $0) })
                        piece.removeAll(keepingCapacity: true)
                    }
                }
            }
            if peak > 2400 { loud = ProcessInfo.processInfo.systemUptime }
            delivered += UInt(pcm.count / 2)
            return pieces
        }
        guard !ready.isEmpty, let output = lock.withLock({ output }) else { return }
        ready.forEach(output)
    }
}
