import Foundation
import SQLite3

/// --format describes the task result. --json independently wraps status and metadata.
enum AnswerFormat: String {
  case text, lines, json

  var instructions: String {
    switch self {
    case .text: return ""
    case .json:
      return
        " Return the complete result as one compact JSON object or array. No Markdown, duplicate keys or commentary."
    case .lines:
      return
        " Encode the result as a compact JSON array of strings, one string per line in order. The caller adds the line breaks."
    }
  }
}

struct Answer {
  let text: String
  let lines: [String]?
  let json: String?

  static let invalid = Failure(
    "The response was not valid for the requested format. Inspect the result before retrying.",
    2, "invalid_response")

  init(_ raw: String, format: AnswerFormat) throws {
    guard !raw.isEmpty, raw == clean(raw) else { throw Self.invalid }
    switch format {
    case .text:
      text = raw
      lines = nil
      json = nil
    case .lines:
      let compact = try Self.compactJSON(raw)
      guard let array = try? JSONDecoder().decode([String].self, from: Data(compact.utf8)),
        array.allSatisfy({ line in
          line.rangeOfCharacter(from: .newlines) == nil
            && clean("x" + line + "x") == "x" + line + "x"
        })
      else { throw Self.invalid }
      lines = array
      text = array.joined(separator: "\n")
      json = nil
    case .json:
      text = try Self.compactJSON(raw)
      json = text
      lines = nil
    }
  }

  // Preserve numeric literals, including large integer IDs, across the JSON envelope.
  // Use SQLite's strict JSON parser in memory. Reject ambiguous duplicate keys.
  private static func compactJSON(_ value: String) throws -> String {
    guard value.first == "{" || value.first == "[", value.utf8.count <= 1_048_576 else {
      throw invalid
    }
    var db: OpaquePointer?
    defer { sqlite3_close(db) }
    guard sqlite3_open(":memory:", &db) == SQLITE_OK else { throw invalid }
    let sql = """
      SELECT json(?1) WHERE json_valid(?1) AND NOT EXISTS (
        SELECT 1 FROM json_tree(?1) WHERE typeof(key)='text'
        GROUP BY parent, key HAVING count(*)>1)
      """
    var statement: OpaquePointer?
    defer { sqlite3_finalize(statement) }
    guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK,
      sqlite3_bind_text(
        statement, 1, value, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self)) == SQLITE_OK,
      sqlite3_step(statement) == SQLITE_ROW, let bytes = sqlite3_column_text(statement, 0)
    else { throw invalid }
    let result = String(cString: bytes)
    guard result == clean(result) else { throw invalid }
    return result
  }

  func output(envelope: Bool) {
    if envelope {
      var fields: [String: Any] = ["ok": true, "answer": text]
      if let lines { fields["data"] = lines }
      console.emit(fields, validatedJSON: json)
    } else if lines?.isEmpty != true {
      print(text)
      fflush(stdout)
    }
  }
}
