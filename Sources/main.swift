import AppKit
import ApplicationServices
import Carbon.HIToolbox

// MARK: - Task lifecycle

let blocked = "BLOCKED-" + String(UUID().uuidString.prefix(4)) + ":"

func makeInstructions(_ options: Options, hot: Bool) -> String {
  let open = "Press Control+Option+Command+J once to open the Skydive Result box."
  let destination =
    hot ? "When done, " + open : "Use the visible Skydive Result box for your reply."
  let task =
    options.demo
    ? "Use only Skydive Result. " + (hot ? open + " " : "")
      + "Solve the multiplication in its header. Return only the number."
    : options.task + options.format.instructions + " " + destination
  return task
    + " Verify that Skydive Result is visible. Enter the final answer in its Result field and press Return once. If blocked, start the answer with \(blocked) and explain briefly. Never type the reply elsewhere. Stop after submitting."
}

func receive(_ receiver: Receiver, _ session: Session, deadline: Double) throws -> String {
  var dismissed = false
  var nextCheck = now() + 0.5
  let timer = DispatchSource.makeTimerSource(queue: .main)
  timer.schedule(deadline: .now() + 0.035, repeating: 0.05, leeway: .milliseconds(10))
  timer.setEventHandler {
    if !interrupted && receiver.result == nil && now() >= nextCheck {
      dismissed = session.launcher() == nil && session.item("Show Composer") != nil
      nextCheck = now() + 0.5
    }
    if receiver.result != nil || receiver.cancelled || now() >= deadline || session.sky.isTerminated
      || interrupted || dismissed
    {
      timer.cancel()
      NSApp.stop(nil)
      if let event = NSEvent.otherEvent(
        with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: 0,
        windowNumber: 0, context: nil, subtype: 0, data1: 0, data2: 0)
      {
        NSApp.postEvent(event, atStart: true)
      }
    }
  }
  timer.resume()
  NSApp.run()
  if let result = receiver.result { return result }
  if interrupted || receiver.cancelled || dismissed {
    throw Failure("Cancelled without an answer.", 130)
  }
  if session.sky.isTerminated { throw Failure("Skydive exited without an answer.", 69) }
  throw Failure(
    receiver.shown
      ? "Timed out waiting for a reply. Check Skydive before retrying."
      : "Timed out before the reply shortcut was used. Check for completed actions before retrying with --panel.",
    2, "timeout")
}
func run() throws {
  #if LIVE
  if arguments.isEmpty || arguments.first == "--companion" || arguments.first?.hasPrefix("-psn_") == true {
    try Companion.launch()
    return
  }
  #endif
  #if PHONE
  if arguments.first == "iphone" {
    signal(SIGPIPE, SIG_IGN)
    try PhoneCLI.main(Array(arguments.dropFirst()))
    return
  }
  #endif
  if preFlags.contains("-h") || preFlags.contains("--help") {
    print(help)
    return
  }
  if preFlags.contains("--version") {
    if wantsJSON {
      console.emit(["ok": true, "version": version])
    } else {
      print("skydive-mac-cli \(version)")
    }
    return
  }
  let options = try Options(arguments)
  console.timing = options.timing
  console.interactive =
    !options.quiet && !options.json && isatty(STDERR_FILENO) == 1
    && ProcessInfo.processInfo.environment["TERM"] != "dumb"
  guard
    ProcessInfo.processInfo.isOperatingSystemAtLeast(
      OperatingSystemVersion(majorVersion: 26, minorVersion: 0, patchVersion: 0))
  else {
    throw Failure("Skydive requires macOS 26 or newer.", 69, "macos_version")
  }
  try acquireLock()
  defer { console.erase() }
  signal(SIGPIPE, SIG_IGN)
  installSignals()
  if options.install {
    do { try Installer.install(project: options.project) } catch let error as Failure {
      throw error
    } catch {
      throw Failure(
        "Could not install the bundled skill. Verify destination permissions and use --setup for app-only setup.",
        69, "installer")
    }
    if !options.json { print("Skill ready in " + Installer.installed.joined(separator: ", ")) }
  }
  let (target, cold) = try Setup.resolve(options)
  let session = Session(target)
  if cold {
    try session.settleAfterLaunch()
  } else if !options.check, !options.noActivate, session.launcher() != nil, session.idle(),
    session.field() == nil
  {
    session.refreshLauncher()
  }
  try session.check()
  // Only probe compatible local metadata before composing. Explicit window
  // requests never open a task database. No fallback path can resend a task.
  let store = try preferredStore(options) { try TitleStore() }
  let preferred = store != nil ? "title" : options.panel ? "panel" : "shortcut"
  if options.noActivate && !session.warm { throw Session.coldComposer }
  if options.check || options.setup {
    console.erase()
    if options.json {
      var status: [String: Any] = [
        "ok": true, "ready": true, "composer": session.opened ? "closed" : "empty",
        "version": version, "launched": cold, "accessibility": true,
      ]
      status["composer_warm"] = session.warm
      status["preferred_mode"] = preferred
      if !options.usesWindow { status["title_available"] = store != nil }
      console.emit(status)
    } else {
      let state =
        session.opened ? "composer closed" : session.warm ? "composer ready" : "composer open"
      print("Ready (\(state), \(preferred) replies)")
      if options.setup {
        if options.install { print("Open a new agent session and ask it to use Skydive.") }
        print("Try a real task with npx -y skydive-mac-cli --demo")
      }
    }
    return
  }
  console.stage("Starting", live: "Opening Skydive")
  if let store {
    console.mode = "title"
    let reply = try titleTask(TitleRequest(format: options.format), options, session, store)
    if reply.blocked { throw Failure(reply.answer, 4) }
    try Answer(reply.answer, format: reply.lines ? .lines : options.format).output(
      envelope: options.json)
    return
  }
  if !options.usesWindow {
    console.note("Local task titles unavailable. Using a reply window.")
  }
  let app = NSApplication.shared
  app.setActivationPolicy(.accessory)
  let receiver = Receiver(demo: options.demo)
  let shortcut = ReplyShortcut(receiver)
  let hot = !options.panel && shortcut.register()
  console.mode = hot || options.shortcut ? "shortcut" : "panel"
  if !hot && options.shortcut {
    throw Failure(
      "Reply shortcut unavailable. Use --panel for a visible reply window.", 69,
      "shortcut_unavailable")
  }
  if !hot && !options.panel {
    console.fallback = "shortcut_unavailable"
    console.note("Reply shortcut unavailable. Using the visible panel.")
  }
  var completed = false
  defer {
    receiver.armed = false
    receiver.window.orderOut(nil)
    console.erase()
    session.finish(cancel: !completed)
    shortcut.release()
    console.stage("Finished")
  }
  let instructions = makeInstructions(options, hot: hot)
  try checkTaskLength(instructions)
  try session.prepare(instructions)
  if !hot { receiver.show(focus: false) }
  receiver.armed = true
  let deadline = now() + options.timeout
  try session.submit()
  let answer = try receive(receiver, session, deadline: deadline)
  completed = true
  console.stage("Received")
  if answer.hasPrefix(blocked) {
    throw Failure(
      String(answer.dropFirst(blocked.count)).trimmingCharacters(in: .whitespacesAndNewlines), 4)
  }
  if options.demo {
    if options.timing { console.note("Demo used \(receiver.a) × \(receiver.b)") }
    if answer != receiver.expected {
      throw Failure("Demo failed. Expected \(receiver.expected), received \(answer).", 3)
    }
  }
  try Answer(answer, format: options.format).output(envelope: options.json)
}
do {
  try run()
} catch {
  let error =
    interrupted
    ? Failure("Cancelled.", 130) : (error as? Failure ?? Failure("Unable to read input."))
  console.erase()
  if wantsJSON {
    console.emit([
      "help": Setup.guide, "ok": false, "code": error.code, "kind": error.kind,
      "error": error.message,
      "retryable": (!submitted && error.kind == "busy"),
    ])
  } else {
    stderrWrite("skydive-mac-cli: " + error.message + "\n")
  }
  exit(error.code)
}
