import Foundation

@main struct BridgeTest {
    static func main() throws {
        let ring = MicrophoneSamples()
        let tick = MicrophoneSamples.tick
        func next() -> Data {
            var output = Data(count: tick)
            output.withUnsafeMutableBytes { ring.read($0.baseAddress!) }
            return output
        }
        let zero = Data(repeating: 0, count: tick)
        ring.append(Data([9]))
        ring.append(Data(repeating: 1, count: tick * 2))
        precondition(next() == zero)
        ring.append(Data(repeating: 2, count: tick + 6))
        precondition(next() == Data(repeating: 1, count: tick))
        precondition(next() == Data(repeating: 1, count: tick))
        precondition(next() == Data(repeating: 2, count: tick))
        precondition(next() == Data(repeating: 2, count: 6) + zero.dropLast(6))
        precondition(next() == zero)
        for i in 1...32 { ring.append(Data(repeating: UInt8(i), count: tick)) }
        for i in 17...32 { precondition(next() == Data(repeating: UInt8(i), count: tick)) }
        ring.append(Data(repeating: 9, count: 18 * tick))
        ring.reset()
        precondition(next() == zero)
        let bridge = AudioBridge()
        precondition(!bridge.routeValid && !bridge.anyInputClient && !bridge.isUsingInput(pid: getpid()))
        precondition(AudioBridge.executablePath(of: getpid())?.hasSuffix("/audio") == true)
        precondition(AudioBridge.isAllowedVoiceReader(pid: 42, skydivePID: 42, bundleID: nil, executablePath: nil))
        precondition(AudioBridge.isAllowedVoiceReader(pid: 1209, skydivePID: 42, bundleID: "com.apple.replayd",
                                                      executablePath: "/usr/libexec/replayd"))
        precondition(!AudioBridge.isAllowedVoiceReader(pid: 1209, skydivePID: 42, bundleID: "com.apple.replayd",
                                                       executablePath: "/tmp/replayd"))
        precondition(!AudioBridge.isAllowedVoiceReader(pid: 1209, skydivePID: 42, bundleID: "com.example.other",
                                                       executablePath: "/usr/libexec/replayd"))
        precondition(!AudioBridge.isAllowedVoiceReader(pid: 999, skydivePID: 42, bundleID: nil,
                                                       executablePath: "/usr/bin/say"))
        bridge.stop()
        let source = URL(fileURLWithPath: CommandLine.arguments[1])
        let fixture = Bundle(url: URL(fileURLWithPath: CommandLine.arguments[2]))!
        let packaged = MicrophoneInstaller.bundledDriver(in: fixture)
        precondition(packaged?.standardizedFileURL.path == source.standardizedFileURL.path)
        let distribution = try MicrophoneInstaller.requirement(team: "A12BC34DEF", developerID: true)
        precondition(distribution.contains("1.2.840.113635.100.6.1.13") && distribution.contains("A12BC34DEF"))
        for invalid in ["", "BAD'QUOTES", "1234567890\n", "12345678901"] {
            let bad = try? MicrophoneInstaller.requirement(team: invalid, developerID: false)
            precondition(bad == nil)
        }
        let commands = try MicrophoneInstaller.installCommand(source)
        precondition(commands.contains("--all-architectures -R=") && commands.contains("io.github.pallavag.skydive-live.microphone"))
        try commands.write(to: source.deletingLastPathComponent().appendingPathComponent("installer.sh"),
                           atomically: true, encoding: .utf8)
        print("Audio buffering and idle-state tests passed")
    }
}
