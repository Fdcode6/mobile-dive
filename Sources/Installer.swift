import CryptoKit
import Darwin
import Foundation

/// Install the three known files shipped next to the CLI. Never fetch installer code
/// or replace an edited skill. Repeat runs compare content, not timestamps.
enum Installer {
  static let name = "skydive-mac-cli"
  static let files = ["SKILL.md", "agents/openai.yaml", "scripts/run"]
  static var installed = [String]()

  static func digest(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
  }
  // Hashes from the original 1.0.0 bundle. An unknown version, a partial
  // installation or a single changed byte is a conflict, never a downgrade.
  static let v1 = [
    "SKILL.md": "df645522bfbc7375d38f170679de7be4ec9b024feca5a36e4ec515119c1444e9",
    "agents/openai.yaml": "e334eb4890447fcf1336e96a32f37d1471dc8bc4213377d4553891fcd9808148",
    "scripts/run": "0f2052f8dd6485ee16060af992606a335f3905c5e86a902205c6b5970cdc4e60",
  ]

  private static func conflict(_ path: String) -> Failure {
    Failure(
      "A different or linked skill exists at \(path). Review it before updating. Use --setup to skip skill installation.",
      75, "skill_conflict")
  }

  // Anchor every lookup below the selected base. Never follow symlinks to
  // another project, read a pipe or load an arbitrarily large local file.
  private static func read(_ dir: Int32, _ file: String) -> Data? {
    let fd = openat(dir, file, O_RDONLY | O_CLOEXEC | O_NOFOLLOW_ANY | O_NONBLOCK)
    guard fd >= 0 else { return nil }
    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    var info = stat()
    guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
      info.st_size <= 1024 * 1024
    else { return nil }
    return try? handle.read(upToCount: 1024 * 1024 + 1)
  }

  private enum Action { case install, upgrade, reuse }

  private static func plan(
    _ base: Int32, _ path: String, _ files: [String: Data],
    _ previous: [String: String]
  ) throws -> Action {
    let fd = openat(base, path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
    if fd < 0 && errno == ENOENT { return .install }
    guard fd >= 0 else { throw conflict(path) }
    defer { close(fd) }
    var existing = [String: Data]()
    for file in files.keys {
      guard let bytes = read(fd, file) else { throw conflict(path) }
      existing[file] = bytes
    }
    if existing == files { return .reuse }
    guard existing.mapValues(digest) == previous else { throw conflict(path) }
    return .upgrade
  }

  private static func upgrade(
    _ parent: Int32, _ path: String, _ tmp: URL, _ contents: [String: Data],
    _ previous: [String: String], keepBackup: inout Bool
  ) throws {
    // Swap only the three managed files, leaving any other files or links
    // in place. Check displaced bytes as well as the preflight snapshot.
    let stage = openat(
      parent, tmp.lastPathComponent, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
    guard stage >= 0 else { throw conflict(path) }
    defer { close(stage) }
    func swap(_ file: String, expected: String) -> Bool {
      let dir = openat(
        parent, ((name + "/" + file) as NSString).deletingLastPathComponent,
        O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
      guard dir >= 0 else { return false }
      defer { close(dir) }
      let leaf = (file as NSString).lastPathComponent
      guard read(dir, leaf).map(digest) == expected else { return false }
      return renameatx_np(stage, file, dir, leaf, UInt32(RENAME_SWAP)) == 0
    }
    var swapped = [String]()
    do {
      guard try plan(parent, name, contents, previous) == .upgrade else { throw conflict(path) }
      for file in files {
        guard let old = previous[file], let data = contents[file], digest(data) != old else {
          continue
        }
        guard swap(file, expected: old) else { throw conflict(path) }
        swapped.append(file)
        guard read(stage, file).map(digest) == old else { throw conflict(path) }
      }
      guard try plan(parent, name, contents, previous) == .reuse else { throw conflict(path) }
    } catch {
      for file in swapped.reversed() {
        guard let data = contents[file], swap(file, expected: digest(data)),
          read(stage, file) == data
        else {
          keepBackup = true
          continue
        }
      }
      if keepBackup {
        throw Failure(
          "Concurrent edits detected. Review the skill and backup named \(tmp.lastPathComponent) next to \(path).",
          75, "skill_conflict")
      }
      throw error
    }
  }

  static func install(project: Bool, previous: [String: String] = v1) throws {
    let fm = FileManager.default
    guard let binary = Bundle.main.executableURL?.resolvingSymlinksInPath(),
      let homePath = ProcessInfo.processInfo.environment["HOME"], homePath.hasPrefix("/"),
      homePath != "/"
    else {
      throw Failure("Cannot locate the executable or user home.", 69, "installer")
    }
    let home = URL(fileURLWithPath: homePath, isDirectory: true)
    let base = project ? URL(fileURLWithPath: fm.currentDirectoryPath, isDirectory: true) : home
    let source = binary.deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("skills/" + name)
    var contents = [String: Data]()
    for file in files {
      guard let data = try? Data(contentsOf: source.appendingPathComponent(file)) else {
        throw Failure(
          "Missing bundled skill. Use the npm package or complete release directory. For desktop setup only, use --setup.",
          69, "skill_missing")
      }
      contents[file] = data
    }
    var folders = [".agents"]
    for folder in [".claude", ".cursor"] {
      var isDirectory: ObjCBool = false
      if fm.fileExists(atPath: home.appendingPathComponent(folder).path, isDirectory: &isDirectory)
        && isDirectory.boolValue
      {
        folders.append(folder)
      }
    }
    let paths = folders.map { $0 + "/skills/" + name }
    let root = open(base.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
    guard root >= 0 else { throw Failure("Cannot open the installation folder.", 69, "installer") }
    defer { close(root) }
    let canonical = base.appendingPathComponent(paths[0]).resolvingSymlinksInPath().path
    // Some skill managers link secondary agent folders to .agents. Update
    // that one verified installation and leave its aliases untouched.
    let actions = try paths.map { path -> Action in
      if path != paths[0],
        base.appendingPathComponent(path).resolvingSymlinksInPath().path == canonical
      {
        return .reuse
      }
      return try plan(root, path, contents, previous)
    }
    for (path, action) in zip(paths, actions) {
      if action != .reuse {
        let dest = base.appendingPathComponent(path)
        let tmp = dest.deletingLastPathComponent().appendingPathComponent(
          ".stage-" + UUID().uuidString)
        var keepBackup = false
        try fm.createDirectory(
          at: tmp, withIntermediateDirectories: true,
          attributes: [.posixPermissions: 0o700])
        defer { if !keepBackup { try? fm.removeItem(at: tmp) } }
        for (file, data) in contents {
          let out = tmp.appendingPathComponent(file)
          try fm.createDirectory(
            at: out.deletingLastPathComponent(), withIntermediateDirectories: true)
          try data.write(to: out, options: .withoutOverwriting)
        }
        try fm.setAttributes(
          [.posixPermissions: 0o755], ofItemAtPath: tmp.appendingPathComponent("scripts/run").path)
        let parentPath = (path as NSString).deletingLastPathComponent
        let parent = openat(root, parentPath, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard parent >= 0 else { throw conflict(path) }
        defer { close(parent) }
        if action == .install {
          guard renameatx_np(parent, tmp.lastPathComponent, parent, name, UInt32(RENAME_EXCL)) == 0
          else {
            throw conflict(path)
          }
        } else {
          try upgrade(parent, path, tmp, contents, previous, keepBackup: &keepBackup)
        }
      }
      installed.append((project ? "./" : "~/") + path)
    }
    // Reuse the official npm executable without a second download. A source
    // build may differ, so cache it only when its hash matches the skill pin.
    if !project, let script = contents["scripts/run"], let bytes = try? Data(contentsOf: binary),
      String(decoding: script, as: UTF8.self).components(separatedBy: "\n").contains(
        "expected=" + digest(bytes))
    {
      let cache = home.appendingPathComponent("Library/Caches/" + name + "/" + version)
      let target = cache.appendingPathComponent(name)
      try fm.createDirectory(
        at: cache, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
      if !fm.fileExists(atPath: target.path) {
        let tmp = cache.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: tmp) }
        try bytes.write(to: tmp, options: .withoutOverwriting)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tmp.path)
        try fm.moveItem(at: tmp, to: target)
      }
    }
  }
}
