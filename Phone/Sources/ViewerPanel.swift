import AppKit
import SwiftUI

enum DiveStyle {
  static let base = Color(red: 0.021, green: 0.036, blue: 0.079)
  static let raised = Color(red: 0.069, green: 0.101, blue: 0.174)
  static let mid = Color(red: 0.64, green: 0.72, blue: 0.852)
  static let subtle = Color.white.opacity(0.09)
  static let accent = Color(red: 0.38, green: 0.755, blue: 1)
  static let mint = Color(red: 0.44, green: 0.87, blue: 0.71)
  static let ocean = LinearGradient(colors: [Color(red: 0.68, green: 0.92, blue: 1), accent],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
}

struct DiveButton: ButtonStyle {
  var primary = false
  var stop = false
  var height = 36.0
  @Environment(\.isEnabled) private var enabled
  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .font(.system(size: 14, weight: .semibold))
      .foregroundStyle(primary ? Color.black : stop ? DiveStyle.accent : Color.white)
      .padding(.horizontal, 10)
      .frame(maxWidth: .infinity, minHeight: height)
      .background {
        if primary { DiveStyle.ocean }
        else if stop { DiveStyle.accent.opacity(0.095) }
        else { Color.white.opacity(0.074) }
      }
      .clipShape(RoundedRectangle(cornerRadius: 10))
      .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.white.opacity(0.08)))
      .opacity(!enabled ? 0.46 : configuration.isPressed ? 0.65 : 1)
      .contentShape(Rectangle())
  }
}

/// UI state only. Never infer a reply from iPhone field text or arbitrary desktop content.
final class ViewerModel: ObservableObject {
  weak var canvas: PhoneCanvas?
  @Published var status = "Connecting…"
  @Published var counter = ""
  @Published var input = ""
  @Published var message = ""
  @Published var replyState = ""
  @Published var canReply = false
  @Published var waiting = false
  @Published var enabled = false
  @Published var coordinateEnabled = false
  @Published var error = ""
  @Published var level = 0.0
  private var sending: UUID?

  func notify(_ text: String) {
    error = text
    DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
      if self?.error == text { self?.error = "" }
    }
  }
  func sendAnswer() {
    guard canReply, enabled, !waiting, let send = canvas?.onAnswer else { return }
    let value = message.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !value.isEmpty, value.utf8.count <= 4096 else {
      replyState = value.isEmpty ? "Enter an answer first" : "Shorten the answer to 4 KB"
      return
    }
    let id = UUID()
    sending = id
    waiting = true
    replyState = "Delivering…"
    send(value, id)
    DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
      guard let self, self.sending == id else { return }
      self.waiting = false
      self.replyState = "Delivery unconfirmed"
    }
  }
  func acknowledge(_ id: UUID) {
    guard sending == id else { return }
    sending = nil
    waiting = false
    message = ""
    replyState = "Received on iPhone"
  }
}

struct ViewerPanel: View {
  @ObservedObject var model: ViewerModel
  let voice: Bool
  let task: String?
  let height: CGFloat
  var compact: Bool { height < 750 }
  var row: CGFloat { compact ? 32 : 38 }
  var gap: CGFloat { compact ? 7 : 10 }

  private let apps = [
    ("Calculator", "com.apple.calculator"), ("Calendar", "com.apple.mobilecal"),
    ("Clock", "com.apple.mobiletimer"), ("Files", "com.apple.DocumentsApp"),
    ("Mail", "com.apple.mobilemail"), ("Maps", "com.apple.Maps"),
    ("Messages", "com.apple.MobileSMS"), ("Music", "com.apple.Music"),
    ("Notes", "com.apple.mobilenotes"), ("Photos", "com.apple.mobileslideshow"),
    ("Reminders", "com.apple.reminders"), ("Safari", "com.apple.mobilesafari"),
    ("Settings", "com.apple.Preferences"), ("Shortcuts", "com.apple.shortcuts"),
    ("Weather", "com.apple.weather")
  ]
  func field(_ placeholder: String, _ text: Binding<String>, _ action: @escaping () -> Void) -> some View {
    ViewerEntry(placeholder, text: text, action: action)
      .padding(.horizontal, 11).frame(height: row + 2)
      .background(.black.opacity(0.23), in: RoundedRectangle(cornerRadius: 9))
      .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(.white.opacity(0.16)))
      .accessibilityLabel(placeholder)
  }
  func caption(_ title: String) -> some View {
    Text(title).font(.system(size: 14, weight: .semibold))
      .padding(.top, compact ? 3 : 9)
  }
  var controls: some View {
    VStack(alignment: .leading, spacing: gap) {
      HStack(spacing: 8) {
        Button("Home", systemImage: "house") { model.canvas?.home() }
        Button("Switcher", systemImage: "rectangle.on.rectangle") { model.canvas?.switcher() }
          .help("Open the iPhone app switcher")
      }
      HStack(spacing: 8) {
        Menu {
          Button("Find with Spotlight") { model.canvas?.spotlight() }
          Divider()
          ForEach(apps, id: \.1) { item in
            Button(item.0) { model.canvas?.openApp(item.1) }
          }
        } label: {
          HStack {
            Image(systemName: "square.grid.2x2")
            Text("Open app")
            Spacer()
            Image(systemName: "chevron.down").font(.caption.bold())
          }.font(.system(size: 14, weight: .semibold))
            .padding(.horizontal, 11).frame(height: row)
            .background(.white.opacity(0.074), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(DiveStyle.subtle))
        }.menuStyle(.borderlessButton).menuIndicator(.visible)
          .padding(.horizontal, 10).frame(maxWidth: .infinity, minHeight: row)
          .background(.white.opacity(0.074), in: RoundedRectangle(cornerRadius: 10))
          .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(DiveStyle.subtle))
        Button { model.canvas?.spotlight() } label: { Image(systemName: "magnifyingglass") }
          .frame(width: 46).help("Open Spotlight on iPhone").accessibilityLabel("Spotlight")
      }
      HStack(spacing: 8) {
        Button("Up", systemImage: "arrow.up") { model.canvas?.up() }
        Button("Down", systemImage: "arrow.down") { model.canvas?.down() }
      }.disabled(!model.coordinateEnabled)
      caption("Type on iPhone")
      field("Select a phone field first", $model.input) { model.canvas?.typeText() }
      HStack(spacing: 7) {
        Button("Type") { model.canvas?.typeText() }
          .buttonStyle(DiveButton(height: row))
        Button("Return", systemImage: "return") { model.canvas?.enter() }
        Button { model.canvas?.erase() } label: { Image(systemName: "delete.left") }
          .frame(width: 46).help("Delete one character").accessibilityLabel("Delete key")
      }
      if voice {
        caption("Answer")
        if model.canReply {
          field("Reply to iPhone", $model.message, model.sendAnswer).disabled(model.waiting)
          Button("Send answer", systemImage: "paperplane.fill", action: model.sendAnswer)
            .buttonStyle(DiveButton(primary: true, height: row)).disabled(model.waiting)
          if !model.replyState.isEmpty {
            Text(model.replyState).font(.callout).foregroundStyle(DiveStyle.mid)
          }
        } else {
          Text("Use the latest iPhone app for replies.").foregroundStyle(DiveStyle.mid)
        }
      } else if let task {
        caption("Current task")
        Text(task).font(.system(size: 15)).lineSpacing(2).lineLimit(5)
      } else if !compact {
        caption("Gestures")
        Text("Click to tap. Drag to swipe. Scroll to move through a page.")
          .foregroundStyle(DiveStyle.mid).font(.system(size: 14)).lineSpacing(3)
      }
    }.buttonStyle(DiveButton(height: row)).disabled(!model.enabled)
  }
  var body: some View {
    VStack(alignment: .leading, spacing: compact ? 10 : 16) {
      HStack {
        VStack(alignment: .leading, spacing: 5) {
          Text("iPhone").font(.system(size: compact ? 22 : 26, weight: .semibold)).tracking(-0.6)
          HStack(spacing: 7) {
            Circle().fill(model.enabled ? DiveStyle.mint : DiveStyle.accent).frame(width: 7, height: 7)
            Text(model.status).font(.system(size: 14, weight: .medium)).lineLimit(1)
          }.foregroundStyle(DiveStyle.mid)
        }
        Spacer()
        if voice {
          HStack(spacing: 3) {
            ForEach(0..<5) { i in
              Capsule().fill(DiveStyle.ocean).frame(width: 4, height: 5 + (model.level * [12, 21, 29, 17, 9][i]))
            }
          }.frame(height: 36).accessibilityHidden(true)
        }
      }
      ScrollView {
        controls.padding(.horizontal, 2).padding(.vertical, 3)
      }.scrollBounceBehavior(.basedOnSize)
      VStack(alignment: .leading, spacing: 10) {
        Text(!model.coordinateEnabled && model.enabled
          ? "Orientation unavailable. Touch and scrolling paused."
          : model.error.isEmpty ? model.counter : model.error)
          .font(.system(size: 13, weight: .medium).monospacedDigit())
          .foregroundStyle(model.error.isEmpty ? DiveStyle.mid : DiveStyle.accent).lineLimit(2)
        Button(task == nil && !voice ? "Close viewer" : "End session", systemImage: voice ? "stop.fill" : "xmark") {
          model.canvas?.cancel()
        }.buttonStyle(DiveButton(stop: voice || task != nil, height: row))
      }
    }
    .padding(.horizontal, 20).padding(.top, 40).padding(.bottom, 18)
    .frame(width: 294, height: height)
    .background(DiveStyle.base).foregroundStyle(.white).tint(DiveStyle.accent).preferredColorScheme(.dark)
  }
}

/// Keep typed, pasted and Accessibility-set values in sync. A plain SwiftUI
/// field can display an AXValue change without updating its Binding on macOS.
private final class ViewerTextField: NSTextField {
  var changed: ((String) -> Void)?
  override func setAccessibilityValue(_ value: Any?) {
    guard isEnabled, let value = value as? String else { return }
    super.setAccessibilityValue(value)
    if let editor = currentEditor() { editor.string = value }
    stringValue = value
    changed?(value)
  }
  override func textDidChange(_ notification: Notification) {
    super.textDidChange(notification)
    changed?(currentEditor()?.string ?? stringValue)
  }
}

private struct ViewerEntry: NSViewRepresentable {
  let hint: String
  @Binding var value: String
  let submit: () -> Void
  @Environment(\.isEnabled) private var enabled
  init(_ placeholder: String, text: Binding<String>, action: @escaping () -> Void) {
    hint = placeholder
    _value = text
    submit = action
  }
  final class Coordinator: NSObject {
    var action: (() -> Void)?
    @objc func commit(_ sender: NSTextField) { action?() }
  }
  func makeCoordinator() -> Coordinator { Coordinator() }
  func makeNSView(context: Context) -> ViewerTextField {
    let field = ViewerTextField()
    field.isBordered = false
    field.drawsBackground = false
    field.focusRingType = .exterior
    field.placeholderString = hint
    field.setAccessibilityLabel(hint)
    field.font = .systemFont(ofSize: 15)
    field.textColor = .white
    field.isAutomaticTextCompletionEnabled = false
    field.usesSingleLineMode = true
    field.cell?.isScrollable = true
    field.cell?.sendsActionOnEndEditing = false
    field.target = context.coordinator
    field.action = #selector(Coordinator.commit)
    field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    return field
  }
  func updateNSView(_ field: ViewerTextField, context: Context) {
    field.isEnabled = enabled
    field.changed = { value = $0 }
    context.coordinator.action = submit
    let current = field.currentEditor()?.string ?? field.stringValue
    if current != value {
      field.currentEditor()?.string = value
      field.stringValue = value
    }
  }
}
