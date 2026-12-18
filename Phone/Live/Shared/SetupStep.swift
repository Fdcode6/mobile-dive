import Foundation

/// Guides are safe to revisit. Only a deliberate button press may start pairing or request access.
enum SetupStep: Int, CaseIterable, Identifiable {
  case network, developer, control, pair, mac, share, tryIt, shortcut, remote
  var id: Int { rawValue }
  var title: String { content.0 }
  var symbol: String { content.1 }
  var summary: String { content.2 }
  var instructions: [String] { content.3 }

  private var content: (String, String, String, [String]) {
    switch self {
    case .network:
      return ("Get the Mac app", "laptopcomputer",
        "Your Mac runs Skydive. Your iPhone shares its screen and microphone when you start a session.", [
          "Get both apps at mobile-dive.web.app/download. Install Mobile Dive through TestFlight on iPhone. On Mac, unzip and move Mobile Dive to Applications.",
          "Use iOS 27 or later and an Apple silicon Mac with macOS 26 or later and access to Skydive in ChatGPT.",
          "Join the same Wi-Fi, unlock both devices and allow Local Network access when asked."
        ])
    case .developer:
      return ("Enable Developer Mode", "hammer",
        "This lets the Mac send taps and keystrokes. Only pair a Mac you trust.", [
          "On your iPhone, open Settings → Privacy & Security → Developer Mode.",
          "If it’s off, turn it on, restart and confirm. If it’s already on, keep it on.",
          "If the option is missing, connect by USB and pair the phone with Xcode on the Mac first."
        ])
    case .control:
      return ("Allow iPhone control", "iphone.gen3",
        "First, authorize the Mac to control this phone.", [
          "Open Mobile Dive on your Mac. Choose Pair iPhone.",
          "In Developer Mode on iPhone, choose Mobile Dive and enter the code shown on your Mac.",
          "When iPhone control connects, try View iPhone on the Mac. Close the viewer before using voice."
        ])
    case .pair:
      return ("Scan the Mac code", "qrcode.viewfinder",
        "This private code links your screen and microphone to the Mac.", [
          "In Mobile Dive on the Mac, choose Pair iPhone to show a QR code.",
          "Choose Scan pairing code on iPhone. Allow camera access and scan the code.",
          "Confirm the name of your Mac. Keep the code private. If the right Mac is already paired, continue."
        ])
    case .mac:
      return ("Set up voice", "waveform",
        "The Mac shows what’s left to do. You only need to finish these steps once.", [
          "Install the included Skydive Microphone if needed. This requires administrator approval and restarts Mac audio. Finish any calls first.",
          "Under Accessibility, choose Allow and enable Mobile Dive in System Settings.",
          "Open Skydive through ChatGPT. Sign in and grant Skydive access to the microphone, screen recording and Accessibility."
        ])
    case .share:
      return ("Share your screen", "rectangle.on.rectangle",
        "Your entire screen, including notifications, and your voice will go to the Mac.", [
          "Keep the Mac awake and unlocked. Close the manual viewer. Hold the iPhone upright and start a session.",
          "Allow microphone access. In Apple’s sharing panel, turn on Microphone and tap Share Entire Screen.",
          "Tap outside the panel. Wait for Listening. Skydive can see the Mac desktop too, so close anything sensitive."
        ])
    case .tryIt:
      return ("Try a conversation", "mic",
        "You can keep talking, even when you switch apps.", [
          "Tap + in the upper right. Say “Tap plus twice on my iPhone.” Look for 2.",
          "Say “Now tap minus once.” Then try “Open Calculator and calculate 83 times 17.”",
          "End the session in the app or tap the sharing indicator at the top of the screen. Handle purchases, approvals and sign-ins yourself."
        ])
    case .shortcut:
      return ("Set the Action Button", "button.programmable",
        "Optional. Start and stop a session without finding the app.", [
          "On a supported iPhone, open Settings → Action Button and swipe to Shortcut.",
          "Choose Toggle Mobile Dive. Search for Mobile Dive if it’s hard to find.",
          "Hold the button to open the sharing panel. Hold it again during a call to stop."
        ])
    case .remote:
      return ("Away from home", "globe",
        "Optional. Try a local session first. Remote control depends on keeping an existing connection alive.", [
          "While on the same Wi-Fi, install Tailscale on both devices. Use the standalone Mac app. Sign in to the same account and connect.",
          "On your Mac, open Setup guide → Away from home and enable remote access. Scan the new pairing code on iPhone.",
          "Check that the Mac shows Tailscale before leaving Wi-Fi. Keep the Mac awake and unlocked. A dropped control connection can require returning to Wi-Fi."
        ])
    }
  }
}
