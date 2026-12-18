import Foundation
import SQLite3

// Offline only. Every TitleStore below receives a temporary root explicitly.
@main
struct TitleReplyTests {
  static func check(_ ok: Bool, line: Int = #line) throws {
    if !ok { throw Failure("TitleReplyTests.swift failed at line \(line)") }
  }

  static func rejects(_ kind: String, line: Int = #line, _ body: () throws -> Void) throws {
    do { try body() } catch let error as Failure where error.kind == kind { return }
    throw Failure("Expected \(kind) at TitleReplyTests.swift line \(line)")
  }

  static func main() throws {
    let request = TitleRequest()
    let marker = request.marker
    let answer = "Café ☕️ 09:16"
    let title = "OK \(answer) \(marker)"
    let prompt = "Task: " + request.instructions("What's the \"départ\" time?")
    try check(prompt.contains(marker))
    try check(request.parse(title) == TitleReply(answer: answer, blocked: false))
    try check(request.parse("NO Locked \(marker)") == TitleReply(answer: "Locked", blocked: true))
    for bad in [
      "", answer, "OK \(answer)", title + " extra", "OK x WRONG", "OK  \(marker)",
      "OK <answer> \(marker)", "NO <reason> \(marker)", "MAYBE x \(marker)",
      "OK a… \(marker)", "OK a... \(marker)", "OK \(marker) \(marker)",
      "OK a\nb \(marker)", "OK a\0b \(marker)", "OK a\u{202E}b \(marker)",
      "OK " + String(repeating: "🙂", count: 16382) + " " + marker,
    ] { try check(request.parse(bad) == nil) }

    let atLimit = String(repeating: "x", count: TitleRequest.maxBytes - 12)
    try check(request.parse("OK \(atLimit) \(marker)")?.answer == atLimit)
    try check(request.parse("OK \(atLimit)y \(marker)") == nil)
    try check(request.parse("OK 🧑‍💻 \(marker)")?.answer == "🧑‍💻")
    let many = #"["first","","last"]"#
    try check(request.parse("LINES \(many) \(marker)")?.lines == true)
    try check(request.parse("OK \(many) \(marker)")?.lines == false)
    let nestedLines = request.parse("OK LINES \(many) \(marker)")
    try check(nestedLines?.lines == true && nestedLines?.answer == many)
    try check(request.parse("OK LINES OF CODE \(marker)")?.lines == false)
    let lines = try Answer(many, format: .lines)
    try check(lines.text == "first\n\nlast" && lines.lines == ["first", "", "last"])
    let original = #"C:\new\notes"#
    try check(Answer(original, format: .text).text == original)
    let nested = #"{ "a": [true,null], "id": 12345678901234567890123 }"#
    let json = try Answer(nested, format: .json)
    try check(json.text == #"{"a":[true,null],"id":12345678901234567890123}"#)
    try check(Answer(many, format: .json).json == many)
    for invalid in [
      "", "null", "plain", "[] trailing", "[5,]", #"{"a":1,"a":2}"#,
      #"[{"x":{},"x":false}]"#, "{unquoted:3}", "JSON\n{}\nEND",
    ] {
      try rejects("invalid_response") { _ = try Answer(invalid, format: .json) }
    }
    try check(Answer("[]", format: .lines).lines == [])
    for invalid in [
      "{}", "[9]", #"["line",]"#, "null", "not lines", #"["a\nb"]"#, #"["\u001b[31m"]"#,
      #"["a\u202eb"]"#,
    ] {
      try rejects("invalid_response") { _ = try Answer(invalid, format: .lines) }
    }
    let jsonRequest = TitleRequest(format: .json)
    try check(jsonRequest.parse("LINES \(many) \(jsonRequest.marker)") == nil)
    try check(jsonRequest.instructions("sample").contains("JSON object"))
    try check(Options(["--no-activate", "test"]).noLaunch)
    try check(Options(["--keep-open", "test"]).needsTitle)
    try check(Options(["--format", "lines", "test"]).format == .lines)
    try check(Options(["--json", "test"]).format == .text)
    try check(Options(["--format", "json", "test"]).json == false)
    try checkTaskLength(String(repeating: "x", count: 8192 - Session.prefix.utf8.count))
    try rejects("usage") { try checkTaskLength(String(repeating: "x", count: 8192)) }

    let fm = FileManager.default
    // Foundation can shorten /private/var to /var, a symlink refused by SQLITE_OPEN_NOFOLLOW.
    guard let path = realpath(fm.temporaryDirectory.path, nil) else { throw Failure("No temp dir") }
    defer { free(path) }
    let temp = URL(fileURLWithPath: String(cString: path), isDirectory: true)
    let root = temp.appendingPathComponent(UUID().uuidString)
    let folder = root.appendingPathComponent(String(repeating: "a", count: 64))
    let other = root.appendingPathComponent(String(repeating: "b", count: 64))
    let file = folder.appendingPathComponent("primary.sqlite3")
    func store() throws -> TitleStore { try TitleStore(root: root) }
    try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }
    try rejects("title_store") { _ = try store() }
    try check(!fm.fileExists(atPath: file.path))

    var writer: OpaquePointer?
    try check(sqlite3_open(file.path, &writer) == SQLITE_OK)
    defer { sqlite3_close(writer) }
    func sql(_ statement: String) throws {
      try check(sqlite3_exec(writer, statement, nil, nil, nil) == SQLITE_OK)
    }
    func put(
      _ id: Int, _ state: String, source: String = "typed", text: String? = nil,
      submission: String = "test-id", value: String? = nil
    ) throws {
      let record = [
        "source": source, "request": text ?? prompt, "submission_id": submission,
        "state": state, "title": value ?? title,
      ]
      let bytes = try JSONSerialization.data(withJSONObject: record)
      let blob = bytes.map { String(format: "%02x", $0) }.joined()
      try sql("INSERT OR REPLACE INTO tasks(id,record) VALUES(\(id),X'\(blob)')")
    }

    try sql("PRAGMA journal_mode=DELETE; PRAGMA user_version=4")
    try sql("CREATE TABLE tasks(id INTEGER PRIMARY KEY, record BLOB)")
    try rejects("title_store") { _ = try store() }  // no WAL sidecars
    try sql("PRAGMA journal_mode=WAL; PRAGMA user_version=3")
    try rejects("title_store") { _ = try store() }
    try sql("PRAGMA user_version=4")
    try sql("ALTER TABLE tasks RENAME COLUMN record TO unexpected")
    try rejects("title_store") { _ = try store() }
    try sql("ALTER TABLE tasks RENAME COLUMN unexpected TO record")
    try put(1, "done")  // stale, even though the entire prompt matches
    let reader = try store()
    let automatic = try Options(["test"])
    try check(preferredStore(automatic) { reader } === reader)
    let unavailable = Failure("Missing", 69, "title_store")
    try check(preferredStore(automatic) { throw unavailable } == nil)
    for option in ["--no-activate", "--title", "--keep-open"] {
      try rejects("title_store") {
        _ = try preferredStore(Options([option, "test"])) { throw unavailable }
      }
    }
    for option in ["--panel", "--shortcut"] {
      try check(
        preferredStore(Options([option, "test"])) { fatalError("Window must skip store") } == nil)
    }
    try put(2, "done", source: "voice")
    try put(3, "done", text: prompt.decomposedStringWithCanonicalMapping)
    try check(reader.completedTitle(prompt: prompt) == nil)

    // Uncommitted writes, pending rows and other requests never supply a reply.
    try sql("BEGIN")
    try put(4, "done")
    try check(reader.completedTitle(prompt: prompt) == nil)
    try put(4, "running")
    try sql("COMMIT")
    try check(reader.completedTitle(prompt: prompt) == nil)
    try put(4, "done", value: "Working")
    try check(reader.completedTitle(prompt: prompt).flatMap(request.parse) == nil)
    try put(4, "done")
    try put(5, "done", text: prompt + "!", value: "unrelated")
    try check(reader.completedTitle(prompt: prompt) == title)

    let large = String(repeating: "abcd", count: 1536)
    try put(4, "done", value: "OK " + large + " " + marker)
    try check(reader.completedTitle(prompt: prompt).flatMap(request.parse)?.answer == large)
    try put(4, "done", value: "OK " + atLimit + "1 " + marker)
    try rejects("reply_too_large") { _ = try reader.completedTitle(prompt: prompt) }

    try put(4, "done", submission: "different")
    try rejects("title_unconfirmed") { _ = try reader.completedTitle(prompt: prompt) }
    try put(4, "done")
    try put(6, "done")
    try rejects("title_unconfirmed") { _ = try reader.completedTitle(prompt: prompt) }
    try sql("DELETE FROM tasks WHERE id=4")  // same submission, different row
    try rejects("title_unconfirmed") { _ = try reader.completedTitle(prompt: prompt) }
    try sql("DELETE FROM tasks WHERE id=6")
    try rejects("title_unconfirmed") { _ = try reader.completedTitle(prompt: prompt) }
    let fresh = try store()
    try put(7, "done", submission: "")
    try rejects("title_unconfirmed") { _ = try fresh.completedTitle(prompt: prompt) }
    try sql("UPDATE tasks SET record=X'FF' WHERE id=7")
    try rejects("title_unconfirmed") { _ = try fresh.completedTitle(prompt: prompt) }

    try fm.createDirectory(at: other, withIntermediateDirectories: false)
    try rejects("title_store") { _ = try store() }
    try rejects("title_unconfirmed") { try reader.verify() }
    try fm.removeItem(at: other)
    try reader.verify()
    try sql("PRAGMA user_version=5")
    try rejects("title_unconfirmed") { try reader.verify() }
    try sql("PRAGMA user_version=4")
    let renamed = root.appendingPathComponent("original")
    try fm.moveItem(at: folder, to: renamed)
    try fm.createSymbolicLink(at: folder, withDestinationURL: renamed)
    try rejects("title_store") { _ = try store() }
    try rejects("title_unconfirmed") { try reader.verify() }
    try fm.removeItem(at: folder)
    try fm.copyItem(at: renamed, to: folder)  // same path, different inode
    try rejects("title_unconfirmed") { try reader.verify() }
    print("Passed format, fallback, title framing, WAL, request identity and profile checks.")
  }
}
