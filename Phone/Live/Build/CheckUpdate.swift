// Validate the exact bytes served by Hosting with the public key in the app.
// No signing identity, private key, network or running companion required.
import CryptoKit
import Foundation

struct Invalid: LocalizedError {
  let reason: String
  var errorDescription: String? { reason }
}

func verify(_ condition: Bool, _ reason: String) throws {
  if !condition { throw Invalid(reason: reason) }
}
func required<T>(_ value: T?, _ reason: String) throws -> T {
  guard let value else { throw Invalid(reason: reason) }
  return value
}

func verifyFeed(_ infoURL: URL, _ directory: URL) throws {
  let plist = try PropertyListSerialization.propertyList(from: Data(contentsOf: infoURL), format: nil)
  let info = try required(plist as? [String: Any], "Invalid app plist")
  let keyString = try required(info["SUPublicEDKey"] as? String, "Missing update key")
  let key = try Curve25519.Signing.PublicKey(rawRepresentation: required(Data(base64Encoded: keyString), "Invalid key"))
  let data = try Data(contentsOf: directory.appendingPathComponent("appcast.xml"))
  let marker = Data("<!-- sparkle-signatures:".utf8)
  let end = try required(data.range(of: marker, options: .backwards)?.lowerBound, "Unsigned feed")
  let fields = String(decoding: data[end...], as: UTF8.self).components(separatedBy: "\n")
  let length = try required(fields.first { $0.hasPrefix("length: ") }, "Missing signed feed length")
  let line = try required(fields.first { $0.hasPrefix("edSignature: ") }, "Missing feed signature")
  let signature = try required(Data(base64Encoded: String(line.dropFirst(13))), "Invalid feed signature")
  try verify(Int(length.dropFirst(8)) == end && key.isValidSignature(signature, for: data.prefix(end)), "Feed signature rejected")
  let xml = try XMLDocument(data: data.prefix(end), options: [.nodeLoadExternalEntitiesNever])
  let channel = try required(xml.rootElement()?.elements(forName: "channel").first, "Missing channel")
  let item = try required(channel.elements(forName: "item").first, "No release")
  let enclosure = try required(item.elements(forName: "enclosure").first, "Missing ZIP")
  let version = try required(info["CFBundleVersion"] as? String, "Missing version")
  try verify(channel.elements(forName: "sparkle:bundleIdentifier").first?.stringValue == info["CFBundleIdentifier"] as? String, "Wrong bundle")
  try verify(item.elements(forName: "sparkle:version").first?.stringValue == version, "Wrong build")
  let url = try required(enclosure.attribute(forName: "url")?.stringValue, "Missing download link")
  let name = try required(URL(string: url)?.lastPathComponent, "Invalid URL")
  try verify(name.hasSuffix(".zip") && url == "https://mobile-dive.web.app/updates/" + name, "Wrong download location")
  let archive = try Data(contentsOf: directory.appendingPathComponent(name))
  let encoded = try required(enclosure.attribute(forName: "sparkle:edSignature")?.stringValue, "Missing ZIP signature")
  let signed = try required(Data(base64Encoded: encoded), "Invalid ZIP signature")
  try verify(String(archive.count) == enclosure.attribute(forName: "length")?.stringValue &&
             key.isValidSignature(signed, for: archive), "ZIP verification failed")
  print("Verified signed feed and ZIP for Mobile Dive build \(version)")
}

do {
  try verify(CommandLine.arguments.count == 3, "Usage: swift CheckUpdate.swift Info.plist updates-directory")
  try verifyFeed(URL(fileURLWithPath: CommandLine.arguments[1]), URL(fileURLWithPath: CommandLine.arguments[2]))
} catch {
  fputs("Update verification failed: \(error.localizedDescription)\n", stderr)
  exit(1)
}
