import Foundation

extension PhoneCLI {
  static func invoke(_ args: [String]) throws {
    let a = args.filter { $0 != "--json" }
    guard let op = a.first else { return }
    if op != "run" && a.count != 1 { throw Failure("Use iphone --help.", 64) }
    let result: Object
    switch op {
    case "serve":
      try PhoneService(PhoneConfig.read()).serve()
      return
    case "status", "stop", "cancel":
      result = PhoneIO.call(op) ?? ["ok": true, "running": false, "ready": false]
    case "start":
      if let r = PhoneIO.call("status") {
        result = r
      } else {
        let p = Process()
        p.executableURL = Bundle.main.executableURL
        p.arguments = ["iphone", "serve"]
        let url = PhoneConfig.folder.appendingPathComponent("events.log")
        if !FileManager.default.fileExists(atPath: url.path) {
          FileManager.default.createFile(atPath: url.path, contents: nil)
        }
        let f = try FileHandle(forWritingTo: url)
        try f.seekToEnd()
        p.standardOutput = f
        p.standardError = f
        p.standardInput = FileHandle.nullDevice
        try p.run()
        try f.close()
        let began = now()
        var reply: Object?
        for _ in 0..<300 {
          Thread.sleep(forTimeInterval: 0.25)
          if !p.isRunning { break }
          reply = PhoneIO.call("status")
          if reply?["ready"] as? Bool == true || (reply != nil && now() - began > 10) { break }
        }
        guard let r = reply else {
          throw Failure("Could not start. Run iphone serve for the diagnostic.", 69, "start_failed")
        }
        result = r
      }
    case "view", "run":
      guard op == "view" || a.count == 2 else {
        throw Failure("Pass a quoted iPhone task or - for stdin.", 64)
      }
      let body =
        op == "view"
        ? ""
        : a[1] == "-"
          ? (String(data: FileHandle.standardInput.readDataToEndOfFile(), encoding: .utf8) ?? "")
          : a[1]
      guard let r = PhoneIO.call(op, body) else {
        submitted = op == "run"
        throw Failure(
          "No reply. Check iphone status and the phone before retrying.", 69, "unconfirmed")
      }
      result = r
    default: throw Failure("Use iphone --help.", 64)
    }
    if wantsJSON {
      var payload = result
      payload["version"] = version
      payload["submitted"] = result["submitted"] as? Bool ?? false
      if let data = try? JSONSerialization.data(
        withJSONObject: payload, options: [.sortedKeys, .withoutEscapingSlashes])
      {
        FileHandle.standardOutput.write(data + Data([10]))
      }
    } else if let message = result["answer"] as? String {
      print(message)
    } else if result["ok"] as? Bool == false {
      stderrWrite((result["error"] as? String ?? result["kind"] as? String ?? "Not ready") + "\n")
    } else if op == "view" {
      print("Opening iPhone…")
    } else if result["running"] as? Bool == false {
      print("Skydive Remote is off.")
    } else {
      let path = result["transport"] as? String == "tailscale" ? "Tailscale" : "Wi-Fi"
      let shortcut = result["listening"] as? Bool == true ? " · dictation shortcut ready" : ""
      print("Mobile Dive · " + (result["control"] as? String ?? "starting") + " · " + path + shortcut)
    }
    if result["ok"] as? Bool == false { exit(1) }
  }
}
