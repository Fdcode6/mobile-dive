import AppKit

extension PhoneCLI {
  static func shortcut(_ c: PhoneConfig) throws {
    guard c.hasTailscale else {
      throw Failure("The dictation shortcut needs Travel. For Wi-Fi voice control use Toggle Mobile Dive.", 69, "travel_required")
    }
    var actions = [Object]()
    @discardableResult func action(_ identifier: String, _ name: String, _ options: Object)
      -> Object
    {
      let uuid = UUID().uuidString
      var params = options
      params["UUID"] = uuid
      params["CustomOutputName"] = name
      actions.append([
        "WFWorkflowActionIdentifier": "is.workflow.actions." + identifier,
        "WFWorkflowActionParameters": params,
      ])
      return ["Type": "ActionOutput", "OutputUUID": uuid, "OutputName": name]
    }
    func text(_ pieces: [Any]) -> Object {
      var string = ""
      var attachments = Object()
      for item in pieces {
        if let t = item as? String {
          string += t
        } else {
          attachments["{\(string.utf16.count), 1}"] = item
          string += "\u{fffc}"
        }
      }
      return [
        "WFSerializationType": "WFTextTokenString",
        "Value": ["string": string, "attachmentsByRange": attachments] as Object,
      ]
    }
    func variable(_ value: Object) -> Object {
      ["WFSerializationType": "WFTextTokenAttachment", "Value": value]
    }
    let url = "http://\(c.host):8421"
    let task = action("dictatetext", "Request", ["WFDictateTextStopListening": "After Pause"])
    let challenge = action(
      "downloadurl", "Challenge", ["WFURL": url + "/challenge", "WFHTTPMethod": "GET"])
    let input = action(
      "gettext", "Signature input",
      ["WFTextActionText": text([challenge, "\n", task, "\n", c.key])])
    let digest = action("hash", "Signature", ["WFInput": variable(input), "WFHashType": "SHA256"])
    let message = action(
      "gettext", "Message", ["WFTextActionText": text([challenge, "\n", digest, "\n", task])])
    let receipt = action(
      "downloadurl", "Receipt",
      [
        "WFURL": url + "/task", "WFHTTPMethod": "POST", "WFHTTPBodyType": "File",
        "WFRequestVariable": variable(message),
      ])
    action(
      "notification", "Status",
      [
        "WFNotificationActionTitle": "Skydive Remote", "WFNotificationActionBody": text([receipt]),
        "WFNotificationActionSound": false,
      ])
    let shortcut: Object = [
      "WFWorkflowActions": actions,
      "WFWorkflowIcon": [
        "WFWorkflowIconStartColor": 463_140_863, "WFWorkflowIconGlyphNumber": 59511,
      ], "WFWorkflowTypes": [], "WFWorkflowImportQuestions": [],
      "WFWorkflowInputContentItemClasses": [], "WFWorkflowOutputContentItemClasses": [],
      "WFWorkflowClientVersion": "4000.0.0", "WFWorkflowMinimumClientVersion": 900,
      "WFWorkflowMinimumClientVersionString": "900", "WFWorkflowHasShortcutInputVariables": false,
    ]
    let draft = PhoneConfig.folder.appendingPathComponent(UUID().uuidString + ".shortcut")
    let file = PhoneConfig.folder.appendingPathComponent("Skydive Remote.shortcut")
    defer { try? FileManager.default.removeItem(at: draft) }
    try PropertyListSerialization.data(fromPropertyList: shortcut, format: .binary, options: 0)
      .write(to: draft, options: .withoutOverwriting)
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/shortcuts")
    p.arguments = [
      "sign", "--mode", "people-who-know-me", "--input", draft.path, "--output", file.path,
    ]
    p.standardOutput = FileHandle.nullDevice
    p.standardError = FileHandle.nullDevice
    try p.run()
    p.waitUntilExit()
    guard p.terminationStatus == 0, NSWorkspace.shared.open(file) else {
      throw Failure("Shortcut signing failed. Check iCloud and Shortcuts.", 69, "shortcut_signing")
    }
    if wantsJSON { return }
    print(
      "Add the private Skydive Remote shortcut. On the iPhone select it under Settings → Action Button → Shortcut. Do not share the personalized shortcut."
    )
  }
}
