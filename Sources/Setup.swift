import AppKit
import ApplicationServices
import Security

/// Launch via ChatGPT so a new Skydive process inherits its normal account session.
enum Setup {
  static let skyID = "com.openai.sky.dive"
  static let chatID = "com.openai.codex"
  static let guide = "https://help.openai.com/en/articles/20001745-using-skydive-on-your-mac"

  static func apps(_ id: String) -> [NSRunningApplication] {
    NSRunningApplication.runningApplications(withBundleIdentifier: id).filter { !$0.isTerminated }
  }
  static func requirement(_ id: String) throws -> SecRequirement {
    var req: SecRequirement?
    let spec =
      "anchor apple generic and identifier \"\(id)\" and certificate leaf[subject.OU] = \"2DC432GLL2\""
    guard SecRequirementCreateWithString(spec as CFString, [], &req) == errSecSuccess, let req
    else {
      throw Failure("Cannot validate the OpenAI app signature.", 69, "identity")
    }
    return req
  }
  static func verify(_ app: NSRunningApplication, _ id: String) throws {
    var code: SecCode?
    let attributes = [kSecGuestAttributePid as String: app.processIdentifier] as CFDictionary
    let req = try requirement(id)
    guard SecCodeCopyGuestWithAttributes(nil, attributes, [], &code) == errSecSuccess, let code,
      SecCodeCheckValidity(code, [], req) == errSecSuccess
    else {
      throw Failure(
        "Could not verify the running OpenAI app. Open the official Mac app and retry --check.", 69,
        "identity")
    }
  }

  static func permissions(prompt: Bool) throws {
    let desktop = CGSessionCopyCurrentDictionary() as? [String: Any]
    guard let desktop, desktop["CGSSessionScreenIsLocked"] as? Bool != true,
      desktop["kCGSSessionOnConsoleKey"] as? Bool != false
    else {
      throw Failure("Use a local, unlocked macOS desktop session.", 69, "desktop")
    }
    if prompt && !AXIsProcessTrusted() {
      let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
      _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }
    if prompt && AXIsProcessTrusted() && !CGPreflightPostEventAccess() {
      _ = CGRequestPostEventAccess()
    }
    guard AXIsProcessTrusted(), CGPreflightPostEventAccess() else {
      throw Failure(
        "Run --setup in the same host. In System Settings → Privacy & Security → Accessibility, allow the calling app or terminal, reopen it if needed, then run --check.",
        77, "accessibility")
    }
  }

  static func host() throws -> NSRunningApplication {
    if let running = apps(chatID).first {
      try verify(running, chatID)
      return running
    }
    guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: chatID) else {
      throw Failure(
        "Install the current ChatGPT Mac app, sign in, then select Skydive in its sidebar.", 69,
        "chatgpt_missing")
    }
    var code: SecStaticCode?
    let req = try requirement(chatID)
    guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
      SecStaticCodeCheckValidity(code, [], req) == errSecSuccess
    else {
      throw Failure(
        "Open the official ChatGPT Mac app manually. Unable to verify its signature.", 69,
        "identity")
    }
    var finished = false
    NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration()) {
      _, _ in finished = true
    }
    waitFor(14, every: 0.12) { finished }
    guard let app = apps(chatID).first else {
      throw Failure(
        "Open ChatGPT on this Mac and sign in before running --setup.", 69, "chatgpt_launch")
    }
    try verify(app, chatID)
    return app
  }

  /// Traverse only container roles and exact button labels. Never type into ChatGPT.
  static func launchButton(_ root: AX) -> AX? {
    guard let windows = attr(root, "Windows") as? [AX] else { return nil }
    var queue = Array(windows.prefix(4))
    var index = 0
    let deadline = now() + 1.5
    while index < min(queue.count, 1600), now() < deadline {
      let e = queue[index]
      index += 1
      let role = str(e, "Role")
      if role == "AXButton", on(e, "Enabled"),
        str(e, "Title") == "Open Skydive" || str(e, "Description") == "Open Skydive"
      {
        return e
      }
      if [
        "AXGroup", "AXWindow", "AXWebArea", "AXScrollArea", "AXSplitGroup", "AXToolbar",
        "AXSection",
      ].contains(role) {
        queue.append(contentsOf: children(e).prefix(70))
      }
    }
    return nil
  }

  static func pressLaunchButton(_ button: AX, app: NSRunningApplication) -> Bool {
    var names: CFArray?
    AXUIElementCopyActionNames(button, &names)
    if (names as? [String])?.contains("AXPress") == true {
      return AXUIElementPerformAction(button, kAXPressAction as CFString) == .success
    }
    // Some versions expose a pointer-only button. Require a fresh system-wide
    // hit test for that exact control, not just an approximate location.
    guard app.isActive, let pos = attr(button, "Position"), let size = attr(button, "Size"),
      CFGetTypeID(pos) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID()
    else { return false }
    var p = CGPoint.zero
    var s = CGSize.zero
    guard AXValueGetValue(pos as! AXValue, .cgPoint, &p),
      AXValueGetValue(size as! AXValue, .cgSize, &s), s.width > 0, s.height > 0
    else { return false }
    p.x += s.width / 2
    p.y += s.height / 2
    var hit: AX?
    let system = AXUIElementCreateSystemWide()
    let matched = waitFor(0.6, every: 0.05) {
      AXUIElementCopyElementAtPosition(system, Float(p.x), Float(p.y), &hit)
      var pid: pid_t = 0
      guard let hit, AXUIElementGetPid(hit, &pid) == .success, pid == app.processIdentifier,
        str(hit, "Role") == "AXButton", on(hit, "Enabled")
      else { return false }
      return str(hit, "Title") == "Open Skydive" || str(hit, "Description") == "Open Skydive"
    }
    guard matched, app.isActive, !interrupted,
      let down = CGEvent(
        mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: p, mouseButton: .left
      ),
      let up = CGEvent(
        mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: p, mouseButton: .left)
    else { return false }
    for event in [down, up] {
      event.flags = []
      event.setIntegerValueField(.mouseEventClickState, value: 1)
      event.post(tap: .cghidEventTap)
    }
    return true
  }

  static func resolve(_ options: Options) throws -> (NSRunningApplication, Bool) {
    try permissions(prompt: options.setup || (!options.check && !options.noLaunch))
    let cold = apps(skyID).isEmpty
    if cold {
      guard !options.check && !options.noLaunch else {
        throw Failure(
          "Skydive is closed. Run skydive-mac-cli --setup to open it through ChatGPT.", 69,
          "skydive_closed")
      }
      console.stage("Launching", live: "Opening Skydive through ChatGPT")
      let chat = try host()
      if apps(skyID).isEmpty {
        _ = chat.activate(options: [])
        waitFor(1.2, every: 0.055) { chat.isActive }
        let root = AXUIElementCreateApplication(chat.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 0.5)
        var button: AX?
        waitFor(9, every: 0.35) {
          if !apps(skyID).isEmpty { return true }
          button = launchButton(root)
          return button != nil
        }
        try checkInterrupt()
        if apps(skyID).isEmpty {
          guard let button, pressLaunchButton(button, app: chat)
          else {
            throw Failure(
              "Show the ChatGPT sidebar, select Skydive, and finish setup. Check sign-in and availability if the button is missing.",
              69, "open_skydive")
          }
        }
      }
      waitFor(15, every: 0.1) {
        !apps(skyID).isEmpty && apps(skyID).first?.isFinishedLaunching == true
      }
      try checkInterrupt()
    }
    let matches = apps(skyID)
    guard !matches.isEmpty else {
      throw Failure(
        "Skydive did not start. Open it from ChatGPT and complete setup.", 69, "open_skydive")
    }
    guard matches.count == 1, let app = matches.first else {
      throw Failure("Close extra copies of Skydive, then retry --check.", 75, "multiple_instances")
    }
    try verify(app, skyID)
    return (app, cold)
  }
}
