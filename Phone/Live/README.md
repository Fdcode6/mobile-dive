# Mobile Dive

Talk to Skydive on your iPhone. Your Mac runs Skydive through ChatGPT, displays the shared iPhone screen and sends taps, swipes and keystrokes back to the phone. Mobile Dive connects the two devices directly. Skydive still uses its online service.

Start with **both devices unlocked and on the same Wi-Fi**. You need an iPhone running iOS 27 or later, an Apple silicon Mac running macOS 26 or later, Skydive access in ChatGPT and Mobile Dive on both devices. Tailscale is optional for [use away from home](#away-from-home). The published desktop npm package does not include Mobile Dive.

[Mac download](https://mobile-dive.web.app/download#mac) · [iPhone TestFlight](https://testflight.apple.com/join/v1aUvTQM) · [iPhone guide](iOS/README.md) · [Agent guide](../agent.md) · [Build from source](#build-locally)

Open the DMG on Mac and drag Mobile Dive into Applications. The welcome code opens the iPhone download in Camera. If you started on iPhone, share the Mac link from the first setup step or Settings. After pairing, the Mac app checks for signed updates automatically.

## First session

1. **Allow local access.** Open Mobile Dive on both devices. Allow Local Network access when asked. On iPhone, turn on **Settings → Privacy & Security → Developer Mode**. Restart and confirm if prompted. If the option is missing, connect the iPhone by USB and pair it with Xcode first.
2. **Authorize control.** Choose **Pair iPhone** on the Mac. In Developer Mode on the iPhone, choose **Mobile Dive** and enter the code displayed on the Mac. An existing **Skydive Remote** pairing can be reused. Allow access to your existing **Skydive iPhone** login Keychain item if prompted.
3. **Link screen sharing and voice.** On the Mac dashboard, choose **Pair iPhone** to show a private QR code. Tap **Scan pairing code** on iPhone, allow the camera, and confirm the Mac name. If the correct Mac is already paired, skip this step. Keep the code out of screenshots and logs.
4. **Prepare Skydive.** On the Mac dashboard, finish **Voice input**, **Accessibility** and **Skydive**. The bundled Skydive Microphone needs administrator approval and restarts Mac audio. Finish calls first. An installed compatible Skywire Microphone also works. Open Skydive through ChatGPT and grant its microphone, screen recording and accessibility access.
5. **Share.** Close the manual viewer and wait a few seconds. Hold the iPhone upright, check the Mac name under **Mobile Dive** and tap **Start Skydive**. Build 3 and later check the connection before opening the sharing picker. Follow any correction on your phone. Allow microphone access. Turn on **Microphone** in Apple’s picker, choose **Share Entire Screen**, then tap outside the panel. Keep the Mac awake and unlocked.
6. **Talk.** Wait for **Listening**. To practice, tap **+** at the top right. Say “Tap plus twice” and then “Now tap minus once.” Watch the counter go from 0 to 2 to 1. Try “Open Calculator and calculate 83 times 17.” You can keep talking after switching apps.

Tap **×** at the bottom right on iPhone, choose **End session** on Mac or stop screen sharing from the iPhone’s sharing indicator. Ending a call keeps the Apple control connection available. Closing the dashboard leaves Mobile Dive in the menu bar. Quit the Mac app to disconnect everything.

## After setup

- **Review the guide.** Choose **Settings → Full setup guide** in the iPhone app or **Setup guide** on the Mac (⌘,). You can revisit individual steps without resetting the pairing.
- **Control the phone manually.** Choose **View iPhone** (⌘I) on the Mac. Click to tap, drag to swipe, or use **Open app**, **Switcher**, **Home** and Spotlight. To enter text, select a field on the phone, then use **Type on iPhone**. Close the viewer with ⌘W before a voice session. Its display stream can occupy the phone microphone.
- **Read an answer.** During voice, Skydive can use the Mac viewer’s **Answer → Send answer** control. On iPhone tap the centered answer to read the full text. **Received on iPhone** confirms receipt by the app. The iPhone does not play back Skydive’s voice. Optional **Answer notifications** can reveal text on the Lock Screen.
- **Set the Action Button.** On supported iPhones choose **Settings → Action Button → Shortcut → Toggle Mobile Dive**. Hold to start the sharing flow or hold again to end a call. Apple still presents the system picker. The older Skydive Remote dictation shortcut is a separate [one-shot workflow](../README.md#legacy-dictation-shortcut).

## Manual viewer orientation

The Mac **View iPhone** window fits portrait and landscape pictures. For native display frames,
manual viewing periodically asks the existing device connection for the interface orientation.
The picture and its inverse touch mapping change together; an orientation answer alone does not
retarget a click on the last displayed picture. A rotation during a drag cancels that gesture.
Device PNG fallback images already come upright. If their orientation is unknown, the picture
stays visible and touch/scrolling pause until a new frame supplies a usable mapping.

Orientation requests run only while the manual viewer is open, never from status reports or
voice sessions. They do not open a new connection, retry, or change pairing. A request can take
up to the existing five-second SpringBoard timeout. Controls show “Checking orientation…”
and pause during the request; input made during that pause is discarded, not queued or replayed.
Polling waits until any active drag finishes. The voice viewer retains its existing portrait-only
display and freshness gates. Orientation is queried separately from capture, so
rapid physical rotation and orientation direction still require testing on each device. The
`LiveSwapLandscape` Mac preference reverses the two landscape directions for devices that need it.

This does not enable landscape capture in the iPhone broadcast encoder, which still requires
portrait buffers, or fix devices on which CoreDevice refuses screen sharing. Still-frame fallback
continues to depend on the existing screenshot service. No release or phone installation is
needed for the isolated checks: `make orientation-test` uses synthetic pixels;
`make viewer-test` briefly opens the real viewer with synthetic frames and no device connection.

## Away from home

While on the same Wi-Fi, connect Tailscale on both devices using the same account. Use the standalone Mac app in Applications. In the Mac **Setup guide → Away from home**, choose **Enable remote access**. Scan the updated QR code on the phone. In the Mac dashboard, check that **iPhone control** says **Tailscale** before leaving Wi-Fi.

After switching to cellular, use **Settings → Check connection** on the phone. Look for confirmation that controls and audio are ready. **Warming up** gives Apple control up to 18 seconds to recover before the app asks for microphone or screen access. Cancel stops that startup attempt.

Keep the Mac running. A previously opened control tunnel can survive a switch to cellular, but the phone may refuse a new connection until it returns to Wi-Fi. With build 9 on both devices, an ongoing call can recover from a short network interruption. The media link stays on its original route and the Mac rechecks the existing Apple tunnel. **Disable remote access** restores local-only operation. [Handoff evidence and limitations](../field-notes.md#how-to-repeat-the-handoff-test)

## Troubleshooting

| Symptom | Next check |
|---|---|
| Looking for iPhone | Unlock the phone on the same Wi-Fi and check Developer Mode. Avoid guest networks that block communication between devices. |
| Local Network warning | On the Mac, choose **Settings** in the dashboard, allow Mobile Dive under **Privacy & Security → Local Network**, then choose **Retry**. On iPhone check the app’s Local Network permission too. |
| Paired but unreachable | In iPhone Mobile Dive **Settings**, use **Check connection** to test the authenticated link without sharing your screen or microphone. Check **iPhone control** separately on the Mac. |
| Voice never reaches Listening | Close other viewers and calls. Check Voice input and Accessibility, then Skydive’s microphone access. Start a fresh session with Microphone enabled in the sharing picker. |
| Tailscale connected, control offline | Leave the Mac app open. Check that Tailscale is on and both devices are unlocked. If Apple refuses a fresh control connection on cellular, put the iPhone on Wi-Fi briefly. Wait for **Tailscale** on the Mac before switching back. |
| Reconnecting | Control is paused. Keep sharing and wait up to 15 seconds for **Listening**. Use **×** to stop at any time. |
| Session ended | Tap the idle orb to dismiss the message. Check the phone before giving a command again. If the Apple tunnel was lost, reconnect on Wi-Fi. |

## Build locally

Use Xcode 27 with the Metal Toolchain for iOS, Swift, Rust 1.95 and XcodeGen. Run these commands from the repository root.

```sh
make phone-test live-test
make live-mac
make live-ios
```

The default Mac build is ad hoc signed for development. Set `LIVE_SIGN` to your Mac signing identity for more stable permissions. To install on a phone, provide `LIVE_TEAM` and `LIVE_TARGET` (the device identifier from `xcrun devicectl list devices`) to `make live-ios`. Without them the default iOS build is an unsigned compile check. A new signing team may need a different bundle identifier and Xcode signing setup. Use QR pairing for custom IDs.

Copy `build/live/Mobile Dive.app` to Applications. Only one process can own the device listener. If the standalone preview is running, end all active tasks and stop it on Wi-Fi before opening Mobile Dive. The app includes the CLI.

```sh
cli="/Applications/Mobile Dive.app/Contents/MacOS/skydive-mac-cli"
"$cli" iphone status --json
```

Check `live_listening` for listener availability and `voice` for the native voice phase. Only **Listening** indicates the companion detected Skydive using the microphone with fresh phone media. Verify results on the phone. The local log is in `~/Library/Application Support/Skydive Phone/live.log`.

## Privacy and limits

- Sharing includes visible notifications and nearby speech. The app changes the Mac’s default input during calls. Other Mac apps using that input may receive the phone audio. After a crash check **Sound → Input** before restarting. [Driver setup and removal](Audio/README.md)
- The companion instructs Skydive to stay in the iPhone window. Skydive can still see and control the Mac desktop. Keep sensitive content off both screens and handle sign-ins, approvals, purchases and other consequential actions yourself. Listening can consume Skydive usage while idle.
- Apple control pairing and [encrypted media pairing](Shared/README.md) use separate credentials. **Forget this Mac** on iPhone removes media pairing. To revoke control too, remove the computer in Developer Mode.
- [Physical-device study](../continuous-voice.md) · [Field notes](../field-notes.md)

## Diagnostics

- If Skydive pauses for usage, review the prompt on the Mac. Wait for a reset or choose Continue if you want to spend your remaining allowance. End a previous stalled session before starting again. Mobile Dive does not click Continue.
- Run **Settings → Check connection** in the phone app to check the encrypted link without opening the microphone or sharing a screen. The same check runs automatically before a call. The Mac checks for a busy viewer, lock, missing access, microphone driver and device connection. Follow the correction and retry.
- If the Mac is missing from Developer Mode, check **Privacy & Security → Local Network** on the Mac. On macOS versions with an Add button, select the copy of Mobile Dive in Applications if it is missing. Choose **Retry** in Mobile Dive. Keep older builds archived to avoid duplicate app registrations.
- When optional remote access is enabled, **Setup guide → Away from home** also shows local discovery problems. A healthy local viewer keeps working if Tailscale is offline. The companion tries a verified remote route again while idle, preserving the local route if verification fails.
- [Run the isolated answer and notification test](Tests/Simulator/README.md) · [Read the protocol and media budgets](Shared/README.md)

## Preparing a release

- Use `sh Phone/Live/Build/check.sh` after building both signed development apps. It verifies build metadata, permissions, privacy declarations, resources, notices, signatures and accidental inclusion of pairing files. Check the current versions in the built plists. XcodeGen reads the iOS version from `iOS/project.yml`.
- Before distributing the Mac app, build for the intended CPU architecture without `LIVE_TARGET`. Use Developer ID Application signing for the app and bundled audio driver. Notarize and staple the Mac app. Run `sh Phone/Live/Build/check.sh public "/path/to/Mobile Dive.app" "/path/to/SkydiveLive.app"` against the matching signed apps. Keep the development ZIP private.
- Test first pairing on a clean Mac and phone. Confirm Local Network prompts, control verification, QR scanning and Check connection before requesting microphone access. Test a real spoken answer and the opt-in notification while another app is active. Check that ending the session restores the original microphone. Test a remote handoff separately.
- For the iPhone, confirm the intended build and invitation URL in TestFlight. The [download page](https://mobile-dive.web.app/download) accepts separate Mac and iPhone destinations. Its [privacy page](https://mobile-dive.web.app/privacy) explains capture, replies and revocation.


See [release checks](Build/RELEASE.md) for candidate, notarized build and ZIP validation.
