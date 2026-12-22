# How Mobile Dive learned to control an iPhone

**Engineering field notes · December 16–21, 2026 · Through Mobile Dive 1.0 (17)**

[Mobile Dive](https://mobile-dive.web.app/) · [Public beta](https://testflight.apple.com/join/v1aUvTQM) · [Build 17 source][current] · [Mac CLI][cli] · [Dive Browser beta](https://testflight.apple.com/join/hDQN7Bg6)

The decisive test was small. We unplugged the iPhone, turned off Wi-Fi, launched an app from its Home Screen and watched Calculator display **38**. A fixed script had switched apps, entered 35 + 3 and read the answer back. That proved the phone could deliver its own input. It took several more experiments to prove that a voice model could choose the actions, that the session could survive app switches, and that Apple would distribute the resulting app.

**Where we landed.** Mobile Dive runs the client, captures screen and voice, and delivers input on one iPhone. OpenAI runs the model. No companion computer or developer-operated media relay participates in a call. An eligible account and internet access are still required. A previously unprepared iPhone may still need a computer to make Developer Mode available.

**What the evidence covers.** Most hardware trials used one iPhone 18 Pro on iOS 27.3, previously prepared with Xcode 27.3. The Mac ran macOS 27.2.1. Simulator tests used isolated fixtures. Where the owner saw an outcome, it is identified separately from software counters. Recordings, session credentials, private pairing data and device identifiers are excluded.

### Three decisions worth remembering

- **Capture and control can use different systems.** This let us keep the microphone alive while changing how taps reach a native app.
- **A working prototype and a distributable app face different tests.** Dive One performed well on cellular. Dive Flight won because the application could start without an XCTest runner and prepare the phone inside the app.
- **An acknowledgement answers only one question.** The most useful tests measured what the user actually saw, including the final Calculator digits and whether a web page kept moving after the finger lifted.

## Contents

1. [Which product does what](#which-product-does-what)
2. [Getting an answer from the Mac app](#getting-an-answer-from-the-mac-app)
3. [Triggering and driving the phone](#triggering-and-driving-the-phone)
4. [The microphone experiment](#the-microphone-experiment)
5. [Dive Browser and direct voice](#dive-browser-and-direct-voice)
6. [Getting rid of the computer](#getting-rid-of-the-computer)
7. [Installation, restarts and signing](#installation-restarts-and-signing)
8. [The standalone architecture](#the-standalone-architecture)
9. [Cellular startup](#cellular-startup)
10. [Why browsing failed](#why-browsing-failed)
11. [Release history and evidence](#release-history-and-evidence)
12. [Build 18: the moving port](#build-18-the-moving-port)
13. [Build 19: where the time went](#build-19-where-the-time-went)
14. [Build 20: an error isn’t the end](#build-20-an-error-isnt-the-end)
15. [Build 21: two screens](#build-21-two-screens)
16. [Build 23: letting people answer](#build-23-letting-people-answer)
17. [Troubleshooting](#troubleshooting)
18. [What to test next](#what-to-test-next)
19. [Source and evidence index](#source-and-evidence-index)

## Which product does what

| Approach | Where actions happen | Strength | Main cost or limitation |
|---|---|---|---|
| [skydive-mac-cli][cli] | Signed desktop Skydive app on the Mac | Any shell-capable agent can submit a task and receive a structured reply | Needs the desktop app, a usable session and permissions |
| [Original Mobile Dive][legacy] | Mac Skydive operates an iPhone viewer | Preserves the native desktop voice experience and a manual viewer | Mac must be awake and reachable. The Apple control link can fail separately from the media link |
| [Dive Browser](https://testflight.apple.com/join/hDQN7Bg6) | Inside one iPhone browser | Spoken or typed instructions, tabs, forms and browser navigation without whole-phone developer control | Cannot operate other native apps |
| Dive Solo | iPhone app and separate UI automation helper | First real phone-only voice calls, including cellular | Two development apps and an automation session |
| Dive One | One development-signed UI test runner | Fast taps, one icon, no active VPN during calls, direct cellular start | The actual executable failed Apple distribution validation |
| **Dive Flight → Mobile Dive** | iPhone app and its bundled local VPN extension | One TestFlight install, integrated preparation, no desktop process or XCTest runner | Developer Mode, local pairing, VPN contention and cellular startup friction |

The name **Mobile Dive** spans two architectures. Build 11 was the desktop companion. Build 14 introduced the standalone code under the existing app identity. Build 17 reached the public beta. The old development numbers for Solo, One and Flight belong to separate experiments.

## Getting an answer from the Mac app

The first problem was getting an agent into the [Skydive desktop composer](https://help.openai.com/en/articles/20001745-using-skydive-on-your-mac) reliably. Keystrokes sometimes produced the macOS error sound. The first successful typing check produced **91** after the relevant permission was granted. Typing into the wrong window was a real risk.

The CLI checks readiness, opens Skydive through ChatGPT when necessary, targets the intended editor, verifies a small prefix and the full draft, then submits once. A warm composer can receive another task without a focus switch. Hiding, unhiding and reactivating the app on every request added unnecessary disruption. Skydive itself can still switch apps while completing a task.

### Three ways to receive the result

- **Visible reply panel.** A clear destination for Skydive to type into. Useful for literal formatting, with extra window management and visible interaction.
- **Shortcut-opened reply panel.** Kept the destination out of the way until needed. It depended on a temporary shortcut being available.
- **Completed task title.** On a compatible desktop build, the CLI asks for a one-line answer in the completed task’s title. It reads local task metadata in read-only mode. A baseline task ID, exact submitted prompt, completion state, submission identity and unique trailing marker bind the reply to that request.

The last method uses the **Skydive task title**, which is different from the window title or web page title. The marker helps detect truncation or a mismatched result. It cannot verify the facts. The client chooses a supported method before submitting. A missing reply is never a reason to perform the original action a second time.

### Did the short prompt hurt accuracy?

We ran **69 prerelease trials**. The table covers the matched subset of 36 screen-reading trials on 12 synthetic inventory tasks with the composer ready.

| Reply route | Exact replies | Correct individual values | Median CLI time |
|---|---:|---:|---:|
| Short one-line title instruction | 12/12 | 273/273 | 2.79 s |
| Longer title instruction listing every field | 11/12 | 272/273 | 2.61 s |
| Shortcut reply window | 12/12 | 273/273 | 4.47 s |

The short title route saved 1.68 seconds at the median versus the shortcut window. One transcription error in the longer-prompt condition is weak evidence for any accuracy difference. Three additional JSON boards returned all 180 values. A separate size test recovered 6,144 bytes exactly. We did not establish the maximum.

For rows, request a JSON array. For exact line boundaries, request an array of strings and reconstruct the line breaks locally. If literal layout matters more than latency, keep the reply window available.

```sh
npx -y skydive-mac-cli setup
npx -y skydive-mac-cli --check --json
```

The first command sets up the agent skill. The second is a readiness check. The optional `-y` lets npm skip its package installation question. The historical iPhone preview was a separate source build. Do not assume an installed desktop CLI accepts phone subcommands.

[Benchmarks][bench] · [Title matching and limits][titles] · [CLI reference][usage] · [Agent skill][skill] · [REA research toolkit](https://github.com/morluto/rea)

## Triggering and driving the phone

The initial Action Button experiment had **two independent directions**.

```text
iPhone Shortcut ── dictated request ──▶ Mac receiver ──▶ desktop Skydive
iPhone screen   ── remote display ────▶ Mac viewer   ◀── desktop Skydive
iPhone input    ◀── paired controls ─── Mac viewer
```

A notification that the Mac accepted the request only proved the first line. The viewer could still be blank, the control service unavailable or Skydive paused.

| Approach considered | Evidence and decision |
|---|---|
| Apple iPhone Mirroring | Convenient manual viewing. [Apple keeps the physical phone locked](https://support.apple.com/en-us/120421), which conflicts with holding and using it at the same time. |
| Device Hub and paired developer services | Worked with the physical phone unlocked. Finder wireless visibility and cycling Wi-Fi helped discovery after USB enrollment. Running the full Xcode UI for each task became unnecessary. Device preparation remained a separate dependency. |
| Existing control connection as a trigger | We found no dependable phone-originated command channel in the existing viewer session. A separate request path let the phone start a task. |
| SSH, Universal Clipboard and HTTP | SSH required Remote Login. Clipboard handoff had no natural receipt or per-request identity. The Shortcut could send HTTP directly and receive an explicit acknowledgement. |
| ngrok and Tailscale | A public tunnel could expose a receiver, but would address only the request leg. Tailscale gave both devices private reachability and let us test the reverse control path. |
| Siri, keyboard shortcut and Action Button | A deliberate button or Shortcut avoided a new always-listening microphone. We did not demonstrate interception of “Hey Siri.” [App Intents](https://developer.apple.com/documentation/appintents) is the supported integration to investigate. |
| Hosted remote Mac | Could relocate the desktop process. It would still need per-user sessions, device trust, a reliable reverse path and ongoing hosting. We did not validate this as a solution. |

The local prototype initially used plaintext HTTP. The later Shortcut acquired a single-use challenge and signed its request across Tailscale. The Mac verified the peer. First-run prompts covered speech recognition, connecting to the Mac, sending dictated text and notifications. No SSH server was needed. The later voice app offered local Wi-Fi first and kept remote networking optional.

### What the network experiments actually proved

- **Local Wi-Fi.** The Action Button triggered Calculator. In a later run, 14 × 32 used nine inputs and 487 displayed frames in 8.698 seconds of CLI time.
- **Wi-Fi to 5G.** We opened the Apple control session through Tailscale while still on Wi-Fi. After switching networks, the integrated client returned 1,363 for 47 × 29 in 7.427 seconds, with nine inputs and 426 frames. Both upstream helper apps were stopped. The follow-up screen check saw the lock screen, so it did not independently verify the final digits.
- **Fresh start on 5G.** The phone could answer a VPN ping and send a signed task while refusing a new Apple connection. The existing socket sometimes remained usable. Reconnecting indiscriminately could destroy the only working path.
- **Phone-side handshake.** Dive Check saw local IPv4 and IPv6 sockets open and close before a valid reply, including on Wi-Fi. Nearby discovery did not fix that. The same greeting from the Mac worked when Wi-Fi returned. This ruled out the simple direct-connection idea on this device.
- **Endurance.** In a 415-second cellular window, all 203 periodic observations showed the same three sockets. All 37 scheduled fast probes succeeded, with a 106 ms median. An idle spare also answered after 174 seconds without a probe. The three sessions shared one radio and VPN, so the test could not isolate heartbeat benefits. A different session first failed 10 minutes 8 seconds after its last call. We never established a fixed timeout or proved that locking caused the loss.

The strongest operational rule was **preserve a working connection while checking its replacement**. There was even a case where activation reported failure but the requested app was already visible. Verify the outcome before repeating a command.

[Original field notes][oldnotes] · [Transport design][oldtransport] · [RoamRun](https://github.com/mh-mobile/RoamRun) · [iphone-control](https://github.com/Derrors/iphone-control) · [Tailscale documentation](https://tailscale.com/kb)

## The microphone experiment

A continuous call needs an uninterrupted microphone, usable screen frames and an input path. We tested those independently in a temporary Voice Lab app.

| Screen source | What happened on the phone | Decision |
|---|---|---|
| CoreDevice live video | With the microphone active first, both normal and video-only startup failed. With the viewer active first, 268 consecutive mic buffers were below threshold. | Keep for manual viewing or dictation after mic release. |
| Direct CoreDevice screenshots | Four taps landed while the mic stayed live. Twelve repeat PNG reads had a 268 ms median fetch plus decode. Short bursts achieved 1.9–2.5 images/s including cold input. | Viable slower fallback. Content complexity affects bandwidth. |
| iOS ScreenCaptureKit | In about 58 seconds we counted 2,218 screen callbacks at 1206 × 2622, signal in all 2,514 microphone buffers and two successful taps. Capture continued through Calculator and back. | Use user-approved iOS capture for voice. Keep the input mechanism separate. |

The lab counted samples locally. A callback does not establish that a frame was encoded, delivered or interpreted, and a nonzero mic buffer does not prove intelligible speech.

### Making the Mac companion usable

The iPhone sent its display and voice to a dedicated Mac window. The companion supplied a virtual microphone to desktop Skydive. We started with an existing Skywire device and bundled our own driver to avoid a separate installation. During a call, other applications using the Mac’s default microphone could hear phone audio. Normal shutdown restored the previous input when possible.

- **The first call looked healthy but did nothing.** We displayed 1,042 frames and counted 1,629 mic buffers with signal while Skydive showed “unavailable.” Another failed start blamed microphone permissions when the desktop app had paused for a weekly allowance decision. We separated launcher state, mic signal, media delivery and control readiness.
- **The counter test proved continuity.** Two spoken instructions moved a test counter from 0 to 2 to 1. Listening started 2.291 seconds after authentication.
- **Home exposed an encoder failure.** VideoToolbox returned −12903 while the app moved into the background. Discarding stale callbacks, recreating the encoder, forcing a fresh independent frame and temporarily using JPEG restored the picture. The next test showed 83 × 17 = 1,411. A further call survived Home and a second instruction.
- **Answers needed a return path.** A dedicated Answer field and explicit send action gave us a receipt. A direct Wi-Fi run reached Listening in 2.690 seconds and the owner saw the answer on the phone. Scraping arbitrary text from the desktop would have made it harder to distinguish answers from page content.
- **Interrupted media should suspend control.** On a retained tunnel, two real interruptions recovered in 1.206 and 1.244 seconds. A user who stopped speaking still produced audio packets. Missing packets meant something different from silence.

[Voice Lab measurements][voice] · [Mac audio driver][audio] · [Apple’s iOS capture APIs](https://developer.apple.com/documentation/screencapturekit/capturing-screen-content-on-ios) · [Device Hub discussion](https://developer.apple.com/forums/thread/837948)

## Dive Browser and direct voice

Dive Browser answered a narrower question. Could we use Skydive’s model from an iPhone if we owned the surface it was acting on? **Yes.** In an early live test the owner asked it to add sunscreen and check off a camera on a packing list. Both changes appeared. A later test opened Wikipedia in a new tab, closed it and returned to the prior tab.

The important reference was [JuanQuenga/skydive-ios][juan]. The integration connects directly to OpenAI using an eligible ChatGPT account and WebRTC. The client supplies visual context, audio and a set of executable actions. A model instruction still needs a local implementation for click, text, scroll or navigation. A network connection by itself grants no input capability.

**Account boundary.** The experimental client uses a sign-in flow associated with Codex. Safari may identify the request that way. Successful use of an account and an existing allowance does not establish a supported third-party Skydive API or authorization for an independent product. We did not verify a client-specific grant. The flow, eligibility and limits can change. [Desktop product documentation](https://help.openai.com/en/articles/20001745-using-skydive-on-your-mac) and [the independent client code][account] describe different contexts.

### Browser findings

| Problem | What we learned |
|---|---|
| Control the whole browser | Include browser chrome, tabs and the page in the shared representation. Native operations handle the address bar and tab lifecycle. WebKit handles the document. Keep the instruction composer and account sheet outside the shared web surface. |
| Search field appears tapped but typing fails | A label in a composite editor can receive the click without focusing the actual input. Preserve editor identity briefly across the image refresh, scoped to the tab, document and view. |
| Marketplace location autocomplete | Emitting change while typing could close suggestions. Selecting an option needed a complete press sequence. Return could submit the form before the selection was committed. Verify the selected city and exactly one Apply. |
| Reaction-time and custom controls | Some controls activate on press-down. Sending a second click can hit the replacement control. Use one coherent pointer sequence, check for replacement and increase sampling briefly after a time-sensitive press. No claim of a verified score on the live site. |
| Center search, keyboard and visual jumping | Home and the address bar use the same editor. Scripted editing avoids summoning the software keyboard. Home and web content use the same 90% default zoom so the layout stays stable during navigation. |
| Search privacy | A plausible URL with a port and spaces, or malformed credentials, must be parsed locally or refused. Falling back to a search provider could disclose private text. |
| Follow the cursor | A compact pointer, brief contact animation and no line during scrolling made the target easier to follow. The prompt inspector shows the outgoing instructions and frame dimensions. |

The Marketplace fixture exercised WebKit through the same command receiver and browser operations. It searched for a desk, typed NY, selected New York, NY, and applied the change. **Three of 13 cases passed before the fixes and 13 of 13 afterward.** The tests used a local facsimile. We did not verify the live authenticated Facebook page or change a real account.

### Typing to a voice session

We had verified computer commands and acknowledgements on the data channel. We had no verified user-text event for that session. Dive Browser therefore synthesizes the typed instruction with an iOS voice and temporarily substitutes that audio into the active WebRTC microphone track. It does not play the speech aloud or turn the text directly into an app command. The original microphone resumes afterward.

Submission is bound to the current foreground session and tab. Pause, Stop and interruptions cancel pending speech. The limit was 280 characters and 35 seconds. **Sent as voice** confirms local audio delivery. Spelling, punctuation and the model’s interpretation can still differ. The isolated build passed 79 offline cases, four UI cases and one separate peer test. This evidence does not establish live service recognition of every typed request.

Browser-specific features such as a two-second countdown for flagged actions, optional explicit approval, recently closed tabs and typed instructions belong to Dive Browser. The standalone phone controller has a different interaction model. Browser build 11 also introduced a replayable local practice demonstration so guests could try the browser before account access.

## Getting rid of the computer

### Alternatives we tried or ruled out

| Candidate | What we established |
|---|---|
| [FaceTime remote control](https://support.apple.com/guide/iphone/iph5d70f34a3/ios) | Apple provides a consent flow between supported participants. We had one physical iPhone and one Mac. The iPad simulator lacked the relevant services. No two-device call or reusable public self-control interface was demonstrated. |
| Virtual mouse and keyboard | The same minimal CoreHID sample compiled for macOS and failed at the import on the tested iOS targets. We stopped the Mac Bluetooth experiment before advertising or pairing. Self-pairing on iPhone remains unproven. An extra hardware accessory did not meet the installation goal. |
| [CellUse](https://github.com/Raynan00/cell-use) | Its 33 upstream tests passed on the simulator and on macOS. The library and tunnel compiled as unsigned iOS archives. Paired hardware input needed a separate test. |
| [iCTRL](https://github.com/OpenMinis/iCTRL) | Showed the appeal of an independently launched runner, reusable agent API and on-device preparation. The extra management and signing steps were poor fits for a general consumer install. |
| [Stardive](https://github.com/DanielOu1208/stardive) | Useful precedent for streaming actions, batching and local commands. Its provider and runner design differed from our goal of using the existing Skydive experience. We did not compare latency head-to-head. |

### The physical proof

The first simulator successfully drove Settings twice. The physical phone behaved differently. During Mirroring, an automation call could report success while Calculator retained its old value. One launch stalled with error 10300. Calculator also exposed digits as keys, which invalidated an earlier button-only lookup.

With Mirroring disconnected and the phone unlocked, a USB-launched run verified **85 + 3 = 88**. The owner then unplugged USB, disabled Wi-Fi and launched the runner on the phone. It typed into a local test screen, switched to Calculator and verified **35 + 3 = 38** in 14.665 seconds. Twelve periodic samples showed no Mac route during the test. Those samples corroborate the result but are not a packet trace.

That fixed script proved local input. Solo then proved that an actual voice session could choose the actions.

### Solo, the helper and One

| Milestone | Device result | What changed |
|---|---|---|
| Solo 3 | On cellular with USB unplugged, 83 × 17 produced 1,411 and “Now add 9” produced 1,420 in the same call. | The iPhone hosted the media client and a separate UI automation helper. |
| Solo 4 | 47 × 29 produced 1,363, then Clock opened and Calculator returned. | Removed the five-app picker. The earlier limit was our implementation. |
| Solo 7 | A single entry point started the helper and returned to Solo for the local test. | Two installed apps could feel like one launch. |
| Solo 8 | After an unplugged reboot on cellular, Calculator showed 38 before any VPN recovery attempt. | The image was still available. This run proved persistence on that restart. |
| Dive One 9 | One icon tap, USB unplugged and Wi-Fi off. The owner saw 1,363 then 1,373. Twelve accepted actions, 64 submitted frames, 21 seconds. | SwiftUI, capture, WebRTC and input lived inside one test runner. |

Three implementation details mattered.

1. **Keep the media moving during app changes.** A check at 300 ms after Home sometimes still saw the outgoing app. One trace settled at 606 ms. The fix separated ongoing video from the right to execute a gesture. A stale command for the previous app must expire even across an A → B → A transition.
2. **Use one audio clock.** An extra 10 ms wait reduced the first sender to roughly 22,000 samples/s instead of 48,000. Capture already supplied the timing. A bounded queue and single pacing source restored the feed. A local peer test detected 146 voiced packets of 10 ms each, then silence after mute.
3. **Keep evidence of the result.** An accepted request, a synthesized touch, a UI event and a changed app state are four different observations. Test each boundary separately.

### Where the tap time went

These are local measurements on one device. They exclude speech recognition, model inference, network travel and time between model commands.

| Experiment | Median | Interpretation |
|---|---:|---|
| Original Calculator path | 888.5 ms | Six keypresses |
| Revised cross-app path | 418 ms | Twelve events across two trials |
| Direct Calculator activation | 128.5 ms | 69.3% lower than the 418 ms path |
| Direct SwiftUI button | 72 ms | Eligible semantic control |
| Web button | 367.5 → 106 ms | Direct activation worked on the fixture |
| Web link | 373 → 131.5 ms | Link handled as a specific target |
| Custom web element with button role | 111 ms | Accessibility semantics mattered |
| Native touch-only pad | 354.5 ms | Needed real coordinate events |
| Dive One 9 live run | 122 ms | Local tap request to acknowledgement |

The earlier Calculator profile spent a median 261 ms in touch synthesis, 57.1 ms checking alerts and 51.1 ms acquiring an app snapshot. Walking the resulting tree cost about 0.1 ms. Asynchronous touch completion still took 260.7 ms. Overlapping reads saved only about 3 ms in the later tests.

We gained the most by choosing a different action for controls that supported it. A direct press can activate a button, but a drawing canvas, custom region or off-center touch needs coordinate input. The web fixture checked pointer, mouse, touch and click events. These measurements belong to the runner experiments. They are not general performance promises for the shipping VPN approach.

## Installation, restarts and signing

Four questions caused repeated confusion.

| Question | Finding |
|---|---|
| Can the phone work without a Mac during a call? | Yes on the prepared test phone, including unplugged cellular sessions. |
| Can an existing installation survive a reboot? | The Solo helper did in one real reboot test. We did not establish persistence across arbitrary OS updates. |
| Can the phone restore missing developer support? | Yes on the previously prepared phone, with owner approval and Wi-Fi. |
| Can a completely untouched phone go from TestFlight to full control without ever seeing a Mac? | Still unverified. TestFlight installation and developer service readiness are separate. |

**Developer Disk Image (DDI)** is Apple’s support software for developer services. A release signature lets the app be installed. A developer pairing establishes trust with the phone. The DDI supplies services the app needs. Restoring one of these does not renew or replace the others.

### Why sideloading lost

We investigated [siboot](https://github.com/FrizzleM/siboot), [SideStore](https://github.com/SideStore/SideStore), [StikDebug’s pairing flow](https://github.com/StikDebug/StikDebug/blob/main/PAIRING.md) and the iCTRL installation model. A local packaging test in a-Shell mini found that siboot 2.4.0 missed the parent test bundle when processing nested WebRTC code. Two stock packaging passes failed the resource consistency check. A candidate correction passed the offline Mac and phone fixtures.

The test used a disposable identity. We did not submit a personal Apple Account to siboot, revoke certificates or demonstrate real renewal after expiry. A separate Apple-signed USB update preserved a local preference. That did not prove a third-party re-sign would retain the login. The extra account, VPN, trust and refresh steps made this a poor default.

### Why Dive One could not ship as built

The ordinary Xcode archive contained an empty host called Test Target. The complete user experience lived in the app created by **build-for-testing**. We packaged that actual runner as Mobile Dive 1.0 (12) and verified its distribution signature. Apple’s automated validation then reported five issues.

| Finding | Consequence |
|---|---|
| Debug symbols inside the plug-in | Packaging problem |
| WebRTC framework nested under the test bundle | Packaging problem |
| Invalid `continuous` background mode | Configuration problem |
| Unsupported executable inside `DiveTap.xctest` | The executable contained the actual UI and controller |
| Non-public `BKSProcessAssertion` reference in the runner | The runner depended on a private class |

This was **automated validation before beta review**. No human reviewer evaluated Dive One. Removing its test bundle would have removed the application we wanted to test. That is why we moved to Flight despite One’s better cellular behavior.

### The automatic preparation trial

- **First removal, Flight 7.** We confirmed the image was missing and disconnected USB. A stale pairing needed repair. The app downloaded and verified the files, obtained Apple’s response and requested installation. The initial reply did not confirm success. A manual recheck found the image and the tap test passed.
- **Second removal, Flight 8.** The owner stayed unplugged on Wi-Fi. Pairing survived. At 4.207 s the response was still inconclusive. Flight reopened the connection, saw the image at 7.873 s and verified control at 8.208 s. The owner confirmed a real touch. No manual retry was necessary.

The fix was a **new read of the resulting state**. Reissuing an installation merely because the reply arrived late could have duplicated a write. The shipping guide offers preparation only on a confirmed absence. It keeps the progress view simple, exposes provenance in Setup details and provides direct pairing repair.

[Preparation code][assets] · [Pinned community mirror](https://github.com/doronz88/DeveloperDiskImage/tree/03e4af735b4aed4139404f1ca3ad708033abca5a) · [Apple Developer Mode](https://developer.apple.com/documentation/xcode/enabling-developer-mode-on-a-device) · [Signing capabilities](https://developer.apple.com/help/account/reference/supported-capabilities-ios/)

## The standalone architecture

The key design choice was to let **three different systems** do three jobs. Apple’s capture picker supplies the picture and voice. Skydive interprets them and proposes actions. The paired developer services on the same iPhone deliver input.

```text
                       iPhone                                  OpenAI
      ┌───────────────────────────────────────────┐
      │ Owner starts sharing                      │
      │ ScreenCaptureKit → screen + microphone ───┼── WebRTC ──▶ Skydive
      │                                           │                │
      │ Answer card and optional notification ◀───┼── answer ──────┤
      │ Command decoder and session checks    ◀───┼── actions ─────┘
      │          │                                │
      │          ▼                                │
      │ Local VPN → paired iOS developer services │
      │          │                                │
      │          ▼                                │
      │ Foreground app changes → next frame       │
      └───────────────────────────────────────────┘
```

The local VPN makes a narrowly scoped connection to this same phone. It does not carry the WebRTC call through a company server. Starting it can displace another VPN. The full screen and microphone still leave the device for OpenAI. Local pairing and session material use the Keychain. No separate Skydive API key is entered in the app.

**Setting up the standalone app.** On build 17, start on trusted Wi-Fi, approve local pairing in Developer Mode, return to the app and approve the temporary VPN. If developer support is missing, Setup details explains the 20.5 MB download and Apple’s device-specific authorization. Use Test one tap before connecting ChatGPT. The older Mac QR code and previously installed desktop audio driver are unnecessary for this path. [Setup walkthrough](https://mobile-dive.web.app/#setup)

**First proof.** Flight 1 sent a tap and UIKit saw it, but the app decoded the native reply incorrectly. Flight 2 required both a successful response and the actual touch event. Flight 3 then completed a real 15-second Wi-Fi call while unplugged. The owner saw 1,363, switched to Clock and returned to Calculator. The app recorded seven taps and three navigation actions with no rejected input. The median local tap time was 248 ms.

**Frame and action handling.** The client limits portrait rendering to roughly 12 frames/s and a maximum height of 1,536 pixels, then avoids sending redundant frames continuously. Display updates, submitted frames, received frames and model turns are distinct quantities. Actions map to a bounded vocabulary. The app resolves explicit app display names locally, normalizes coordinates against the shared frame and associates actions with a session and screen revision. A failed step gets a failed receipt. The client does not invent approval or replay an uncertain tap.

**Privacy tradeoff.** Build 17 does not scan words on the screen to decide which buttons or apps are acceptable. The model can still make mistakes. Private information and notification previews may be visible to the model. Stay present, hide previews and stop sharing before sensitive tasks. Use the sharing indicator or return to Mobile Dive to end a session. Stopping input during recovery does not stop media sharing.

[Capture][capture] · [WebRTC session and app prompt][session] · [Action decoder][decoder] · [Input driver][driver] · [VPN route][route] · [Privacy notice](https://mobile-dive.web.app/privacy)

## Cellular startup

Dive One’s runner executed local test actions without opening a new network connection for each call. Flight needs a fresh connection to the iPhone’s developer services. This explains why having enough internet bandwidth for voice still left the app unable to start.

We suspected that the VPN was starting and stopping too quickly. A diagnostic build held the same extension instance open for 36.6 seconds and measured the following.

| Time after VPN became ready | Network | Result | Response time |
|---:|---|---|---:|
| 4.8 s | Cellular | Refused | 7 ms |
| 8.8 s | Cellular | Refused | 4 ms |
| 14.7 s | Cellular | Refused | 4 ms |
| 22.7 s | Cellular | Refused | 5 ms |
| 36.2 s | Wi-Fi joined, cellular still enabled | Connected | 140 ms |

The same route worked after the network changed. Waiting longer on cellular alone did not help. The extension saw a reset on the control flow, with no local filter rejection. This narrows the failure to connection establishment. It does not identify which iOS component made the decision.

### The sequence that worked on the test phone

1. Complete setup on Wi-Fi. For a later cellular call, begin with Cellular Data **on**.
2. Start Mobile Dive. Only if prompted, briefly turn Cellular Data off, then dismiss Control Center so the app can check the connection.
3. Turn data back on when prompted and wait for service. Keep the same session open. Always restore data even if the attempt fails.
4. Start sharing with the microphone enabled. Avoid this experiment when a brief data interruption would be disruptive.

Two successful local openings after the toggle took 129 and 164 ms. In the second live call the owner saw **63 × 19 = 1,197**, then **1,205** after adding eight. The 33-second session recorded 19 taps, one navigation, 106 frames and no rejected inputs. Turning data off *before* opening the app had failed. Automatic toggling through a Shortcut was considered and deliberately left out.

## Why browsing failed

The repeated Apple.com failure was a useful case study because three different problems looked like one bug.

### 1. A page label ended the call

The development app stopped after five seconds, 36 frames, one navigation and zero completed taps. It reported `visible-protection`. A local page with “Buy” reproduced a rule that rejected Return anywhere on the page and blocked a swipe whose endpoint crossed the label. Substituting “Learn more” let the same gestures through. We did not record the private screen, so the exact element in the original failure is unknown.

Build 15 removed the local text and app classification rules. It kept owner consent, foreground identity, valid input formats, command deduplication and stale-view handling. A provider refusal or a failed step could leave the call open. The following run showed an answer explaining failed touches instead of a generic interruption. That exposed the next failure.

### 2. Valid taps never reached the driver

In the next 20-second run, 88 frames were submitted. Two actions succeeded, but there were zero completed taps and zero counted delivery rejections. The counter sat too far downstream. The decoder discarded the top 5.8% and bottom 4% of the screen, plus narrow side strips. Browser controls can live there.

An offline regression put taps at y = 71 and y = 1,240 in a 1,280-pixel frame. Build 15 failed. Build 16 accepted both and continued to reject coordinates outside the actual frame. The owner then confirmed that Skydive opened the product page. This proves a real edge-coordinate defect and a successful follow-up. It does not establish that every missed tap had that cause.

### 3. The scroll kept going after release

The driver moved at constant velocity and lifted immediately. WebKit interpreted the release as a flick. A temporary WebKit page on the physical phone recorded the position at release and 840 ms later.

| Experiment | Result |
|---|---|
| Original linear swipe | All five trials were still decelerating. The extra distance ranged from 112 to 714 points. |
| Earlier deceleration and 105 ms hold | Smaller scrolls stopped. A large downward scroll still moved 164 points after release. |
| Repeated identical endpoint reports | Large scrolls still overshot. Time spent holding the same coordinate was insufficient. |
| Six tiny final movements, 32 ms apart, then a 50 ms hold | Across two sets of five vertical swipes, all ten stopped with zero additional whole points measured. |

The target distance was not exact. A 559-point requested motion moved the page 492 points in one final test. **The improvement was stopping where the gesture ended.** Browser chrome, page snapping and content changes can still alter the final position. Horizontal paging retained its earlier behavior. The client also waits for vertical motion to settle before resuming frame delivery. Voice remains live.

[Gesture implementation][gesture] · [Command regression fixture][fixture] · [Build 16 source change][build16]

### The remaining control interruptions

A later session stopped at 38 seconds after the app went three seconds without verifying the foreground process. The system treated lost input context as a reason to end voice. We separated media readiness from input readiness.

| Live run on the development phone | Evidence | Interpretation |
|---|---|---|
| Build 16 | 74 seconds, 391 frames, 27 accepted actions, 14 taps, 8 delivery rejections, 3 recovery episodes | The session survived, but every recovery generated distracting notifications. |
| Build 17 | 105 seconds, 363 frames, 52 accepted actions, 20 taps, 5 delivery rejections, 0 full recovery episodes | The session reached a normal stop. Some foreground checks still failed. |

The build 17 counters recorded **22 foreground lookup failures, 2 channel failures and 3 timeouts**. Those 27 reads are not 27 failed gestures. One additional click decoded out of order before delivery. A separate local WebKit run completed all 168 foreground lookups, with a maximum of 245 ms. We do not know why the live session was harder.

The final run’s median local tap time was **426 ms**. The workload differed from Calculator, and earlier runs did not use the same implementation. We cannot claim Mac-like speed or a consistent latency improvement across apps.

**Build 17 behavior**

- Check the foreground process immediately before dispatch. Avoid walking the whole page tree and repeating the same lookup after every successful tap.
- Retry a failed read once if the original deadline permits. A different foreground process invalidates the command. Never retry a touch that may already have landed.
- After 2.4 seconds without a valid foreground read, pause input and try to reopen the read channel. On repeated failures, attempt a new driver on the existing authorized tunnel. Rebind the view before resuming.
- Keep recovery silent. A sustained outage can produce one notice after 20 seconds per session. Answers are coalesced so a stream of partial text does not generate a stream of alerts. Explicit review requests and terminal errors remain distinct.
- Keep the ten-minute session limit, phone lock handling, explicit hangup and genuine media failure behavior. The route has a separate limit that includes startup and teardown. Build 27 replaced both.

A simulated 12-second outage exercised two read-channel resets, driver replacement, fresh-view invalidation and silent recovery. The 105-second live run never entered that full replacement sequence. A prolonged physical outage remains a separate acceptance test.

[Supervisor][live] · [Retry schedule][recovery] · [Notification policy][notices] · [Recovery test][recoverytest] · [Build 17 change][build17]

## Release history and evidence

| Product or build | Result |
|---|---|
| Desktop CLI 1.1.0 | Published as an npm package with a matching executable and agent skill. The historical experimental iPhone branch added a separate set of commands. |
| Original Mobile Dive | Distributed the iPhone companion and a notarized Apple silicon Mac app. A DMG addressed installation presentation after a browser blocked the ZIP. Chrome download reputation and Apple notarization were separate concerns. Sparkle handled desktop updates. |
| Dive Browser 1.0 (11) | Separate TestFlight listing. Its local release receipt recorded approved public beta status and a guest-first onboarding flow. |
| Mobile Dive 1.0 (12), Dive One attempt | Passed local signing, failed automated validation. No beta review. |
| 1.0 (12), Flight attempt | Passed initial validation, then failed processing with 90683. The linked WebRTC library referenced camera APIs. |
| 1.0 (13) | Added an accurate camera purpose string. The client uses screen capture and mic and does not request camera access. Processing succeeded. This was an upload-only experiment. |
| 1.0 (14) | Mobile Dive branding and standalone setup replaced the companion under its existing identifier. GitHub and the Firebase site moved to the iPhone-first architecture. |
| 1.0 (15–16) | Removed label-driven hangups, fixed edge coordinates and scroll drift, added local answers and recovery. Apple processed the builds. Public review was blocked at the time by missing export compliance. |
| **1.0 (17)** | Same marketing version. GitHub checks passed. The saved Apple receipt shows **VALID**, **APPROVED** and **IN_BETA_TESTING** for the external group. |

Build 17’s developer-signed installation was exercised on the phone. Its distribution-signed export contained the app and one packet-tunnel extension. Apple accepted the public beta submission. **We did not record an end-to-end call from a clean TestFlight install.**

### Signing, review and ownership

- The publishing team needs appropriate signing capabilities for both the app and its extension. A tester accepting a TestFlight invitation does not need a personal paid developer membership. Building this target yourself is a different workflow. [Apple membership comparison](https://developer.apple.com/support/compare-memberships/) · [TestFlight overview][testflight]
- Build 17 used standard third-party encryption and had no configured App Store territories. The release operator authorized answering Apple’s questions. Apple declined creation of a separate encryption document for that combination. The build was then marked `usesNonExemptEncryption=false` and became eligible for submission. This is a historical account of one build. Reassess algorithms, distribution territories and documentation for future submissions. [Apple export documentation][export]
- Review approval does not guarantee compatibility with future iOS versions, App Store approval, permission to redistribute Apple developer files or official support from OpenAI. Review [Apple’s packet tunnel guidance][tunnel], [software requirements](https://developer.apple.com/app-store/review/guidelines/#software-requirements) and applicable service terms before a wider rollout.
- The public website now offers one iPhone path. The old download route leads to setup. The legacy signed update feed remains for existing desktop installs. Hosting updates were kept separate from Firestore and previous waitlist records.

[Mac release history][oldrelease] · [Standalone migration][migration] · [Build 17 CI](https://github.com/PallavAg/mobile-dive/actions/runs/50816334338) · [Build and release instructions][dev]

## Build 18: the moving port

Testers on build 17 saw “Couldn’t open iPhone controls” after pairing had succeeded. The message hid the cause, so we compared notes with other on-device projects.

| Source | What it adds |
|---|---|
| [Henge #67](https://github.com/Leviidev/Henge/issues/67) and [Playport #55](https://github.com/playportdev/playport/issues/55) | The pairing service was on 61560 and 54833. Port 49152 was closed or timed out |
| [Henge #130](https://github.com/Leviidev/Henge/pull/130) | Bonjour also lists other phones. Taking the first answer picks the wrong port |
| [SideInstaller notes](https://github.com/FrizzleM/SideInstaller/blob/main/NOTES.md) | iOS hands out ports in order from 49152. Another listener can hold it, accept the connection and never answer |
| [Pinky notes](https://github.com/DIYgod/pinky/blob/main/docs/notes/iphone-app.md) | The record on `lo0` is this phone’s own. Only one accessibility client is served at a time |
| [RoamRun #150](https://github.com/mh-mobile/RoamRun/issues/150) and [StikDebug](https://github.com/StikDebug/StikDebug) | Connections open on Wi-Fi and in Airplane Mode, and are refused on cellular alone |
| [Poki proxy modules](https://github.com/JosssphZhou/poki/tree/main/deploy/proxy-modules) | Existing VPN apps can return 10.7.0.1 to the phone |

On our own Wi-Fi, one iPhone advertised 49152 and another 58104. The development phone happened to use the port we had hard-coded, which is why every earlier test passed.

Build 18 finds the port, names the step that fails and gives each failure a code. The measurements are in [Checks](Checks.md), and the fixes for each code are in [Troubleshooting](Troubleshooting.md).

## Build 19: where the time went

Build 17’s median tap took 426 ms in a live run, and we couldn’t say why. Timing each part on the phone showed four causes.

1. **The check in front of every action.** Asking which app is in front takes 2–10 ms on a simple screen. On a web page with 900 paragraphs it took up to 0.95 s, timed out, and the action was refused after 1.5 s. This also fits the unexplained lookup failures in builds 16 and 17. The check now runs beside input.
2. **Waits that were longer than iOS needs.** A tap held for 0 ms still counted, and so did one held for 50. Text with no pause between keys was exact. We kept a margin: a 20 ms hold and 8 ms per key. A scroll with four 16 ms final steps and a 50 ms rest stops as cleanly as the older, slower one.
3. **Work done at the moment it was needed.** Reading the app list took 0.67–1.35 s for every new app name. Opening the touch channel added about 200 ms to the first tap. Both now happen while you choose what to share.
4. **Video that started slowly.** WebRTC begins at 0.3 Mbps and the encoder can drop a new screen. The next copy came 0.95 s later. A higher starting rate and three quick repeats removed the long gaps.

Two traps are worth knowing. Text sent right after tapping a web field loses its first letter, so typing waits until 0.2 s after a tap. A switch to a screen that was already still, such as Home on the Home Screen, blocked all input until something moved. That bug existed before and is fixed.

The numbers and their limits are in [Checks](Checks.md).

## Build 20: an error isn’t the end

A build 18 call played a tapping game for 144 seconds, then stopped with “Check your plan and usage.” The plan was fine. The app ended the call on any error from Skydive and showed a guess instead of the error’s name.

[Mobilerun Portal](https://github.com/droidrun/mobilerun-portal/commit/43482c36947cb226ddf73cde093846dfedabcd8b) had met the same thing on Android. Its notes list three errors seen in live sessions: too many commands without results during a long run of taps, result messages sent too close together, and one message with 46 results. Skydive carried on after each. It closes a session itself when it is over.

Build 20 keeps the call open, reports results as a long batch runs and records the error’s short name. Which error ended the original call is unknown, because build 18 didn’t keep it. The rules are in [Architecture](Architecture.md) and the tests in [Checks](Checks.md).

## Build 21: two screens

Three testers on iPhone Duo couldn’t start a call. The app told them to turn the phone upright while it was closed and upright. It accepted only a tall screen, and iOS describes the shared content on that phone as wider than tall.

Removing the check would not have been enough. The phone has a touch panel per screen, and a panel keeps its own frame when the picture turns. [pinky](https://github.com/DIYgod/pinky/pull/147) and [pymobiledevice3](https://github.com/doronz88/pymobiledevice3/pull/2188) had measured both on real phones, so build 21 follows their rules and tests against their points.

We found no public account of the frames ScreenCaptureKit delivers on this phone, had none to test on, and Apple’s simulator can’t share its screen. The app therefore compares shapes to find the lit screen, and the report includes the sizes iOS gave. The first tester report will confirm this or show what to change.

## Build 23: letting people answer

A tester wrote that every question ended the call. It did, and the app was the cause. Skydive’s question arrived as a notification, tapping it opened Mobile Dive, and opening Mobile Dive during a call ended it. That rule dated from when the app had nothing to show during a call. Requests for permission were worse: the app answered no to all of them, so Skydive asked again or gave up.

Build 23 keeps the call open and lets the owner answer by voice, from the notification or in the app. Permission needs a tap on Allow, and nothing runs while the question waits. The instructions ask Skydive to choose sensible options and to save questions for steps that cost money, reach other people or lose something.

Another tester could tap with the controls but not finish setup until he locked and unlocked his iPhone Duo. iOS kept naming a different process as the app in front. A simulator of that phone never did. The app now asks again on a new channel, and trusts iOS’s own word that the app is active if the lookup still disagrees. Setup also tries again by itself for failures that often pass, and no longer waits for a tap before the download.

## Troubleshooting

[The troubleshooting guide](Troubleshooting.md) lists every code the app shows from build 18. The table below covers earlier builds and engineering checks.

Start with the cheapest check that can separate two possible causes. A protected prompt or an unknown result is a reason to inspect the phone before issuing another command.

| Symptom | First check | What it tells you |
|---|---|---|
| An update asks for a computer | Check the product and build number in TestFlight. | Build 11 used the old companion. Standalone setup uses a different pairing. |
| Developer Mode is missing | Check Apple’s [Developer Mode guidance](https://developer.apple.com/documentation/xcode/enabling-developer-mode-on-a-device). | Beta installation alone does not prove that the device exposes developer services. |
| Pairing worked but controls do not | On trusted Wi-Fi, use **Check connection** and **Test one tap**. Leave the blue target untouched. | Successful touch delivery isolates the local control path without using an account, microphone or model allowance. |
| Preparation reports an uncertain result | Recheck the installed state before downloading again. | Services can appear after an ambiguous installation reply. A transport timeout by itself is weak evidence for re-pairing. |
| Cellular start fails before sharing | Try the in-session data prompt when safe or return to Wi-Fi. | The local developer connection may have failed before any request reached OpenAI. |
| It listens but never acts | Check the tap test, account availability, screen freshness, and whether the model actually issued commands. | Mic samples and submitted video frames prove only part of the path. |
| A click visibly landed but the model reports failure | Inspect the new screen and check whether a form already submitted. | The action may have completed before its reply was lost. Avoid duplicate submissions. |
| A page overshoots | Compare position at release with position roughly a second later. Repeat on static content. | Continued motion suggests inertia or a site animation. A stable wrong position points to distance, geometry or target selection. |
| The session continues but input pauses | Distinguish a failed foreground read, a changed app, a rejected gesture and a media interruption. | A recovered lookup does not warrant another click. Verify a fresh screen first. |
| No answer banner | Check iOS notification permission, Focus and preview settings. Return to the app after the call to inspect the latest answer. | iOS can hide previews. OpenAI may also have sent no text answer. |
| TestFlight says processing succeeded | Check beta approval, external group assignment and availability separately. | Signature, upload, processing, approval and working installation are different milestones. |

## What to test next

| Priority | Experiment | Evidence needed to call it a pass |
|---|---|---|
| 1 | Never-prepared phone, public TestFlight build | No USB, prior developer pairing or debugger. Record whether Developer Mode appears, provisioning succeeds, a real tap lands, and a live call completes. Record the first blocking step if it fails. |
| 2 | Upgrade from the actual companion | Update build 11 in place. Verify new onboarding, old settings isolation, pairing, screen and mic consent, notifications and a two-turn call. |
| 3 | Confirm that slow pages explain the foreground failures | Repeat the same scripted browsing task with static and dynamic pages, then with and without voice. Compare aggregate error categories, timing and app transitions. Keep page content, coordinates and transcripts out of diagnostics. |
| 4 | Recovery on real hardware | Induce an ordinary temporary connectivity interruption. Verify no stale action lands, no recovery-success notification appears, a new instruction works, and Stop still works during recovery. |
| 5 | Cellular and durability | Compare cold start, Wi-Fi handoff, return to Wi-Fi, restarts and different carriers. Measure time to first successful input, energy, dropout rate and actual outcomes. |
| 6 | Performance and accessibility | Run matched tasks across multiple devices. Report median and 95th percentile separately for voice-to-first-action, local dispatch, visual change and answer. Include larger text, Reduce Motion, VoiceOver and notification previews. |

**A repeatable smoke test.** Start with Test one tap before signing in. Then ask for 47 × 29, add ten, switch to Clock and return to Calculator. Expect 1,363 then 1,373 in the same call. On a product page, verify address entry, Return, top navigation, a short scroll and a spoken follow-up. Avoid purchases and private screens. Check the visible result independently from the model’s answer. Stop and confirm that sharing and the temporary VPN end.

## Source and evidence index

### Public engineering resources

| Resource | What to inspect |
|---|---|
| [Mobile Dive source at build 17][current] · [checks][checks] | Exact app, native bridge, unit tests, simulator harness and shipping boundaries |
| [Original companion][legacy] · [integration notes][oldnotes] · [connection probes][handshake] | Why the Mac architecture worked and where handoff broke |
| [skydive-mac-cli][cli] · [npm](https://www.npmjs.com/package/skydive-mac-cli) · [skill][skill] | Launch, permissions, reply routing, structured results and agent setup |
| [JuanQuenga/skydive-ios][juan] · [CellUse](https://github.com/Raynan00/cell-use) | Prior work on WebRTC, voice and same-device control |
| [RoamRun](https://github.com/mh-mobile/RoamRun) · [iphone-control](https://github.com/Derrors/iphone-control) · [idevice](https://github.com/jkcoxson/idevice) | Underlying device transports, input and developer support |
| [iCTRL](https://github.com/OpenMinis/iCTRL) · [WebDriverAgent](https://github.com/appium/WebDriverAgent) · [StikDebug](https://github.com/StikDebug/StikDebug) | Runner and setup precedents, retained here for comparison |
| [WebRTC iOS binaries](https://github.com/stasel/WebRTC) · [third-party notices][notice] | Pinned media library and upstream attribution |
| [Apple App Intents](https://developer.apple.com/documentation/appintents) · [ScreenCaptureKit](https://developer.apple.com/documentation/screencapturekit) · [Network Extension](https://developer.apple.com/documentation/networkextension) | Supported API surfaces and the boundary of the experimental parts |

### Local records for the project owner

The following locations are relative to the original workspace’s `outputs/` folder, except the separate Dive Browser checkout. They are included to make the experiments traceable without publishing device logs. The field guide above is readable without these files.

| Local path | Useful evidence |
|---|---|
| `mobile-dive-source/Phone/field-notes.md` | Includes the longer parallel-tunnel observation kept in the local history |
| `Dive-Relay-Lab/Device/Evidence/Physical.md` | Mirroring failures, manual runner startup and the first 38 |
| `MobileDive-Standalone/Docs/Testing.md` | Solo and One build-by-build testing, audio timing and reboot evidence |
| `MobileDive-Standalone/Docs/Evidence/{Taps,Web-Taps}/Report.txt` | Component timings, native and web control benchmarks |
| `MobileDive-Standalone/Tests/Install/README.md` | Offline siboot results and the limits of the signing experiment |
| `MobileDive-Standalone/Docs/{Flight-cellular,Flight-guided,Flight-live}.md` | Cellular timing matrix, both image restorations and live call observations |
| `MobileDive-Standalone/Docs/Evidence/Flight/Dive-One-Validation-12.md` | Apple’s five validation findings with request identifiers removed |
| `MobileDive-Standalone/build/FlightScroll/` | Baseline, intermediate and final WebKit drift measurements |
| `MobileDive-Standalone/build/FlightTF17/` | Local build checks, aggregate session counters and the historical release receipt. Keep internal. |
| `~/Documents/Xcode/DiveBrowser/build/{marketplace-dev,keyboard-dev}/Verification.md` | Reproduction, test entry points and limits of the browser fixtures |

*This is an independent project. Upstream projects are credited for the ideas and components they contributed. The comparisons describe specific versions and tests. Several projects independently demonstrated pieces of the same design.*

[account]: https://github.com/PallavAg/mobile-dive/blob/49b0bb35f41657fddbe9489fef9a6564d16bd1b0/iOS/App/GlideAccount.swift
[assets]: https://github.com/PallavAg/mobile-dive/blob/49b0bb35f41657fddbe9489fef9a6564d16bd1b0/iOS/App/FlightAssets.swift
[audio]: https://github.com/PallavAg/mobile-dive/blob/eaf5c9b414c2580a1f7b176abfa00a6922f8db22/Phone/Live/Audio/README.md
[bench]: https://github.com/PallavAg/skydive-mac-cli/blob/77c9baef50f7a3031497bd788f88c7f0a02738ff/docs/benchmarks.md
[build16]: https://github.com/PallavAg/mobile-dive/commit/3c2e0c515533296637062965e5aee6bc0f6662c8
[build17]: https://github.com/PallavAg/mobile-dive/commit/49b0bb35f41657fddbe9489fef9a6564d16bd1b0
[capture]: https://github.com/PallavAg/mobile-dive/blob/49b0bb35f41657fddbe9489fef9a6564d16bd1b0/iOS/App/Capture.swift
[checks]: https://github.com/PallavAg/mobile-dive/blob/49b0bb35f41657fddbe9489fef9a6564d16bd1b0/Docs/Checks.md
[cli]: https://github.com/PallavAg/skydive-mac-cli
[current]: https://github.com/PallavAg/mobile-dive/tree/49b0bb35f41657fddbe9489fef9a6564d16bd1b0
[decoder]: https://github.com/PallavAg/mobile-dive/blob/49b0bb35f41657fddbe9489fef9a6564d16bd1b0/iOS/App/PilotAction.swift
[dev]: https://github.com/PallavAg/mobile-dive/blob/49b0bb35f41657fddbe9489fef9a6564d16bd1b0/Docs/Development.md
[driver]: https://github.com/PallavAg/mobile-dive/blob/49b0bb35f41657fddbe9489fef9a6564d16bd1b0/iOS/App/FlightDriver.swift
[export]: https://developer.apple.com/help/app-store-connect/reference/app-information/export-compliance-documentation-for-encryption/
[fixture]: https://github.com/PallavAg/mobile-dive/blob/49b0bb35f41657fddbe9489fef9a6564d16bd1b0/Tests/Flight/SessionChecks.swift
[gesture]: https://github.com/PallavAg/mobile-dive/blob/49b0bb35f41657fddbe9489fef9a6564d16bd1b0/iOS/Vendor/RoamRun/RoamRunDevice/src/lib.rs#L1416-L1451
[handshake]: https://github.com/PallavAg/mobile-dive/blob/eaf5c9b414c2580a1f7b176abfa00a6922f8db22/Phone/Live/Tests/Cellular/README.md
[juan]: https://github.com/JuanQuenga/skydive-ios/blob/10456012c84261a648005dc594c07bde4c5a5370/README.md
[legacy]: https://github.com/PallavAg/mobile-dive/tree/eaf5c9b414c2580a1f7b176abfa00a6922f8db22
[live]: https://github.com/PallavAg/mobile-dive/blob/49b0bb35f41657fddbe9489fef9a6564d16bd1b0/iOS/App/FlightLive.swift
[migration]: https://github.com/PallavAg/mobile-dive/commit/f9e7b3dd439a63d87991003878561a29fc4ef145
[notice]: https://github.com/PallavAg/mobile-dive/blob/49b0bb35f41657fddbe9489fef9a6564d16bd1b0/NOTICE
[notices]: https://github.com/PallavAg/mobile-dive/blob/49b0bb35f41657fddbe9489fef9a6564d16bd1b0/iOS/App/SessionNotices.swift
[oldnotes]: https://github.com/PallavAg/mobile-dive/blob/eaf5c9b414c2580a1f7b176abfa00a6922f8db22/Phone/field-notes.md
[oldrelease]: https://github.com/PallavAg/mobile-dive/blob/eaf5c9b414c2580a1f7b176abfa00a6922f8db22/Phone/Live/Build/RELEASE.md
[oldtransport]: https://github.com/PallavAg/mobile-dive/blob/eaf5c9b414c2580a1f7b176abfa00a6922f8db22/Phone/Live/Shared/README.md
[recovery]: https://github.com/PallavAg/mobile-dive/blob/49b0bb35f41657fddbe9489fef9a6564d16bd1b0/iOS/App/ControlRecovery.swift
[recoverytest]: https://github.com/PallavAg/mobile-dive/blob/49b0bb35f41657fddbe9489fef9a6564d16bd1b0/Tests/Flight/Recovery.swift
[route]: https://github.com/PallavAg/mobile-dive/blob/49b0bb35f41657fddbe9489fef9a6564d16bd1b0/iOS/Route/RecoveryRoute.swift
[session]: https://github.com/PallavAg/mobile-dive/blob/49b0bb35f41657fddbe9489fef9a6564d16bd1b0/iOS/App/PhoneSession.swift
[skill]: https://github.com/PallavAg/skydive-mac-cli/blob/77c9baef50f7a3031497bd788f88c7f0a02738ff/skills/skydive-mac-cli/SKILL.md
[testflight]: https://developer.apple.com/help/app-store-connect/test-a-beta-version/testflight-overview/
[titles]: https://github.com/PallavAg/skydive-mac-cli/blob/77c9baef50f7a3031497bd788f88c7f0a02738ff/docs/title-replies.md
[tunnel]: https://developer.apple.com/documentation/technotes/tn3120-expected-use-cases-for-network-extension-packet-tunnel-providers
[usage]: https://github.com/PallavAg/skydive-mac-cli/blob/77c9baef50f7a3031497bd788f88c7f0a02738ff/docs/usage.md
[voice]: https://github.com/PallavAg/mobile-dive/blob/eaf5c9b414c2580a1f7b176abfa00a6922f8db22/Phone/continuous-voice.md
