# Mobile Dive and the iPhone CLI

[**Mobile Dive setup**](Live/README.md) · [iPhone guide](Live/iOS/README.md) · [Agent instructions](agent.md) · [Field notes and recovery](field-notes.md)

Use [Mobile Dive](https://mobile-dive.web.app/download) on both devices for continuous voice. The Mac companion includes the integrated CLI and a manual iPhone viewer. The separate desktop npm release lacks these iPhone features.

| Goal | How to start |
|---|---|
| Talk to Skydive across apps | Start a live session on iPhone or use **Toggle Mobile Dive** on the Action Button. |
| Control the iPhone yourself | Choose **View iPhone** (⌘I) on the Mac. Click, drag, scroll, use **Open app**, or enter text. |
| Ask an agent to do one task | Use the Mac companion’s `iphone run --json` command. |
| Send one dictated task without the iPhone app | Use the [legacy dictation shortcut](#legacy-dictation-shortcut) with Tailscale. |

Start on the same Wi-Fi, allow Local Network access and keep both devices unlocked. Apple control pairing requires Developer Mode on iOS 27 or later. The Mac runs Skydive through ChatGPT. Tailscale is optional for remote access. Neither a public server nor SSH is required.

## Use the bundled CLI

Open Mobile Dive on the Mac and [pair the iPhone](Live/README.md#first-session). Check the installed executable before invoking it.

```sh
cli="/Applications/Mobile Dive.app/Contents/MacOS/skydive-mac-cli"
"$cli" --help
"$cli" iphone status --json
```

The first help screen must list `iphone`. Desktop-only CLIs can interpret a subcommand as a task.

| Command after `iphone` | Purpose |
|---|---|
| `status --json` | Inspect the running service, control route and voice phase. |
| `view` | Open the interactive viewer for manual control. |
| `run --json "Open Calculator and calculate 19 times 23"` | Delegate one task. Use `-` for standard input. |
| `cancel` | Request cancellation of the active session. Check the phone for partial effects. |
| `stop` | Shut down the service and disconnect the phone. |
| `start` | Start the standalone service if none is running. For live voice, open the Mac app instead. |
| `shortcut` | Create a personal legacy dictation shortcut when remote access is enabled. |

Only one viewer, task or live session can run at a time. A manual viewer can occupy the phone microphone. Close it and allow a few seconds before starting voice. After a timeout, inspect the phone before retrying.

## Build the standalone CLI

Use Apple silicon, macOS 26 or later, Xcode command line tools and Rust 1.95. The build includes Swift, VideoToolbox and [two MIT-licensed source forks](Vendor/README.md). For the full companion apps, follow the [app build instructions](Live/README.md#build-locally).

```sh
make iphone
cd build/iphone
./skydive-mac-cli iphone setup
```

For a new local pairing, select **Mobile Dive** under **Settings → Privacy & Security → Developer Mode** on the iPhone and enter the code from the Mac. The CLI verifies the phone’s control key before saving the pairing in the Mac login Keychain. Existing pairings can use `iphone start` directly. Avoid running a second service alongside Mobile Dive.

## Legacy dictation shortcut

This flow uses a separate one-shot HTTP receiver on the Mac’s authenticated Tailscale address. The receiver stays off in local-only mode. To use continuous voice choose **Toggle Mobile Dive** instead.

1. On shared Wi-Fi, sign in to the same Tailscale account on both devices. Use the standalone Mac app in Applications.
2. If already paired, enable remote access in **Mobile Dive → Setup guide → Away from home**, then run `"$cli" iphone shortcut`. For a fresh standalone installation use `./skydive-mac-cli iphone setup --tailscale`. With multiple same-account iOS devices, add `--peer` and the phone’s Tailscale IPv4 address at setup. The default Apple RemotePairing port is 49152. Use `--port` for a different port.
3. Add the personal shortcut on the Mac. With Shortcuts iCloud sync enabled, select **Settings → Action Button → Shortcut → Skydive Remote** on iPhone. Review the prompts for dictation, access to your Mac’s private address, sending text and notifications.
4. Confirm `travel_ready` and `listening` are true. Hold the Action Button, dictate a harmless calculation and inspect the screen. The opening notification confirms acceptance only.

## Connection lifecycle

Local Apple control uses the paired phone’s address and Bonjour discovery. The Mac checks the device key before accepting a new route, keeps that tunnel between tasks, and probes for recovery after Wi-Fi changes. The screen stream is separate. [Media and control details](Live/Shared/README.md)

With remote access enabled, confirm `travel_ready: true` before leaving Wi-Fi and keep the Mac online. A retained tunnel can survive a switch to cellular. A new one can require returning to Wi-Fi. In the original dictation tests, waiting about 15 seconds after a switch helped. Continuous voice and handoffs need independent verification. [Handoff evidence](field-notes.md#how-to-repeat-the-handoff-test)

The standalone log is `~/Library/Application Support/Skydive Phone/events.log`. The Mac companion uses `live.log` in the same folder. [Diagnose a timeout](field-notes.md#diagnose-a-timeout-before-retrying) before repeating any task.

## Privacy and teardown

Your Mac account can send commands through a private local socket. Protect the account and the generated shortcut, which contains a secret. Never publish QR codes, pairing files or personalized shortcuts. Skydive can see the desktop and may retain task text or answers in titles. Handle authentication, approvals and sensitive actions yourself.

Stop the service before replacing the executable, on Wi-Fi after active sessions finish. A replacement can trigger a Keychain prompt. To retire the setup, forget the Mac in Mobile Dive on iPhone, revoke the separate Developer Mode pairing and remove the personal shortcut. The original Mac credential is named **Skydive iPhone** in the login Keychain.
