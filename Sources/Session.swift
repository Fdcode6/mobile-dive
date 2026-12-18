import AppKit
import ApplicationServices
import Carbon.HIToolbox

// MARK: - Accessibility
typealias AX = AXUIElement
func attr(_ e: AX, _ key: String) -> CFTypeRef? {
  var v: CFTypeRef?
  AXUIElementCopyAttributeValue(e, ("AX" + key) as CFString, &v)
  return v
}
func str(_ e: AX, _ k: String) -> String { attr(e, k) as? String ?? "" }
func on(_ e: AX, _ k: String) -> Bool { (attr(e, k) as? NSNumber)?.boolValue == true }
func children(_ e: AX) -> [AX] { attr(e, "Children") as? [AX] ?? [] }
func find(_ e: AX, depth: Int = 9, matching: (AX) -> Bool) -> AX? {
  if matching(e) { return e }
  if depth > 0 {
    for c in children(e) {
      if let found = find(c, depth: depth - 1, matching: matching) { return found }
    }
  }
  return nil
}

func value(_ e: AX) -> String? { attr(e, "Value") as? String }
final class Session {
  let sky: NSRunningApplication
  let root: AX
  var opened = false
  var requested = false, sent = false, confirmed = false
  var prompt = ""
  static let prefix = "Task: "
  init(_ app: NSRunningApplication) {
    sky = app
    root = AXUIElementCreateApplication(app.processIdentifier)
    AXUIElementSetMessagingTimeout(root, 1.0)
  }
  func refreshLauncher() {
    // SwiftUI can render a placeholder before it exposes the text area.
    guard launcher() != nil, idle(), item("Hide Composer") != nil, field() == nil else { return }
    _ = sky.hide()
    pauseFor(0.15)
    _ = sky.unhide()
    pauseFor(0.15)
    _ = sky.activate(options: [])
    waitFor(1.2) { self.field() != nil }
  }
  func settleAfterLaunch() throws {
    // Cold launches can show the backdrop long before the editor is ready.
    let refreshAt = now() + 1.35
    var refreshed = false
    var switched = false
    var stableSince: Double?
    let ready = waitFor(12, every: 0.12) {
      if now() > refreshAt && !refreshed && self.item("Hide Composer") != nil {
        refreshed = true
        self.refreshLauncher()
      }
      if !switched && self.item("Stop Voice") != nil {
        switched = self.press("Stop Voice")
        if switched { console.note("Switched the new Skydive session to text.") }
      }
      let filled =
        self.launcher() == nil
        ? self.item("Show Composer") != nil
        : (self.item("Hide Composer") != nil && self.field() != nil)
      if !filled || !self.idle() {
        stableSince = nil
        return false
      }
      if let start = stableSince { return now() - start > 0.75 }
      stableSince = now()
      return false
    }
    try checkInterrupt()
    guard ready else {
      throw Failure(
        "Finish sign-in and Skydive onboarding in ChatGPT. Grant Skydive screen recording and accessibility, then repeat --setup.",
        69, "onboarding")
    }
    if let editor = field(), value(editor) == "" { requested = true }
  }
  func item(_ name: String) -> AX? {
    guard let bar = attr(root, "MenuBar"), CFGetTypeID(bar) == AXUIElementGetTypeID(),
      let session = children(bar as! AX).first(where: { str($0, "Title") == "Session" }),
      let menu = children(session).first
    else { return nil }
    return children(menu).first { str($0, "Title") == name && on($0, "Enabled") }
  }
  @discardableResult func press(_ name: String) -> Bool {
    guard let e = item(name) else { return false }
    return AXUIElementPerformAction(e, kAXPressAction as CFString) == .success
  }
  func launcher() -> AX? {
    (attr(root, "Windows") as? [AX])?.first { str($0, "Title") == "Skydive Launcher" }
  }
  func field() -> AX? {
    guard let w = launcher() else { return nil }
    return find(w) { str($0, "Role") == "AXTextArea" && str($0, "Description") == "Instructions" }
  }
  func idle() -> Bool { item("Stop Skydive") == nil && item("Stop Voice") == nil }
  func check() throws {
    opened = item("Show Composer") != nil
    guard idle(), item("Stop Skydive and Hide Composer") == nil else {
      throw Failure("Skydive is already in use. Finish the current session first.", 75)
    }
    guard opened || item("Hide Composer") != nil else {
      throw Failure("Cannot find the Skydive Session menu. Check the app version and language.", 69)
    }
    if opened && launcher() != nil {
      throw Failure("Skydive is transitioning. Try again when idle.", 75)
    }
    if !opened {
      guard let existing = field(), value(existing) == "" else {
        throw Failure("Skydive has a draft or is changing state. Left it untouched.", 75, "draft")
      }
    }
  }
  func openComposer() throws -> AX {
    try checkInterrupt()
    guard idle(), item("Stop Skydive and Hide Composer") == nil else {
      throw Failure("Skydive is already in use.", 75)
    }
    if opened {
      guard press("Show Composer") else { throw Failure("Could not open the composer.", 69) }
      requested = true
    }
    var changedVoice = false
    let ready = waitFor(6, every: 0.045) {
      if self.requested && !changedVoice && self.item("Stop Voice") != nil {
        changedVoice = self.press("Stop Voice")
        if changedVoice { console.note("Skydive opened in voice mode. Switching to text.") }
      }
      return self.field() != nil && self.item("Stop Voice") == nil
    }
    try checkInterrupt()
    guard ready, let f = field(), value(f) == "" else {
      throw Failure("No empty text composer. Check Skydive setup, permissions and drafts.", 75)
    }
    console.stage("Composer ready", live: "Preparing task")
    return f
  }
  // PID-targeted events only. No global typing and no system pasteboard.
  func key(_ code: CGKeyCode, _ text: String? = nil) throws {
    try checkInterrupt()
    guard !sky.isTerminated else { throw Failure("Skydive exited.", 69) }
    guard let down = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true),
      let up = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: false)
    else { throw Failure("Unable to create keyboard events.", 77) }
    for event in [down, up] {
      event.flags = []
      if let text {
        let u = Array(text.utf16)
        event.keyboardSetUnicodeString(stringLength: u.count, unicodeString: u)
      }
      event.postToPid(sky.processIdentifier)
    }
  }
  // A running Skydive can keep its own key window while another app is frontmost.
  // AXFocused by itself is unreliable when the composer has just reopened.
  var warm: Bool {
    guard let w = launcher(), let key = attr(root, "FocusedWindow"), CFEqual(w, key),
      let editor = field(), value(editor) == ""
    else { return false }
    return true
  }
  static let coldComposer = Failure(
    "Skydive needs keyboard focus. Use --keep-open without --no-activate if a focus switch is acceptable.",
    69, "composer_focus")

  // hide() is asynchronous. Check actual focus and the typed prefix.
  func begin(_ f: AX, conservative: Bool = false, noActivate: Bool = false) throws -> Bool {
    guard value(f) == "" else { return false }
    if !on(f, "Focused") {
      guard !noActivate else { return false }
      _ = sky.hide()
      pauseFor(conservative ? 0.42 : 0.045)
      waitFor(0.25) { !self.sky.isActive }
      if conservative {
        _ = sky.unhide()
        pauseFor(0.30)
      }
      _ = sky.activate(options: [])
      guard waitFor(0.65, { self.sky.isActive }) else { return false }
      if conservative { pauseFor(0.38) }
    }
    guard let target = field(), value(target) == "", item("Stop Voice") == nil else { return false }
    if noActivate && (!warm || !on(target, "Focused")) { return false }
    try key(0, Self.prefix)
    return waitFor(0.5) { on(target, "Focused") && value(target) == Self.prefix }
  }
  func prepare(_ instructions: String, preferWarm: Bool = false, noActivate: Bool = false) throws {
    try checkTaskLength(instructions)
    if noActivate && (opened || !warm) { throw Self.coldComposer }
    let initial = try openComposer()
    if preferWarm && warm && !on(initial, "Focused") {
      _ = AXUIElementSetAttributeValue(initial, kAXFocusedAttribute as CFString, kCFBooleanTrue)
      waitFor(0.12) { on(initial, "Focused") }
    }
    if noActivate && (!warm || !on(initial, "Focused")) { throw Self.coldComposer }
    prompt = Self.prefix + instructions
    if try !begin(initial, noActivate: noActivate) {
      if noActivate { throw Self.coldComposer }
      try checkInterrupt()
      guard let fresh = field(), value(fresh) == "", idle() else {
        throw Failure("Focus changed. No task submitted.", 75)
      }
      console.stage("Retrying on empty composer", live: "Restoring focus")
      guard try begin(fresh, conservative: true) else {
        throw Failure("No keyboard focus. Check Skydive and Accessibility.", 77)
      }
    }
    try checkInterrupt()
    guard let editor = field(), on(editor, "Focused"), value(editor) == Self.prefix else {
      throw Failure("Unverified draft. Return withheld.")
    }
    console.stage("Focus verified", live: "Preparing task")
    let status = AXUIElementSetAttributeValue(
      editor, "AXSelectedText" as CFString, instructions as CFString)
    if status != .success && value(editor) == Self.prefix {
      var chunk = ""
      for scalar in instructions.unicodeScalars {
        if chunk.utf16.count + scalar.utf16.count > 24 {
          guard on(editor, "Focused") else { throw Failure("Focus lost. Return withheld.") }
          try key(0, chunk)
          chunk = ""
        }
        chunk.unicodeScalars.append(scalar)
      }
      if !chunk.isEmpty && on(editor, "Focused") { try key(0, chunk) }
    }
    guard waitFor(0.75, { value(editor) == self.prompt && on(editor, "Focused") }) else {
      throw Failure("The draft did not match the task. Return withheld.")
    }
  }
  func submit() throws {
    try checkInterrupt()
    guard let draft = field(), on(draft, "Focused"), let actual = value(draft), actual == prompt,
      item("Stop Voice") == nil
    else {
      throw Failure("The draft or focus changed. Return withheld.")
    }
    // Keep the editor’s actual UTF-8 bytes for the binary SQLite match.
    prompt = actual
    // Submit at most once, even if the UI is slow to acknowledge.
    try key(36)
    sent = true
    submitted = true
    console.stage("Sent", live: "Skydive is working")
    confirmed = waitFor(2, cleanup: true) {
      value(draft) == "" || self.field().map { value($0) == "" } == true
    }
    guard confirmed else {
      throw Failure("Submission unconfirmed. Inspect Skydive before retrying.", 2)
    }
    console.stage("Draft cleared", live: "Skydive is working")
  }

  // Stopping early can restore the just-submitted text as an editable draft.
  // Stop before hiding so we can distinguish our own exact prompt from user edits.
  func finish(cancel: Bool) {
    guard !sky.isTerminated, requested || sent || !prompt.isEmpty,
      let initial = field(), item("Stop Voice") == nil
    else { return }
    if cancel && confirmed && value(initial) == "" {
      // The Session menu can lag the cleared editor by about a second.
      waitFor(1.45, every: 0.05, cleanup: true) {
        self.item("Stop Skydive") != nil || self.launcher() == nil
      }
      guard let current = field(), value(current) == "", item("Stop Voice") == nil else { return }
      let stopped = press("Stop Skydive")
      if stopped {
        _ = waitFor(1.3, every: 0.05, cleanup: true) {
          self.field().map { value($0) == self.prompt } == true || self.item("Hide Composer") != nil
        }
        pauseFor(0.15)
      }
    }
    guard let f = field(), item("Stop Voice") == nil else { return }
    if cancel && !prompt.isEmpty && value(f) == prompt && (!sent || confirmed) {
      if clearOwned(f, exact: prompt) { pauseFor(0.15) }
    }
    guard value(f) == "" else {
      console.note("Skydive has a draft. Left it open for review.")
      return
    }
    if requested {
      if !press("Hide Composer") && sent { press("Stop Skydive and Hide Composer") }
      if !waitFor(
        2.5, every: 0.06, cleanup: true,
        { self.item("Show Composer") != nil && self.launcher() == nil })
      {
        console.note("Skydive did not finish closing. Check its state.")
      }
    }
  }
}
func clearOwned(_ f: AX, exact: String) -> Bool {
  guard !exact.isEmpty, value(f) == exact else { return false }
  var range = CFRange(location: 0, length: exact.utf16.count)
  guard let selection = AXValueCreate(.cfRange, &range),
    AXUIElementSetAttributeValue(f, "AXSelectedTextRange" as CFString, selection) == .success,
    str(f, "SelectedText") == exact, value(f) == exact
  else { return false }
  return AXUIElementSetAttributeValue(f, "AXSelectedText" as CFString, "" as CFString) == .success
    && value(f) == ""
}
