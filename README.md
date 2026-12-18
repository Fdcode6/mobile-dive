# Mobile Dive

Control your iPhone by voice with Skydive on your Mac.

[Get both apps](https://mobile-dive.web.app/download) · [Join TestFlight](https://testflight.apple.com/join/v1aUvTQM) · [Setup guide](Phone/Live/README.md) · [Privacy](https://mobile-dive.web.app/privacy)

## Try the beta

Use an Apple silicon Mac with macOS 26+, Skydive access through ChatGPT and an iPhone with iOS 27+ and Developer Mode. Keep both unlocked on the same Wi-Fi for pairing.

1. Open the [Mac disk image](https://mobile-dive.web.app/download#mac), drag Mobile Dive to Applications and open it. Scan the welcome QR with Camera to get the iPhone beta. Starting on iPhone? Share the Mac link from the first setup screen.
2. Choose **Pair iPhone** on the Mac and confirm the control code in iPhone Developer Mode. Then scan the private pairing QR with Mobile Dive. Keep that code private.
3. Complete the microphone and Accessibility checks on the Mac. Close the viewer. Tap **Start Skydive** on iPhone, turn on the microphone and share the entire screen. Try “Open Calculator and calculate 83 times 17.”

Skydive can see and control both devices. Stop sharing before opening sensitive content. For optional remote access, [set up Tailscale](Phone/Live/README.md#away-from-home) while both devices are still together.

## Develop

Use Xcode 27 with the Metal Toolchain, XcodeGen and Rust 1.95. Run from the repository root.

| Command | Result |
| --- | --- |
| `make live-mac` | Local companion at `build/live/Mobile Dive.app` |
| `make live-ios` | iOS compile check when no team or device is set |
| `make phone-test live-test` | Control, transport, audio and media checks |
| `bash Phone/Live/Tests/Simulator/run.sh` | Disposable simulator onboarding and session test |
| `python3 -B Phone/Live/Build/test_release.py` | Release validation tests |
| `sh Website/verify.sh` | Check hosting files, signed feed, ZIP and DMG |

The [Mac app](Phone/Live/Mac), [iOS app](Phone/Live/iOS) and [shared transport](Phone/Live/Shared) live under Phone/Live. Sources contains the Skydive integration. See [device control](Phone/README.md), [third-party notices](Phone/Vendor/README.md) and [field notes](Phone/field-notes.md).

## Release

See the [release checklist](Phone/Live/Build/RELEASE.md) and [Firebase guide](Website/README.md). Keep iOS beta iterations on 1.0 and increment the build. The Mac app uses a signed Sparkle feed after pairing. Keep signing keys, exported IPAs, private pairing data and waitlist records out of Git.
