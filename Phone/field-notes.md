# Skydive on iPhone · field notes and recovery

**Last verified 2026-12-18.** [Mobile Dive setup](Live/README.md) · [Live device results](#native-voice-results) · [Wi-Fi-first build and current status fields](#wi-fi-first-development-build-and-new-controls). The earlier builds in these notes used the name Skydive Live. The following network history covers the original one-shot preview. The Action Button triggered an iPhone task over 5G after the phone established a control session on Wi-Fi. The same session survived the return to Wi-Fi. **Keep the service running during handoff.** Restarting it on cellular can strand the phone until it joins Wi-Fi again.

These observations cover the local `feature/iphone` preview through `679825c`, on one iPhone 18 Pro running iOS 27.3, one Apple silicon Mac running macOS 27.2.1, and the standalone Tailscale Mac app 1.106.7. The build machine had Xcode 27.3. The integrated binary and desktop release both report 1.1.0. Check for `iphone` in the executable’s top-level `--help` before using it. The published desktop command can interpret ordinary text as a Mac task.

[Test evidence](#results-and-limits-of-the-evidence) · [Timeout diagnosis](#diagnose-a-timeout-before-retrying) · [Handoff test](#how-to-repeat-the-handoff-test) · [Implementation lessons](#implementation-lessons) · [Earlier approaches](#why-earlier-approaches-changed) · [Security](#setup-security-and-teardown)

## What the two connections do

1. **Request from iPhone to Mac.** The Skydive Remote shortcut dictates text, requests a single-use challenge, signs the message, posts it to the Mac’s Tailscale IPv4 address on TCP 8421, and shows the receipt. The Mac can receive this request while the phone is unreachable for control.
2. **Control from Mac to iPhone.** The CLI verifies the paired phone and opens a CoreDevice tunnel to its Tailscale address even on the same Wi-Fi. On demand, the Mac window displays the phone and translates input into touches and keystrokes. Skydive works through that window. Closing the window ends the screen session while retaining the tunnel.

A successful VPN ping proves only network reachability. The Shortcut’s opening notification confirms acceptance. To establish success, look for a live screen, a Skydive answer and the intended state on the phone. A read-only task can legitimately have zero inputs.

## Results and limits of the evidence

All times below are individual runs. Skydive duration covers the child CLI invocation. It excludes dictation, permission prompts, network settling and opening the viewer.

| Test | Evidence | Conclusion |
|---|---|---|
| Fresh connection on cellular | Tailscale responded and the Mac received a signed request. The iPhone refused a new Apple RemotePairing connection. | A voice command can arrive with no way to act on it. Do not promise a cellular cold start. |
| RoamRun direct-control experiment | With the same Tailscale socket after Wi-Fi was disabled, a live read found Calculator, a tap exposed the mode menu, and a second tap dismissed it. A fresh connection was refused. | An established tunnel can survive. This experiment used the separate RoamRun app. |
| First integrated cellular attempt, `f083aaf` | Shortcuts reported a timeout. No authenticated request or Skydive task appeared in the log. The old TCP socket was still established while the CLI reported `waiting_for_wifi`. | The timeout’s exact cause remains unknown. The earlier build lacked per-connection diagnostics. An open socket alone does not prove a working session. |
| Automatic recovery on Wi-Fi | The same service process went from `waiting_for_wifi` to ready. Its connection count increased from 1 to 2. The observer ran for 27.7 s, including the time spent waiting for Wi-Fi to be switched on. | Automatic reconnection worked. The exact time from rejoining Wi-Fi to recovery is unknown. No task was replayed. |
| Wi-Fi control after recovery | Action Button, 14 × 32. User confirmed success. 8.698 s, 9 inputs, 487 displayed frames. | Request and control worked after recovery. |
| Integrated 5G run, `679825c` | Action Button, 47 × 29. Skydive returned **1,363**. 7.427 s, 9 inputs, 426 frames. The phone refused a fresh connection. | The same service PID and TCP endpoints persisted from Wi-Fi through 5G and back. The connection count stayed at 1. Both upstream apps were stopped. |
| Phone screen check after the 5G run | The viewer reopened over 5G. By then the phone showed its lock screen. | The reported number matches the arithmetic. The follow-up view confirmed 5G, without independently capturing the final Calculator display. |

For the successful run, the Mac logged authentication at 10:46:23 UTC, a live screen at 10:46:24, and the answer and close at 10:46:32. A VPN probe briefly failed during each network transition. We waited about 15 seconds after the cellular indicator appeared before invoking. **Treat that delay as a practical starting point.** The code also changed between attempts, so the evidence does not isolate the effect of waiting.

Still unverified: two distinct Wi-Fi networks end to end, long idle periods on cellular, sustained weak-signal use, other phones and carriers, and a clean installation without full Xcode. The successful integrated run reused an existing signed Shortcut after validating its device configuration. Fresh Shortcut creation and onboarding need a separate clean-device test. Do not infer fleet-wide reliability or sustained frame rate from the table.

## Diagnose a timeout before retrying

Use the installed preview path below or substitute the path to the integrated build. These checks leave the live connection in place.

```sh
phone="$HOME/Library/Application Support/Skydive Phone/skydive-mac-cli"
"$phone" --help
"$phone" iphone status --json
tail -n 25 "$HOME/Library/Application Support/Skydive Phone/events.log"
```

The event log uses UTC. Compare entries for the specific attempt. Log absence is inconclusive if the service was stopped, started in the foreground, or running an older build. Never automatically repeat a submitted or uncertain task. Inspect the phone first, especially if the action could have side effects.

| Last evidence | What to check next |
|---|---|
| `running: false` | Verify the binary and Mac login session. Start on Wi-Fi. A failed status call can also mean the local socket is unreachable. |
| `waiting_for_tailscale` or `listening: false` | Check both Tailscale clients, the selected peer, the Mac’s address and which process owns port 8421. Stop a legacy listener before starting the integrated one. |
| `waiting_for_wifi` | Keep the service up. Wake and unlock the phone, join Wi-Fi with internet, and wait for recovery. The label describes link availability. It cannot tell which radio the phone is using. |
| `pairing_refused` | Check the pairing in Developer Mode and the Skydive iPhone login Keychain item. A changed phone identity or revoked pairing needs investigation. Avoid blindly deleting trust records. |
| No `Paired phone opened connection` | Check the Action Button assignment, Tailscale on both devices, network transition, permissions and the Mac listener. This line is emitted only after the source IP check. |
| Connection opened, no authentication | The challenge and submission normally use two connections. Check for an incomplete request, rejection, stale Shortcut, wrong host or an approval delay. A challenge expires after 35 s. A rejected or expired request is never submitted. |
| `Authenticated Action Button request` followed by `Not submitted` | Check the reason. Unlock the Mac, end manual viewing or let the active task finish. The service also waits 1.6 s after the prior window closes. |
| No `Live screen ready` | Check for a call, active camera or microphone, portrait orientation, a sleeping device or a stream failure. End a stuck manual session with `iphone cancel`. |
| Screen ready, then `focus lost`, `Skydive stopped` or missing reply | Check ChatGPT access, Mac Accessibility and screen permissions, an existing draft, and other CLI work. Inspect the device before deciding whether to repeat anything. |
| `Skydive answered` and `Screen closed` | Verify the returned value or visible change. An answer can describe a blocker. Cancellation cannot undo an action already sent. |

`ready` means the service last saw an authorized device session and a bound listener. It does not guarantee an unlocked phone, working dictation, available Skydive or a free viewer. Check `busy` as well. Frame and input counters reset when the window closes. Use the closing log entry for totals. Compare `connections` only within one PID. A retained session can recover without incrementing that count.

## How to repeat the handoff test

Run `make test` and `make phone-test` from the repository root before testing on a phone. On this build the native suites passed 60 device tests and 19 video tests. The HTTP tests covered malformed headers, a partial body, altered or expired requests, Unicode and replay attempts. The CLI passed 41 input checks. These offline checks cannot exercise a carrier handoff.

1. Use a personal test device and a harmless task. On shared Wi-Fi, verify `ready` and `listening` are true, `busy` is false and USB is unplugged. Record the PID and connection count. Close older controllers. Keep the Mac awake and unlocked.
2. To distinguish a surviving tunnel from a replacement, use `lsof -nP -a -p PID -iTCP -sTCP:ESTABLISHED` on the Mac, substituting the actual PID. Identify the long-lived connection to the paired phone, separate from brief requests to 8421. Keep raw addresses private.
3. On the iPhone, disable Wi-Fi in Settings, leave Tailscale connected and open Calculator. Wait about 15 seconds after 5G or LTE appears. Hold the Action Button and ask for a fresh calculation. Leave the phone unlocked until the result has been checked.
4. Record the receipt, result, event times, input count and frame count. Confirm the same control socket and PID remain. Re-enable Wi-Fi and repeat the connection checks. Do not restart between observations.
5. For a **separate recovery test**, when already in `waiting_for_wifi`, run `python3 Phone/Tests/reconnect.py "$phone"` from the source root, then return the phone to Wi-Fi. This observer checks for a **new** connection in the same process. A recovered original tunnel needs a live read and socket comparison instead. Do not disrupt a working cellular tunnel just to run the observer.

For each new trial, record the build commit, OS versions, network transition, wait, last confirmed stage, outcome, evidence and unknowns. Keep timestamps in UTC. Record Skydive runtime separately from end-to-end elapsed time. Omit dictated personal text, screenshots, IPs, device identifiers, credentials and signed Shortcuts.

## Implementation lessons

- **Keep the authenticated tunnel between tasks.** The original service marked it broken after a missed probe and then skipped checks on broken sessions. It could only try a fresh connection, which failed on cellular. The fix rechecks the retained session before replacement, allows an interrupted link to recover and never retries phone input. Do not remove that distinction when refactoring `DeviceSession.check()` and `PhoneService.tick()`.
- **Expect detection lag.** In this build a three-second timer checks whether a probe is due. Idle thresholds are 28 seconds when connected and five seconds when unavailable. Network changes on the Mac also trigger checks. A phone-only transition may not change the Mac’s route. During viewing the stream handles errors. Preventing App Nap for the listener still allows normal Mac sleep.
- **Preserve frame boundaries and crop padding.** The video assembler already separates pictures. Splitting again can separate parameter sets from slices. The test phone delivered 1216 × 2656 frames for a 1206 × 2622 display. A 32-pixel padding limit rejected 34 extra vertical pixels. The fork allows up to 64 and crops before mapping touches. Test corners, moving video and static screens. Still-frame fallback can hide a broken decoder. Check the logs and frame counts.
- **Protect the active window.** The CLI waits for a frame and verifies focus before delegating. Manual view and agent control are exclusive. Screen sharing starts on demand and can linger briefly after closing. Finish dictation before sharing. A call or active camera can interrupt capture. Do not send taps against a stale picture.
- **Keep input deliberate.** The viewer currently assumes portrait orientation and a US keyboard. The text field accepts up to 500 printable ASCII bytes. Requests allow up to 1,000 characters. The viewer ignores new input at 10 pending actions and ends a session if queued input is three seconds old. Verify text and layout after a transition. Do not assume a tap count proves the intended UI changed.
- **Distinguish timeouts.** A signed message can expire during first-use prompts. The live viewer has a 24-second first-picture deadline. The Skydive child uses a 150-second timeout and title replies. Agent callers should allow four minutes overall. The Action Button receives a short receipt. Terminal callers can also obtain the final JSON.

## Why earlier approaches changed

| Earlier approach | What we learned |
|---|---|
| Apple iPhone Mirroring | Required a locked phone. Device Hub supported simultaneous use on an unlocked phone. We confirmed Calculator interaction, but the normal Xcode route selected local Wi-Fi at home. |
| Standalone iphone-control with browser viewer | USB enrollment alone did not make this phone discoverable after unplugging. Enabling Finder’s **Show this iPhone when on Wi-Fi** and cycling Wi-Fi restored discovery. We canceled **Sync and Replace** to preserve media. Those steps belong to the legacy path. |
| Browser typing | The Maps test paused on a paste prompt. The upstream native text path can accept paste prompts automatically. Tapping the onscreen keyboard completed the Notes draft, slowly. The integrated viewer uses key events and does not expose automatic paste approval. |
| Local HTTP and the first remote prototype | Local HTTP carried plaintext on the LAN. An authenticated request later crossed Tailscale even when Xcode could not control the phone. The native build keeps both paths on Tailscale and removes the need for SSH, a public endpoint, a browser viewer or a running upstream controller. |
| Dedicated clipboard | Three isolated, Mac-initiated write/observe/read trials succeeded on the phone. The stock Copy to Clipboard action did not expose the separate named clipboard we needed. Monitoring ordinary clipboard content would create additional privacy and accidental-trigger risks. |

The browser prototype took 17.3 s for Calculator and 8.0 s for Battery Health. Maps to Notes required two calls, 8.2 s plus 34.3 s, excluding the pause between them. These trials used different builds and tasks. They do not establish a speedup for the integrated viewer.

## Setup, security and teardown

- The preview uses Tailscale’s standalone Mac app at `/Applications/Tailscale.app`, matching same-owner device identities and IPv4 addresses. The Shortcut calls HTTP inside the encrypted VPN. Never expose the port through a public tunnel. A new Tailscale identity or changed address can invalidate the saved configuration.
- Pairing requires Developer Mode and user confirmation. The initial registration window lasts four minutes. TCP 49152 is the default Apple pairing port, separate from the request listener and the negotiated session port. The setup code verifies the device before saving pairing data. The service has no automatic login item.
- We saw four first-use prompts for speech recognition, connecting to the Mac, sending text, and notifications. An allow-once choice may prompt again. Check the destination before granting access. A synced shortcut briefly displayed “No actions” despite an accurate summary. Inspect its actions before replacing it.
- The login Keychain holds pairing information and the request secret. Ad hoc rebuilds can trigger a new access prompt. Use a stable executable path. The generated Shortcut also contains a secret. The local migration reused the existing Shortcut, so protect any earlier copy as well. Never ship the generated Shortcut or private runtime directory.
- The local control socket is available to processes running as the same Mac user. Skydive can see the desktop, and the phone feed can show lock-screen notifications. The prompt asks Skydive to stay in the phone window. The operating system does not enforce that boundary. Keep sign-ins, purchases, sending, security decisions and deletion under human control. Task titles can retain requests and replies even when the bridge log omits them.
- `iphone cancel` closes the active viewer and asks Skydive to stop. `iphone stop` disconnects the service. Neither removes Tailscale, the paired computer, the Shortcut or the Keychain item. Revoke older RoamRun and Xcode pairings separately if retiring them. Record a user’s previous Action Button assignment before changing it.

## Continuous voice investigation

[Three live display tests and caveats](continuous-voice.md#live-comparison-on-december-18) · 2026-12-18. CoreDevice video conflicted with the microphone in both startup orders. Direct screenshots and iOS ScreenCaptureKit each worked with mic input and verified taps. ScreenCaptureKit also continued while switching apps. We removed the temporary diagnostic app and built the [native companion](Live/README.md) for the end-to-end tests below.

## Native voice results

Tested 2026-12-18 on the same Mac and iPhone over Tailscale on Wi-Fi. The Mac companion ran the shared CLI service with the existing Keychain pairing. The signed iOS app imported its own media credential over the paired development channel. We installed Skydive Microphone from the companion, restarted Mac audio and confirmed the bridge selected its UID. The initial synthetic test used an existing Skywire device. We repeated the synthetic two-turn test successfully with our own driver. Skydive’s screen-capture microphone reader appears under Apple’s `replayd` process here, so checking only the Skydive PID would miss it.

| Test | Result |
|---|---|
| First real voice session, 11:39 UTC | 1,042 displayed frames and 1,629 mic buffers above zero, but no actions. Skydive showed “unavailable.” We cannot attribute the failure to a single cause. The companion now checks the Skydive launcher for this error and stops. Dismiss the failed composer before trying again. |
| Counter, 11:45 UTC | From authenticated connection to native Listening in 2.291 s. Two spoken instructions produced three taps in one session. The counter reported 0 → 2 → 1 and the user confirmed it. Mac displayed 544 frames, received 888 mic buffers with signal and restored the MacBook Pro microphone after stop. |
| Action Button, 11:47 UTC | Toggle Skydive Live opened the flow. One action reached Home. The phone reported video error −12903, an invalid VideoToolbox session. The earlier diagnostic app only counted samples. It could not detect a failure to compress frames after backgrounding. |
| Calculator after encoder recovery, 11:52 UTC | Listening after 2.080 s. The Mac viewer showed 83 × 17 = 1,411 in Calculator after going through Home. During the 22 s run, it displayed 460 frames with one JPEG, received 924 of 924 audio buffers with signal and sent ten inputs. We stopped the session from the Mac at 11:53:18 UTC, shortly after the user requested Home again. Do not diagnose that stop as a failure of Home. |
| Follow-up through Home, 11:53 UTC | The user confirmed both “Go Home” and “Open Calculator” worked and ended the call themselves. About 50 s elapsed. The Mac logged 625 frames, one JPEG, 13 inputs and 2,022 mic buffers with signal. The Mac timed out on missing audio at hang-up. We saw no evidence that going Home stopped this call. |

The iOS app now invalidates stale encoder callbacks, recreates HEVC on the next available frame, forces an independent frame and can send rate-limited JPEG frames from the same ScreenCaptureKit stream during recovery. Mobile Dive uses the iOS capture stream throughout a voice session. JPEG and HEVC frames use different decoded dimensions but the same proportional touch mapping. The Mac reports `jpeg_frames` during the call. Synthetic checks cover JPEG orientation, sizing and color, HEVC decode and keyframe recovery, microphone conversion and audio buffering.

We subsequently added a Mac safety check at both touch admission and dispatch. A gap of 650 ms without audio packets or four seconds without a displayed image blocks new actions. Spoken silence still produces audio packets. A missing audio stream for three seconds ends the call. The Mac cannot distinguish every user hang-up from a network interruption, so it reports that audio stopped. We tested these thresholds with a synthetic clock.

After a Mac hang-up, iOS can suspend the background app before it saves a final diagnostic. The phone’s local metadata once still said `live` although media stopped, the Mac restored its input and the listener rearmed. Foregrounding the phone app confirmed idle. Treat diagnostics as sampled observations.

The Mac’s `live_listening` flag indicates a network listener. Verify `voice`, `frames`, `live_signal`, `inputs` and the actual phone UI separately. The app’s Ready screen confirms stored pairing only. If Apple's sharing panel stays visible after approval, tap outside it before speaking. Do not use the older manual viewer during a voice call. No speaker audio feeds back to the iPhone. These runs used the built-in iPhone microphone. Bluetooth switching, cellular voice, a fresh unpaired install and prolonged use still need testing.

### Setup review and manual viewing

On December 18 we reviewed all eight steps on an already paired iPhone and Mac. The phone showed its existing Mac on the pairing step. The Mac dashboard and ⌘I opened the interactive phone viewer, which let us navigate the guide with no voice session or voice packets. Close viewer and ⌘W both returned to the dashboard. Manual mode uses the CoreDevice display service, so close it and let it release the microphone before starting a voice session. The original control pairing stayed in place. A clean first-time pairing was not tested in this pass.

### Mobile Dive rename and TestFlight

Mobile Dive 1.0 (1) is the first iOS build in the new App Store Connect record. The iPhone and Mac display names, setup guide, launcher paths, voice window and Action Button title changed. Keep the iOS bundle identifier, App Intent type, Keychain identifiers, QR scheme and original media key derivation salt stable to preserve pairing. **Skydive** still names the OpenAI app. **Skydive Microphone** and **Skydive Remote** identify the existing audio device and Developer Mode pairing.

We verified the renamed development build on the paired iPhone and the Mac companion in Applications. The Mac reconnected, the device stayed paired, and Skydive read the updated **Toggle Mobile Dive** label from iPhone settings. We did not install the Apple-distributed beta over the development build. Successful TestFlight processing is separate from external review and from App Store release.

Both endpoints now send an opaque eight-byte ping token and measure round-trip time locally. This keeps device uptime off the network. The iOS target includes a required-reason privacy manifest for elapsed-time measurement. The iOS binary relies on the operating system’s TLS implementation and has no bundled VPN library.

Apple processed Mobile Dive 1.0 (1) as a valid iOS build on December 18. We added it to empty internal and external TestFlight groups and verified that Apple received the external beta review submission. Review notes explain that the Mac companion is a separate development build. No public link or tester invitation was issued. A review queue receipt is not approval.

### Wi-Fi-first development build and new controls

On December 18 we installed the updated dark Mac and iPhone development builds over the existing Apple and media pairings. The following results apply to this development build. The earlier one-shot and TestFlight build 1 observations above retain their original scope.

| Check | Evidence | Limit |
|---|---|---|
| Manual iPhone viewer over Tailscale | Six actions worked on the real phone. Open Calculator preserved the existing process. Switcher, Home, Spotlight, typing “Calculator” and Return also worked. | This exercised the interactive Mac viewer. It did not establish that a voice agent would choose the right control for each step. |
| Text replies | A local TLS loopback test delivered an answer and received the matching UUID acknowledgment. | The test covered framing and receipt matching. A live spoken request, notification delivery and a person seeing the answer are separate checks. |
| Wi-Fi discovery after disabling remote access | The earlier Keychain record had no cached local address. The Mac reported `waiting_for_wifi`. Independent Bonjour browsing saw the phone’s Apple service, but the Mobile Dive advertisement was absent. macOS reported pending Local Network access for the Mac app even though TCP 8423 was listening. | At this point direct Wi-Fi voice and a new unpaired installation still needed physical verification. A bound socket alone cannot establish Bonjour reachability. |

**Recovery lesson.** Allow Local Network for Mobile Dive in Mac System Settings and on iPhone. Use **Retry** on the Mac dashboard. The listener now tracks Bonjour registration separately from socket readiness. `nearby_status` describes Apple discovery. A matching announcement is an address hint. Apple PairVerify must still succeed before accepting input. Keep the original pairing intact during troubleshooting.

**Current status semantics.** The local-only path does not require Tailscale. `ready` refers to verified control. `listening` refers to the legacy dictation HTTP endpoint, so false is expected in local-only mode. `live_listening` reports availability of the companion’s media listener. `travel_enabled` describes the stored preference and `travel_ready` describes an active Tailscale control route. The iPhone’s **Check connection** tests authenticated media reachability without sending screen or microphone data. A successful check does not exercise Apple input, the audio driver or Skydive itself.

For the current workflow use the [Mobile Dive guide](Live/README.md), [transport notes](Live/Shared/README.md) and [agent guide](agent.md). The Tailscale-only steps at the top of this file document the earlier dictation workflow.

**Second pass.** After returning to the original Tailscale route, the Mac verified the paired phone and reported control and voice-listener readiness. No new control or media credential was needed. A separate two-endpoint test on one Mac registered a Bonjour service, negotiated TLS with a random media key and validated the connection probe and an answer receipt with no Tailscale addresses. This is independent of Local Network consent for the installed application.

In a separate desktop UI test, Skydive used the real viewer sidebar with a simulator image and input disabled for device operations. It answered “83 times 17” with 1411, submitted once and reported “Received on iPhone”. The local test receiver independently saw exactly one matching answer and returned its UUID receipt. No personal content, microphone or physical phone was used for that test. A native voice request and iOS notification delivery still need a fresh physical check.

The synthetic 60 Hz input test produced 64 decoded HEVC frames from 256 callbacks at 804 × 1748, with independent keyframe recovery. This does not measure phone temperature, battery life or cellular bandwidth.

### Build 3 · preflight and simulator run

Built signed development apps in a separate output tree while the physical iPhone stayed locked. The previous build and its active Tailscale configuration remained in place. Launch Services had also registered an old Skydive Live backup. We archived the backup builds and unregistered only the retired copy. It is unclear whether that affected macOS permission handling. Never infer permission from a socket bind. The installed app still needs physical Wi-Fi verification.

- **Preflight.** Nine loopback states passed. A real DNS-SD local-only registration returned status 0 and the Add flag. Both mixed build 2/build 3 protocol directions passed for a reachability check. Fresh registration now waits for the asynchronous Bonjour result and reports denied or unavailable service with Settings and Retry.
- **Simulator.** The [reproducible test](Live/Tests/Simulator/README.md) passed in a new iOS simulator. A blocked call displayed the open-viewer correction before either simulated permission or picker was requested. Retry reached both TLS channels. Both canned answers received matching receipts. The second arrived with the app in the background. SpringBoard and the notification center both showed the expected message, with one delivered alert. The user could expand and clear the answer and end the simulated session. This uses simulated media, a brief background task and an in-process test peer. It does not establish delivery during a real iOS screen share or over a cellular route.
- **Encoder replay.** On the Mac, seven rendered app screens were replayed with 60 timestamps per second and identical transitions. The prior encoder sent 210 frames at 1206 × 2622 totaling 2,912,766 bytes. The new one sent 105 frames at 804 × 1748 totaling 1,317,475 bytes. This is 54.8% less encoded video for this fixture. Vision found all seven selected labels in both sets of decoded frames. Some tiny status text was misread. These results exclude microphone, transport overhead, screen capture and thermal or battery measurements.
- **Packaging.** Both signed development apps passed structural and signature checks. The microphone signature test accepted the matching signed driver and rejected the ad hoc substitute. No administrator prompt, driver installation or audio restart was needed. Seven release tests use simulated distribution trust results. The public release checks still require the real export, Developer ID signing and notarization.

### Physical Wi-Fi and answer delivery · December 18, 2026

Both devices were updated to build 3. The first attempt used the previously paired Tailscale route. The Mac received 237 video frames and 709 audio buffers with signal. Voice did not reach Listening within 15 seconds. The old message suggested microphone permissions, but the Skydive launcher instead showed an explicit weekly usage pause. The system switch on the iPhone was already on. Continuing a paused Skydive task can resume voice on the Mac independently of Mobile Dive, so finish the old task before starting a new session. Never press Continue automatically.

With the user’s approval, we added the installed Mobile Dive app from Applications in macOS Privacy & Security → Local Network and verified the switch was on. Retry under Setup guide → Away from home brought up Bonjour. The Mac reported `nearby_status: matched` and `wifi_listening: true`. We temporarily disabled the companion’s remote route. This preserved both pairing keys. We saw `ready: true`, `transport: wifi`, `travel_enabled: false`, `remote_listening: false` and `listening: false`. The system Tailscale clients were left running. The iPhone kept its original QR record.

The user approved Continue once. After ending the stalled Mac voice session, the user started a new session from the iPhone over direct Wi-Fi. Authentication to Listening took 2,690 ms. The user requested a multiplication answer through the Answer field, and the Mac saw the matching receipt about 10 seconds after authentication. The user confirmed the answer appeared in Mobile Dive. The phone’s final local diagnostic showed one answer, 21 seconds and idle. No touch input was needed for the reply. The Mac received 294 frames, one of them JPEG, and 894 audio buffers with signal. The real Wi-Fi test confirmed live replies with existing pairings. It did not exercise a brand-new pairing, Wi-Fi control gestures, a live cellular handoff or a background system notification.

We re-enabled the existing remote route without rescanning. The Mac verified Tailscale control again while continuing to advertise Wi-Fi. Build 4 was installed on both devices after this call. Its checks distinguish a visible paused Usage label from a low percentage with no pause. The Mac checks before starting voice and while the session runs. The phone receives a correction rather than the remaining quota. No further Skydive allowance was used for a repeat call. The physical success above was on build 3. The new pause branch is covered by synthetic labels and simulator checks, not a second forced account warning.

### Developer ID distribution · Mobile Dive 1.0 build 4

Apple required the Account Holder for the local certificate request. Xcode’s automatic Developer ID export used the team’s cloud-managed identity successfully. A HAL driver in Contents/Resources produced an executable-in-resources warning. The distribution build moved the driver to Contents/PlugIns, used Bundle.builtInPlugInsURL in the installer, and added a matching fixture to the synthetic installer test. A restrictive build umask also removed executable bits. Use conventional read and execute permissions on the exported Mac package.

Apple accepted the microphone driver separately, then the complete Mac app. Both logs reported no issues. The app’s initial policy rejection identified an unnotarized Developer ID binary. After stapling, both policy checks passed on the newly extracted ZIP and Gatekeeper reported Notarized Developer ID. The installer resolved the embedded driver, and the driver’s independent notarization was verified. The app targets Apple silicon with a universal driver. Fresh hardware installation remains a separate test. The installed development builds, TestFlight and public links were unchanged.

### Build 5 · blue iPhone interface

The smiling orb indicates idle. Only the **Listening** state with the meter means Skydive is listening. The phone uses the existing peak meter and sends no new media to draw the orb. **Try a command** reveals the practice counter. **Sharing screen & mic** opens the paired Mac, latency and stop instructions. The setup guide is still under Settings, with the longer steps behind individual help links.

- On a compact iPhone simulator at accessibility text sizes, drawing outside the scroll area let text overlap the start controls. Clip the scrolling region and keep the controls separately pinned. Exercise both the unpaired and paired states.
- When a simulator notification service was slow, a main-thread sample showed synchronous notification cleanup during paired launch. Serializing notification cleanup and posting off the UI thread let the same simulator render the paired home immediately. This was a simulator finding. Review real background delivery again before a distribution build.
- Both development builds were installed in place. The physical iPhone launched idle. The Mac reported the phone connected, nearby Wi-Fi matched, both listeners available and travel ready. No new live Skydive call, Apple sharing picker or cellular handoff was tested for this visual update.
- The iOS developer build requires the Xcode Metal Toolchain component. The Mac app uses a packaged static rendering of the same shader. For a new signed release verify both artwork resources and repeat notarization. The prior build 4 release artifacts remain independent.

### Build 7 · compact Voice Mode

The orb is now small on the start screen. During a call, look for the orb beside **Voice Mode** and the **Listening** indicator at the bottom left. The light across the lower edge follows the microphone level and can be switched off in Settings. Use the upper-right **+** to open practice, **ⓘ** for sharing details and **×** at the bottom right to end. A received answer takes the center of the screen. Tap it for the complete text.

- The iPhone uses the rendering subset of VoiceGlowKit with its MIT license. It draws the lower display at up to 30 Hz using the existing call meter. No new audio source, permissions, network path or remote dependencies are required.
- On cold simulators the notification service can take longer than the first four seconds allowed in the old UI test. The test waits for the actual permission alert and checks the QA app’s name and notification label before continuing.
- Both development apps were updated in place. The physical phone launched with zero frames and audio packets. The Mac reported a matched local route, remote access available, connected control and an idle call. The preview uses a simulator with synthetic voice levels and replies. No new Skydive conversation or cellular test was run.

### Build 8 · opal orb and Mac label

The paired iPhone now shows **Mobile Dive** at the top, with a computer icon, Mac name and proportional text. Tap **Start Skydive** at the bottom. Setup and ending a session keep their own labels. The existing small header orb, voice glow and practice controls remain in place during a call.

The new Metal shader uses a softly lit volume, with no internal line paths. The same shader generates the app icon and the Mac artwork. Check the appearance at both the approximately 82 pt idle diameter and 19 pt listening diameter. Use the existing renderer under Phone/Live/Design to regenerate the artwork after shader edits.

Installed both development builds in place. The iPhone launched idle. The Mac reported connected control, matched nearby Wi-Fi, and its remote route ready. The motion preview used synthetic microphone levels and replies. No live Skydive call or cellular handoff was attempted.

### Build 9 · cellular media recovery

One Tailscale voice call reached Listening in 2.975 seconds. All 217 accepted audio buffers carried signal, then no usable audio reached the viewer for more than three seconds. The two media connections showed approximately 145 ms round-trip time, retransmission and out-of-order delivery. A previous working call used the same route at around 15 ms. This suggests a link problem but cannot establish where the gap began. The phone diagnostic was unavailable at the time. Silence normally still supplies buffers.

Build 9 supersedes the three-second close behavior for matching versions. Input is gated at admission and dispatch. A stale stream invalidates pending inputs and pauses the call. Both encrypted media streams are replaced inside the existing session, pinned to the original route. Keep the Apple tunnel alive over cellular even if individual probes fail. Do not switch to local discovery mid-call. Resume only after fresh microphone data, a fresh displayed image, an Apple control check and Skydive voice checks. A 15-second limit keeps recovery bounded. If the phone loses the underlying Apple tunnel, Wi-Fi may still be needed.

For help, look for the pause and fresh media timing in the Mac log. During the pause, wait for Listening and inspect the phone before asking again. Requests made during a gap are not replayed. A touch already dispatched when a gap begins may have completed. Tap the idle orb to clear an old error without trying another call.

Verified with paired development builds installed and launched idle, with the Mac reporting connected control via Tailscale and both listeners ready. Loopback tests broke both TLS connections repeatedly, rejected unrelated clients, dropped attempts for five seconds, and verified bounded expiry and deliberate end. Simulated connection refusal sometimes appeared as a TLS error. Reconnect attempts keep the same credentials, while first-pair authentication failures stay terminal. The simulator exercised the pause UI, recovery and orb reset. No paid Skydive call or physical cellular handoff was used for this test.

### Build 10 · idle cellular handoff and control preflight

An earlier failure happened **before** screen and microphone sharing. The Mac's existing Tailscale control link opened at 20:10:49 UTC and became unavailable at 20:14:04 UTC. The VPN peer stayed online, but the iPhone refused a fresh Apple pairing connection on TCP 49152. Returning to Wi-Fi brought up a new verified control tunnel at 20:18:10 UTC without restarting the companion. This is separate from an audio stall in an active call. A reachability check alone does not establish Apple control.

Build 10 requests TCP keepalive after eight seconds idle on the underlying travel socket, retains system retry limits and checks the idle Apple session about every 15 seconds. **Warming up** covers the preflight and connection steps. A reconnect response can trigger another authenticated readiness probe for up to 18 seconds. This happens before the picker. Busy, permission and account failures do not trigger this retry. The status field `waiting_for_control` distinguishes a verified Tailscale peer without an open Apple session.

The development builds were installed together. The Mac opened the Tailscale tunnel at 20:21:58 UTC and the OS reported keepalive enabled on its socket. After the cellular handoff, the phone reported Mac controls and audio ready. The user-initiated call authenticated at 20:24:13 UTC and reached Listening in 3.01 seconds. Both media channels used the remote port. The log counted 183 displayed frames, three control actions and 936 audio buffers with signal. The session ended cleanly. This verifies the retained-tunnel workflow for this trial, not cellular creation of a fresh Apple tunnel. Control actions are counted independently of whether the requested task succeeded.

Two later calls over that retained tunnel hit real media gaps. At 20:26:13 UTC and 20:26:29 UTC, control paused. The Mac logged fresh audio and video after 1,206 ms and 1,244 ms respectively and reported Listening again within the same calls. These durations measure pause to confirmed fresh media. Speech during a gap can be lost. Returning to Listening does not establish that a particular command was heard.

The synthetic startup regression returned two consecutive reconnect responses. The simulator showed Warming up, then issued a single permission request and opened the simulated picker once after the sixth readiness probe. A cold notification-service delay exceeded 25 seconds in the first UI test run. The simulator test now allows up to 65 seconds for the notification permission alert and still checks its app name and contents. The production startup deadline remains 18 seconds.

In the fourth call, the action count was zero at pause and six at clean session end, confirming dispatch resumed after the gap. From 20:22:28 to 20:27:05 UTC, 55 observations of the same Mac process showed the same Apple tunnel socket and a single connection throughout the handoff and four calls. This was a short run on one phone. It does not establish indefinite idle reliability or prove the keepalive alone caused the improvement.

### Build 10 · later failure after idle time on cellular

The same Mac process continued running after the short handoff test. The last live call ended at 20:27:37 UTC. Apple control first failed at 20:37:45, recovered on the retained connection at 20:38:19, and failed again at 20:38:42. At 22:24 the Mac reported one connection overall, `waiting_for_control`, `travel_ready: false`, `remote_listening: true` and idle voice. The phone was on 5G. Two Tailscale probes reached the paired iPhone (25 and 213 ms), but the phone refused new TCP connections to its known Apple pairing endpoint on port 49152 both times. No established Apple tunnel socket remained on the Mac. The error occurred during readiness checks before sharing began.

Keepalive and active-call recovery do not guarantee an always-available cellular cold start. This run does not establish what ended the socket, whether locking the phone contributed, or a fixed idle timeout. Preserve the pairing, leave the companion running and allow automatic recovery. Test a different trusted Wi-Fi with Tailscale before assuming both devices must share a LAN. Recovery on an unrelated network remains unverified.

### Phone-side handshake check · iOS 27.3

On December 18 the Mac opened a second verified Tailscale control session after the iPhone rejoined Wi-Fi. During the next switch to 5G it flagged an interruption at 23:09:15 UTC and recovered at 23:09:17 with the connection count still at two. A new connection from the same Mac was refused over cellular. Dive Check on the phone saw local IPv4 and IPv6 connections close before a valid reply in every trial, including Wi-Fi and two nearby discovery attempts. An identical greeting from the Mac received a valid Apple response once Wi-Fi returned. We removed the temporary app and confirmed the original Mobile Dive build and connection were intact. See the [test matrix](Live/Tests/Cellular/README.md#physical-test-on-ios-273).
