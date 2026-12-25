import Foundation

/// Takes the shared microphone: 48 kHz mono Int16.
protocol VoiceInput: AnyObject {
    func pushPCM(_ pcm: Data)
    var deliveredFrames: UInt { get }
    var droppedFrames: UInt { get }
}
extension SoloAudio: VoiceInput {}

/// 语音交互轻提示音类型：唤醒确认、收到指令开干、刹停确认。
enum VoiceChimeKind: Sendable {
    case wake, ack, stop
}

/// Whoever is on the other end of a call. FlightLive owns the phone and the
/// sharing, and decides whether a step reaches the screen. A call only asks.
@MainActor protocol PhoneCall: AnyObject {
    var voice: any VoiceInput { get }
    var alive: Bool { get }
    /// Whether dialling again could help after this call dropped.
    var mayRejoin: Bool { get }
    /// Fixed names and counts for the report. Never contents.
    var counters: [String: Int] { get }
    var errors: Int { get }
    /// When it last worked on something its owner asked for.
    var busyAt: Double { get }

    /// The screen and sound still arrive.
    var valid: (() -> Bool)? { get set }
    /// Taps can be sent right now. False while the controls are being repaired.
    var clear: (() -> Bool)? { get set }
    var perform: ((Gesture) async throws -> Bool)? { get set }
    var onConnected: (() async throws -> Void)? { get set }
    var onAnswer: ((String) -> Void)? { get set }
    var onCue: ((String) -> Void)? { get set }
    var onChime: ((VoiceChimeKind) -> Void)? { get set }
    var onInterruptSpeech: (() -> Void)? { get set }
    var onHeard: ((String, Bool) -> Void)? { get set }
    var onWorking: ((Bool) -> Void)? { get set }
    var onStepNote: ((String) -> Void)? { get set }
    var onTurnReceipt: ((TurnUsageReceipt) -> Void)? { get set }
    var onAsk: ((OwnerAsk) async -> Bool)? { get set }
    var onAsked: ((OwnerAsk) -> Void)? { get set }
    var onOwnerWait: ((String?) -> Void)? { get set }
    var onStep: ((SessionStep) -> Void)? { get set }
    var onFrame: (() -> Void)? { get set }
    var onError: ((FlightFault?) -> Void)? { get set }
    var onHangup: (() -> Void)? { get set }
    var onTrouble: ((String) -> Void)? { get set }

    /// Returns when the call is over. `earlier` is set when it is dialled again.
    func connect(account: GlideAccount, capture: PhoneCapture, earlier: String?) async throws
    /// Takes over what a dropped call knew.
    func resume(after previous: any PhoneCall)
    /// Turns on the microphone, once another app is in front.
    func arm()
    /// Pauses or resumes listening and actions without ending screen sharing.
    func setPaused(_ paused: Bool)
    /// Another app or screen is in front since `time`.
    func changeView(_ revision: UInt64, after time: Double)
    /// Steps planned before now no longer count.
    func fence()
    func noteSpoken(_ text: String)
    func say(_ text: String) -> Bool
    func answer(_ id: UUID, _ yes: Bool)
    func resolveOwnerWait(resume: Bool)
    func close()
}
extension PhoneCall {
    func resume(after previous: any PhoneCall) {}
    func setPaused(_ paused: Bool) {}
    func noteSpoken(_ text: String) {}
    func resolveOwnerWait(resume: Bool) {}
    var onCue: ((String) -> Void)? { get { nil } set {} }
    var onChime: ((VoiceChimeKind) -> Void)? { get { nil } set {} }
    var onInterruptSpeech: (() -> Void)? { get { nil } set {} }
    var onHeard: ((String, Bool) -> Void)? { get { nil } set {} }
    var onWorking: ((Bool) -> Void)? { get { nil } set {} }
    var onStepNote: ((String) -> Void)? { get { nil } set {} }
    var onTurnReceipt: ((TurnUsageReceipt) -> Void)? { get { nil } set {} }
    var onOwnerWait: ((String?) -> Void)? { get { nil } set {} }
}
extension PhoneSession: PhoneCall {
    var voice: any VoiceInput { input }
    var clear: (() -> Bool)? { get { nil } set {} }
}
