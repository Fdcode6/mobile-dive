# Mobile Dive for iPhone

Speak to Skydive on your paired Mac and watch it work on the iPhone. The iPhone shares the display and microphone only when you start sharing. You can keep talking while you switch apps.

## Get started

1. Unlock both devices on the same Wi-Fi. Use iOS 27 or later and macOS 26 or later. Open the [Mac companion](https://mobile-dive.web.app/download#mac) and complete [Mac setup](../README.md#first-session). Allow Local Network access on both devices.
2. On iPhone, enable **Settings → Privacy & Security → Developer Mode**. Restart and confirm if prompted. Select **Mobile Dive** and enter the code displayed by the Mac to authorize control. Existing **Skydive Remote** control pairings can remain in place.
3. Tap **Get started** for the walkthrough. To link screen and voice, choose **Pair iPhone** on the Mac dashboard. Tap **Scan pairing code** on the phone and confirm the trusted Mac’s name. The code contains a secret. Keep it private.
4. **Ready to talk** means the app has a stored pairing. Use **Settings → Check connection** to check the encrypted connection without opening the microphone or sharing the screen. With build 3 or later on both devices, the check also reports common Mac setup problems. A successful check does not start a call.
5. Close any manual viewer on the Mac and wait a few seconds. Check the name beside the computer icon under **Mobile Dive**. Tap **Start Skydive** at the bottom. Build 3 and later check the Mac first. If the check fails, follow the correction and start again. Once ready, allow microphone access and enable **Microphone** in Apple’s picker. Tap **Share Entire Screen**. Dismiss the panel by tapping outside it.
6. Wait for **Listening**. To practice, tap **+** at the top right. Say “Tap plus twice,” then “Now tap minus once.” Watch the counter change from 0 to 2 to 1. Keep the phone upright and unlocked.
7. Tap **×** at the bottom right or use the sharing indicator at the top of the display. If a call drops, check the phone before starting another.

If Skydive pauses for usage, review its Usage prompt on the Mac. The iPhone’s microphone setting cannot clear an account pause. End any earlier session before starting again.

## Starting on cellular

Keep the paired Mac awake and Mobile Dive running when you leave Wi-Fi. Check **Settings → Check connection** on the phone after switching. The result includes the control link as well as the connection to the Mac.

During **Warming up**, Mobile Dive retries an unavailable control link for up to 18 seconds. It asks for microphone and sharing access only after the check succeeds. Tap **Cancel** to stop. If Tailscale works but the iPhone refuses a new Apple connection, put the phone on Wi-Fi briefly to let the Mac rebuild the tunnel. You can switch back to cellular when it shows Tailscale again.

## If the connection drops

With build 9 on both devices, **Reconnecting** means control is paused. Keep the phone unlocked and the sharing session open. The apps try to recover for up to 15 seconds without opening the picker again. Wait for **Listening** and check the screen before repeating a request. Commands from the gap are not replayed. Tap **×** to stop at any time.

If the session ends, tap the idle orb to dismiss the error. This leaves the pairing intact and does not start sharing. A new session needs your approval in the system picker. If the existing Apple control tunnel was lost on cellular, return to Wi-Fi.

## The listening orb

When a call starts, the orb moves beside **Mobile Dive** at the top. The **Listening** indicator and the light along the bottom follow your voice. Skydive replies appear in the center. Tap a reply to read or clear it.

Use **Settings → Voice glow** to turn the light off. Reduce Motion keeps the effects still. The **ⓘ** button shows what gets shared, your Mac and the connection latency when available. The timer runs only during sharing.

## Settings and shortcuts

Open **Settings → Full setup guide** in Mobile Dive to revisit any step without changing the pairing. The first walkthrough covers the local setup. Two optional guides are available in Settings.

- **Set the Action Button.** Choose **Settings → Action Button → Shortcut → Toggle Mobile Dive** in iOS. Hold to start or end a session. Starting still requires Apple’s sharing picker.
- **Away from home.** Enable remote access on your Mac while both devices are on Wi-Fi with Tailscale connected on the same account. Scan the updated code. Already paired? Use **Pair a different Mac** in Mobile Dive settings and confirm the same trusted Mac. Check **Tailscale** on the Mac dashboard before leaving. Reconnecting after a drop may require Wi-Fi. [Remote setup](../README.md#away-from-home)

## Read a reply

Ask Skydive a question during a call. When it uses **Send answer** in the Mac viewer, tap the centered answer to see the full text. The latest answer remains in app memory until cleared, replaced, a new session starts or the pairing changes. The phone does not play back Mac audio.

**Answer notifications** are optional. When Mobile Dive is in the background, an enabled notification can show a preview of the answer, including on your Lock Screen. Use **Clear answer** to dismiss the current reply. The phone’s receipt means the app received text, independently of notification delivery.

## Privacy and recovery

- Sharing includes visible notifications and nearby speech. The phone leaves system audio off. Skydive uses its online service and can see and control the Mac desktop too. End sharing before opening sensitive apps. Handle authentication, approvals and consequential actions yourself.
- **Connection failed.** Check Local Network under Privacy & Security on the Mac and in iOS app settings. Retry from the Mac dashboard. Confirm both devices are awake and the Wi-Fi network allows device-to-device connections.
- **No microphone or video.** End other screen viewers or calls, return to portrait orientation and restart with the microphone enabled in the picker. Screen lock and prolonged media gaps can end a call.
- **Removing access.** **Forget this Mac** removes the phone app’s screen and voice pairing. Revoke the Mac separately in Developer Mode to remove device control.

## Build and test

The iPhone app displays **Mobile Dive**. Its internal Xcode project and scheme remain `SkydiveLive`. Use Xcode 27 with the iOS 27 SDK, the Metal Toolchain component and [XcodeGen](https://github.com/yonaskolb/XcodeGen). The app links Apple frameworks and the [shared transport](../Shared/README.md). From this directory, run an unsigned build and the synthetic Mac media tests.

```sh
xcodegen generate
xcodebuild -project SkydiveLive.xcodeproj -scheme SkydiveLive \
  -configuration Release -destination 'generic/platform=iOS' \
  CODE_SIGNING_ALLOWED=NO build
sh Tests/check.sh
```

For device testing, open the generated project in Xcode, select your development team and build for your phone. A different bundle identifier has its own Keychain and app container. The simulator supports layout review. Test screen sharing, permissions, background capture and input on hardware.

A development installer can privately transfer `Documents/live.json` in place of a QR scan. The phone imports the pairing into the unlocked-device-only Keychain and deletes the file. The replaceable `Documents/live-status.json` diagnostic contains the current phase, duration, practice counter, media counts and whether the Mac reported readiness. Counts measure local capture. The diagnostic contains no audio, images, answers, addresses or secrets.

The synthetic media tests cover HEVC keyframe recovery, standalone JPEG fallback and conversion from 44.1 or 48 kHz input to 48 kHz mono PCM16.


Run the [isolated simulator test](../Tests/Simulator/README.md) to check preflight, foreground answers, notification opt-in, background delivery, expansion and clearing without a physical device.
