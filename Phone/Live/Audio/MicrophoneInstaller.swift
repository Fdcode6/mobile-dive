import Foundation
import CryptoKit
import Security

enum MicrophoneInstaller {
    static let name = "SkydiveMicrophone.driver"
    private static let installed = "/Library/Audio/Plug-Ins/HAL/" + name
    // Executable bundles belong in PlugIns so nested signing and Gatekeeper
    // can inspect the driver independently of the app's resource envelope.
    static func bundledDriver(in app: Bundle = .main) -> URL? {
        guard let url = app.builtInPlugInsURL?.appendingPathComponent(name, isDirectory: true),
              let info = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
              info.isDirectory == true, info.isSymbolicLink == false else { return nil }
        return url
    }

    static var bundled: Bool { bundledDriver() != nil }

    private static let driverID = "io.github.pallavag.skydive-live.microphone"
    private static let distribution = "certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate leaf[field.1.2.840.113635.100.6.1.13] exists"
    private static let invalid = AudioBridge.Issue("The microphone signature doesn’t match Mobile Dive. Reinstall the Mac app.")

    static func requirement(team: String, developerID: Bool) throws -> String {
        guard team.range(of: "^[A-Z0-9]{10}$", options: .regularExpression) != nil,
              team.utf8.count == 10 else { throw invalid }
        let base = "anchor apple generic and identifier \"\(driverID)\" and certificate leaf[subject.OU] = \"\(team)\""
        return developerID ? base + " and " + distribution : base
    }

    private static func signature(_ text: String) throws -> SecRequirement {
        var result: SecRequirement?
        guard SecRequirementCreateWithString(text as CFString, [], &result) == errSecSuccess,
              let result else { throw invalid }
        return result
    }

    // A local ad hoc compiler build has no team. Signed development and
    // distribution apps pin the driver to their own signing team. A public
    // build additionally requires Developer ID, even if locally re-packaged.
    static func approvedDriver(_ driver: URL) throws -> String {
        var program: SecCode?
        var code: SecStaticCode?
        var info: CFDictionary?
        let requirementText: String
        guard SecCodeCopySelf([], &program) == errSecSuccess, let program,
              SecCodeCopyStaticCode(program, [], &code) == errSecSuccess, let code,
              SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess
        else { throw invalid }
        if let team = (info as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String {
            let signedForRelease = try signature("anchor apple generic and " + distribution)
            requirementText = try requirement(team: team, developerID: SecCodeCheckValidity(program, [], signedForRelease) == errSecSuccess)
        } else {
            #if LIVE_ADHOC
            requirementText = "identifier \"\(driverID)\""
            #else
            throw invalid
            #endif
        }
        var bundled: SecStaticCode?
        guard SecStaticCodeCreateWithPath(driver as CFURL, [], &bundled) == errSecSuccess, let bundled,
              try SecStaticCodeCheckValidity(bundled, SecCSFlags(rawValue: kSecCSCheckAllArchitectures),
                                             signature(requirementText)) == errSecSuccess
        else { throw invalid }
        return requirementText
    }

    // Trigger only from the Install button. Tell the user that this one-time
    // install restarts Mac audio, and run it off the main thread.
    static func install() throws {
        guard let driver = bundledDriver() else {
            throw AudioBridge.Issue("The microphone driver is missing. Reinstall the Mac companion.")
        }
        guard !FileManager.default.fileExists(atPath: installed) else {
            throw AudioBridge.Issue("Skydive Microphone is already installed. Restart the Mac and try again.")
        }
        let script = try installCommand(driver)
        // Pass the shell script as a single AppleScript argument. Do not
        // interpolate any paths in AppleScript source.
        let request = Process()
        request.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        request.arguments = ["-e", """
            on run argv
                do shell script (item 1 of argv) with administrator privileges with prompt "Install Skydive Microphone and restart Mac audio. Calls may disconnect."
            end run
            """, script]
        let errors = Pipe()
        request.standardError = errors
        request.standardOutput = FileHandle.nullDevice
        try request.run()
        let detail = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        request.waitUntilExit()
        if request.terminationStatus != 0 {
            if detail.contains("(-128)") {
                throw AudioBridge.Issue("Installation cancelled.")
            }
            throw AudioBridge.Issue("Couldn’t install the microphone. Confirm the administrator prompt and try again.")
        }
        for _ in 0..<80 {
            if AudioBridge.availableUID == "SkydiveLiveMicrophone_UID" { return }
            Thread.sleep(forTimeInterval: 0.125)
        }
        throw AudioBridge.Issue("The driver is installed. Restart your Mac to finish loading Skydive Microphone.")
    }

    // Only three fixed files are needed. Stage them in a private root-owned
    // folder, verify digests after copying, then verify the bundle signature.
    static func installCommand(_ driver: URL) throws -> String {
        func quoted(_ path: String) -> String {
            "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
        }
        let policy = try approvedDriver(driver)
        var commands = [
            "set -eu",
            "umask 022",
            "base=/Library/Audio/Plug-Ins/HAL",
            "dest=\"$base/SkydiveMicrophone.driver\"",
            "test ! -e \"$dest\" && test ! -L \"$dest\" || exit 2",
            "tmp=$(/usr/bin/mktemp -d \"$base/.skydive.XXXXXXXX\")",
            "trap '/bin/rm -r \"$tmp\"' EXIT",
            "bundle=\"$tmp/SkydiveMicrophone.driver\"",
            "cd \"$tmp\"",
            "/bin/mkdir -p \"$bundle/Contents/MacOS\" \"$bundle/Contents/_CodeSignature\""
        ]
        for (path, permissions) in [("Info.plist", "644"), ("_CodeSignature/CodeResources", "644"),
                                    ("MacOS/SkydiveMicrophone", "755")] {
            let file = driver.appendingPathComponent("Contents/" + path)
            guard try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
                throw AudioBridge.Issue("Invalid microphone driver. Reinstall the Mac companion.")
            }
            let digest = SHA256.hash(data: try Data(contentsOf: file)).map { String(format: "%02x", $0) }.joined()
            let target = "\"$bundle/Contents/\(path)\""
            commands.append("/usr/bin/install -o root -g wheel -m \(permissions) \(quoted(file.path)) \(target)")
            commands.append("test \"$(/usr/bin/shasum -a 256 \(target) | /usr/bin/cut -c 1-64)\" = '\(digest)'")
        }
        commands += [
            "/usr/bin/codesign --verify --strict --all-architectures -R=\(quoted(policy)) \"$bundle\"",
            "test ! -e \"$dest\" && test ! -L \"$dest\" || exit 2",
            "/bin/mv \"$bundle\" \"$dest\"",
            "/usr/bin/killall coreaudiod || true"
        ]
        return commands.joined(separator: "\n")
    }
}
