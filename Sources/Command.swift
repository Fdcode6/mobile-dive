import AppKit
import ApplicationServices
import Carbon.HIToolbox

// MARK: - Command line

let version = "1.1.0"
let desktopHelp = """
  skydive-mac-cli  ·  Run a task in visible Mac apps through ChatGPT Skydive

    skydive-mac-cli setup [--project]    Install or update the skill and prepare Skydive
    skydive-mac-cli [options] "task"     Print the answer
    skydive-mac-cli [options] -          Read a task from stdin
    skydive-mac-cli --check --json       Inspect readiness without launching apps
    skydive-mac-cli --setup              Prepare Skydive without installing the skill
    skydive-mac-cli --demo               Verify a fresh on-screen calculation

  Output
    --json                  Return a JSON envelope with status, mode and answer
    --format text|lines|json  Request text (default), separate lines, or a JSON object/array
    --timing                Print milestones on stderr
    --quiet                 Hide interactive progress
    --timeout SECONDS       Response deadline (default 90, or SKY_TIMEOUT)

  Desktop
    --title                 Require a task-title reply, with no result window
    --shortcut              Require the reply window opened via Control-Option-Command-J
    --panel                 Show the reply window from the start
    --no-activate           Require a warm composer and title replies. Implies --no-launch
    --keep-open             Leave the composer open for more title requests
    --no-launch             Require existing permissions and a running Skydive
    --version               Print the version
    -h, --help              Show this help

    skydive-mac-cli "Which window is in front?"
    skydive-mac-cli --format lines "List the visible headings in order"
    skydive-mac-cli --json --format json "Read the table into an array of objects"

  Use one trusted task at a time on an unlocked Mac with macOS 26+.
  Skydive sees and controls the real desktop. Voice may start briefly.
  Answers normally go in Skydive's local task titles and may be retained.
  If unavailable, the CLI selects a shortcut or panel before sending.
  Keep secrets out of tasks and answers. Ctrl-C stops waiting. Check the
  outcome before retrying a submitted task.
  """

#if PHONE
let help = desktopHelp + "\n\n  skydive-mac-cli iphone --help         Pair and control an iPhone over Tailscale"
#else
let help = desktopHelp
#endif
func now() -> Double { ProcessInfo.processInfo.systemUptime }
func pauseFor(_ seconds: Double) { RunLoop.current.run(until: Date(timeIntervalSinceNow: seconds)) }
func stderrWrite(_ text: String) { FileHandle.standardError.write(Data(text.utf8)) }

struct Failure: Error {
  let message: String
  let code: Int32
  let kind: String
  init(_ message: String, _ code: Int32 = 1, _ kind: String? = nil) {
    self.kind =
      kind
      ?? ([
        64: "usage", 69: "app_unavailable", 75: "busy", 77: "permission", 130: "cancelled",
        2: "unconfirmed", 3: "demo_failed", 4: "blocked",
      ][code] ?? "local_error")
    self.message = message
    self.code = code
  }
}

struct Options {
  var setup = false, noLaunch = false, install = false, project = false
  var demo = false, check = false, panel = false, timing = false, quiet = false, json = false
  var noActivate = false, keepOpen = false
  var shortcut = false, title = false
  var format = AnswerFormat.text
  var needsTitle: Bool { title || noActivate || keepOpen }
  var usesWindow: Bool { panel || shortcut }
  var task = ""
  let timeout: Double
  init(_ args: [String]) throws {
    var seconds = ProcessInfo.processInfo.environment["SKY_TIMEOUT"] ?? "90"
    var formatSpecified = false
    var positional = [String]()
    var flags = true
    var it = args.makeIterator()
    while let arg = it.next() {
      if !flags {
        positional.append(arg)
        continue
      }
      switch arg {
      case "--": flags = false
      case "--title": title = true
      case "--shortcut": shortcut = true
      case "--format":
        guard !formatSpecified, let raw = it.next(), let parsed = AnswerFormat(rawValue: raw) else {
          throw Failure("Choose one --format value from text, lines or json.", 64)
        }
        format = parsed
        formatSpecified = true
      case "--no-activate":
        noActivate = true
        noLaunch = true
      case "--keep-open": keepOpen = true
      case "--panel": panel = true
      case "--json": json = true
      case "--check": check = true
      case "--timing": timing = true
      case "--quiet": quiet = true
      case "setup":
        install = true
        setup = true
      case "--project": project = true
      case "--setup": setup = true
      case "--no-launch": noLaunch = true
      case "--demo": demo = true
      case "--timeout":
        guard let next = it.next() else { throw Failure("Expected seconds after --timeout.", 64) }
        seconds = next
      default:
        if arg.hasPrefix("-") && arg != "-" {
          throw Failure("Unknown option. See skydive-mac-cli --help.", 64)
        }
        positional.append(arg)
      }
    }
    guard let n = Double(seconds), n.isFinite, n > 0 else {
      throw Failure("Timeout must be a positive number.", 64)
    }
    timeout = n
    guard !(panel && shortcut), !(needsTitle && usesWindow) else {
      throw Failure(
        "Choose one reply mode. --no-activate and --keep-open require title replies.", 64)
    }
    guard !(setup && (needsTitle || usesWindow)), !(check && keepOpen),
      !(formatSpecified && (check || setup || demo))
    else {
      throw Failure("Use --format with a task. Setup cannot select a reply mode.", 64)
    }
    let modes = [check, demo, setup].filter { $0 }.count
    guard !project || install, !(setup && noLaunch), positional.count + modes == 1 else {
      throw Failure(
        "Provide one quoted task, - for stdin, --demo, --setup or --check. See skydive-mac-cli --help.",
        64)
    }
    if check || setup || demo { return }
    if positional[0] == "-" {
      var data = Data()
      while data.count <= 65536 {
        guard let part = try FileHandle.standardInput.read(upToCount: 65537 - data.count),
          !part.isEmpty
        else { break }
        data.append(part)
      }
      guard data.count <= 65536, let text = String(data: data, encoding: .utf8) else {
        throw Failure("Expected UTF-8 input up to 64 KiB.", 64)
      }
      task = text
    } else {
      task = positional[0]
    }
    task = task.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !task.isEmpty, task.utf8.count <= 65536 else {
      throw Failure("Task must be nonempty and at most 64 KiB.", 64)
    }
    // Never turn a line of user input into a separate Return event.
    task = task.components(separatedBy: .newlines).joined(separator: " ").replacingOccurrences(
      of: "\t", with: " ")
    guard task.rangeOfCharacter(from: .controlCharacters) == nil else {
      throw Failure("Unsupported control character in task.", 64)
    }
    try checkTaskLength(task)
  }
}

func checkTaskLength(_ instructions: String) throws {
  guard Session.prefix.utf8.count + instructions.utf8.count <= 8192 else {
    throw Failure(
      "Shorten the task. The limit is 8192 UTF-8 bytes including reply instructions.", 64)
  }
}

// Terminal output never interprets control sequences from an agent or web page.
func clean(_ text: String) -> String {
  let canonical = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(
    of: "\r", with: "\n")
  return String(
    canonical.unicodeScalars.filter { u in
      u == "\n" || u == "\t"
        || (u.value >= 32 && !(127...159).contains(u.value) && !(0x202A...0x202E).contains(u.value)
          && !(0x2066...0x2069).contains(u.value))
    }
  ).trimmingCharacters(in: .whitespacesAndNewlines)
}

final class Console {
  let start = now()
  var timing = false, interactive = false
  var mode: String?
  var fallback: String?
  var drawn = false
  var ms: Int { Int((now() - start) * 1000) }
  func erase() {
    if drawn {
      stderrWrite("\r\u{1b}[2K")
      drawn = false
    }
  }
  func stage(_ event: String, live: String? = nil) {
    erase()
    if timing {
      stderrWrite("\(ms) ms  \(event)\n")
    } else if interactive, let line = live {
      stderrWrite("\r  ◌  \(line)  ·  ^C cancel")
      drawn = true
    }
  }
  func note(_ text: String) {
    erase()
    stderrWrite(text + "\n")
  }
  func emit(_ fields: [String: Any], validatedJSON: String? = nil) {
    erase()
    var obj = fields
    obj["version"] = version
    obj["submitted"] = submitted
    if let mode { obj["mode"] = mode }
    if let fallback { obj["fallback_reason"] = fallback }
    if !Installer.installed.isEmpty { obj["skill_paths"] = Installer.installed }
    obj["elapsed_ms"] = ms
    if var data = try? JSONSerialization.data(
      withJSONObject: obj, options: [.sortedKeys, .withoutEscapingSlashes])
    {
      if let validatedJSON {
        // The payload has been validated and compacted by Answer.
        data.removeLast()
        data.append(contentsOf: ",\"data\":".utf8)
        data.append(contentsOf: validatedJSON.utf8)
        data.append(125)
      }
      data.append(10)
      FileHandle.standardOutput.write(data)
    }
  }
}

var submitted = false
let console = Console()
let arguments = Array(CommandLine.arguments.dropFirst())
let preFlags = arguments.prefix(while: { $0 != "--" })
let wantsJSON = preFlags.contains("--json")
var interrupted = false
var signals = [DispatchSourceSignal]()
func installSignals() {
  for number in [SIGINT, SIGTERM] {
    signal(number, SIG_IGN)
    let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
    source.setEventHandler { interrupted = true }
    source.resume()
    signals.append(source)
  }
}
func checkInterrupt() throws {
  if interrupted { throw Failure("Cancelled.", 130) }
}
@discardableResult
func waitFor(
  _ seconds: Double, every interval: Double = 0.025, cleanup: Bool = false, _ done: () -> Bool
) -> Bool {
  let deadline = now() + seconds
  repeat {
    if !cleanup && interrupted { return false }
    if done() { return true }
    pauseFor(interval)
  } while now() < deadline
  return done()
}
func acquireLock() throws { _ = try openTaskLock() }
func openTaskLock() throws -> Int32 {
  let url = FileManager.default.temporaryDirectory.appendingPathComponent(
    "skydive-mac-cli-\(getuid()).lock")
  let fd = open(url.path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
  guard fd >= 0 else { throw Failure("Cannot open the local Skydive lock.") }
  guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
    close(fd)
    throw Failure("Another Skydive command is running.", 75)
  }
  // The resident companion releases this after each call. Never unlink a locked inode.
  return fd
}
