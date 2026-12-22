# Release checks for 1.0 (14)

- 10 simulator UI tests passed with the isolated service model. They cover the pairing guide, missing support, recovery, preparing, the touch target, sign-in entry, voice presentation and answers. The views run without a live sign-in.
- 43 startup scenarios passed, including late developer support availability and connection teardown.
- Input policy checks, 53 synthetic vision checks, four app resolution cases and both local route configurations passed.
- Nine offline native image checks passed. The optional download-dependent test was skipped. No physical developer image was removed during release testing.
- The distribution export passed deep signature verification for the app and local tunnel. App Store Connect processed build 14 as valid.
- The website loaded at 320, 390, 820, 1200 and 1440 CSS pixels. Preview switching and FAQ expansion worked in Chrome.

Run the commands in [Development](Development.md) to repeat the local checks. A development-signed device test and an App Store Connect upload do not prove a TestFlight installation can control a device.

## 1.0 (16) browsing and recovery

The offline command test exercises the production event handler and delivery functions with a synthetic product page. It covers Return with a visible Buy link, toolbar and near-edge taps, drags, duplicate commands, failed input, refusal, confirmation and a follow-up. The controller test advances a simulated clock through a 12-second foreground lookup failure and verifies that media remains available, input waits, the driver is replaced and stale commands are invalidated.

On an iPhone 18 Pro a local WebKit page measured scroll position on finger release and 840 ms later. The original five vertical swipes drifted by 112–714 points. After slowing the last part of the gesture, ten swipes in both directions had zero additional movement in whole points. Pages can still snap to their own positions. The temporary measurement page is excluded from the app.

The owner confirmed live Apple product browsing, scroll stopping and notification delivery on development builds. A later foreground timeout motivated the recovery change. The controller test uses a simulated connection, not a physical outage.

## 1.0 (17) quiet recovery

A 74-second live session on build 16 recovered three times. The session stayed active until the owner ended sharing. The original counters do not identify the cause. A separate WebKit test on the same phone passed 168 foreground lookups, with a maximum measured latency of 245 ms. It used a local page without a live call.

Build 17 records only fixed failure categories for the lookup. It retries a failed read before dispatch if the original command deadline allows it. It never retries a delivered gesture. The automated test simulates a 12-second outage, two channel resets and a replacement driver without a notification. Notification tests also cover a persistent issue and suppression of repeat alerts.

## 1.0 (18) finding controls and explaining failures

A tester on an iPhone 17 Pro with iOS 27.2.1 paired on Wi-Fi, then saw “Couldn’t open iPhone controls” from both Check controls and Test one tap. In build 17 that text covered only failures the app couldn’t name, chiefly its 20-second limit for the whole connection. Other on-device projects document the pattern that fits: the pairing service had moved from port 49152, and another listener accepted the connection there without answering. The tester’s phone wasn’t available, so this cause is inferred, not confirmed.

Measured on an iPhone 18 Pro with iOS 27.3, with a development build:

| Check | Result |
|---|---|
| Port named by Bonjour on the loopback interface | 27 ms |
| Usual connection, after the local VPN is up | 172–185 ms |
| A silent listener tried first | Passed over, connected in 4.2 s |
| A second connection on the same route | 145–147 ms. Build 17 allowed one follow-up port per route, so replacing a stalled driver couldn’t work |
| Every other high port, 16,382 in all | 4.1–5.1 s |
| Cancel during a silent wait | 0.33 s |
| Check connection from start to finish | 1.3 s |
| Test one tap | The target received the tap |
| Pairing left waiting with Settings in front | Still advertised after 72 s |

Offline tests cover 24 native outcomes, 49 startup scenarios, a refused and a moved port, stalled tunnels, cellular alone, a port search that finds nothing, blocked GitHub, resumed downloads and replaced files. A test checks that every code has a section in the guide.

Not verified: the tester’s phone, a phone that has never used Xcode, an owner’s VPN sharing its route, and a live voice session on this build.

## 1.0 (19) speed

Measured on an iPhone 18 Pro with iOS 27.3, with development builds. Repeat the first eight rows with `-selfcheck speed`. The last three ran the real session code against a second WebRTC peer on the same phone, so they exclude OpenAI and the internet.

| Step | Build 18 | Build 19 |
|---|---|---|
| Send a tap | 58–59 ms | 23 ms |
| First tap of a session | 249–272 ms | 36–49 ms |
| Scroll | 520–597 ms | 303–309 ms |
| Scroll on a web page with 900 paragraphs | Up to 1.5 s, then refused | 304–309 ms |
| Type 47 characters | 3.05–3.11 s | 0.45–0.49 s |
| Find an app by name | 0.67–1.35 s | Under 3 ms, read while you choose what to share |
| Open a found app | 95–102 ms | 48–65 ms |
| Press Home | 90 ms | 40–45 ms. iOS then takes about a second to report the Home Screen |
| New screen reaches the other end | 196–1,284 ms | 32–86 ms |
| A current frame after a tap that changed nothing | 222 ms or more | 130–137 ms |
| Input after a switch to a screen that is already still | Refused until something moved | 0.36–0.48 s |

Typed text was exact in every run, including 128 characters with autocorrect on. Every scroll stopped where the finger lifted. Taps landed while a lookup beside them took up to 1.3 s.

No live call had run on build 19 when it was released. Skydive’s own thinking time isn’t included and may be the largest part of a task. Slower iPhones and slow networks weren’t measured.

## 1.0 (20) errors during a call

A call on build 18 ended after 144 seconds of playing a tapping game, with “Skydive returned an error. Check your plan and usage.” The controls were working. The app had ended the call itself, because it treated every error from Skydive as final, and it had not kept the error’s name. A backlog of taps without results is the likely trigger, since another client saw that error in the same situation. It isn’t confirmed for this call.

Offline tests run the real message handler. A call survives the three errors seen by that client and an unknown one, and the next tap works each time. Forty taps in one batch report in messages of at most 16, before the batch ends. Fifty batches that finish at once leave at least 25 ms between messages. Putting the old behavior back makes the test fail.

Not verified: a live call that receives such an error.

## 1.0 (21) iPhone Duo and declined accounts

Three testers on iPhone Duo (iOS 27.3 and 27.4) couldn’t start. The app said “Turn your iPhone upright and try again” while the phone was closed and upright. iOS describes the shared content on that phone as wider than tall, and the app refused anything but a tall screen.

Offline tests draw a spot on a panel where a tap would land and check that the upright picture shows it where the tap was aimed. They cover the outer screen and the inner one in all four turns, as the panel’s own frame, a marked frame and a frame with bars. They also check three points measured on a real open phone, taps after a fold, taps on bars, and that a fold during a call drops old steps. Native tests read the eight displays such a phone lists and pick the right one.

An account that OpenAI turns down now shows MD-76, about the ChatGPT plan, instead of advice about VPNs.

Not verified: a real iPhone Duo. No public source says which frames iOS shares on it, so the first call on one is the real test.

## 1.0 (22) iPhone Duo layout

Eight screens of the real interface were checked in an iPhone Duo simulator on iOS 27.2, closed and open, with one also half open. Two were too tight on the closed phone. The report’s Copy button sat below the edge, and after a failed tap test the first two steps were hidden. The report’s buttons and the test button now stay in view, and the steps scroll.

The one-tap test starts on the open phone in the simulator. Before build 21 it refused, because it needed a tall window. The simulator has no screen sharing or developer services, so sharing and real taps on an iPhone Duo are still unverified.

## 1.0 (23) answering, staying on the call and hands-off setup

A tester on iPhone Duo couldn’t answer Skydive, and calls ended by themselves. Two causes were in the app. Opening Mobile Dive ended the call, and tapping Skydive’s notification opens Mobile Dive. Every request for permission was also answered no. Another tester couldn’t finish setup until he locked and unlocked his phone, because iOS kept naming another process as the app in front.

Offline tests run the real message handler. Allow gives a yes and nothing runs while a question waits. Don’t Allow, silence, a question taken back, a wrong question’s button and nowhere to ask all give a no. A hangup right after a question is refused, and a written reply goes out unchanged. Fifty setup scenarios cover the stale answer, one that never clears, the download that starts by itself, which failures are tried again and which never are. Fourteen interface tests cover the Allow and reply screens and setup without the download button.

Not verified on a phone: notification buttons, dialling again after a dropped call, and how often Skydive still asks. These need a live call.

## 1.0 (24) sound from other apps

Starting a call stopped music, and a video or song in another app could end the call with “Audio was interrupted.” The app had claimed the phone’s sound for itself and treated any interruption as the end. It now mixes with other sound and asks for the microphone back.

The instructions also became much more permissive: finish the job, choose sensibly, try other ways after a failure, and ask only before paying or for steps nobody asked for. How Skydive follows them needs live calls.

The offline test covers when it asks again and when it gives up. Not verified on a phone: whether iOS keeps the shared microphone running while each kind of app plays, and how well Skydive hears its owner over a loud speaker.

## 1.0 (24) the notification crash and the new pages

Build 23 crashed whenever someone touched a Skydive notification, to open the app, reply or allow a step. Five testers reported it within half an hour, and it ended a call on the owner’s phone too. All six logs show the same thing: iOS stops an app that finishes answering a tap away from the main thread, and Swift’s `async` form of that callback does exactly that. Handing the released code and the new code the same tap gives “off the main thread” and “on the main thread”. `make test` now refuses the `async` form. Tapping a real notification on a phone during a call is still to be checked.

Settings, How it works, the answer, reports and setup details now share one page, card and row in `Page.swift`. Every page was looked at on iPhone 18 Pro, the closed iPhone Duo and with large text. That found Settings scrolling away past its own end, which is fixed.

`make test` runs its parts side by side and takes about 20 seconds instead of a minute. The interface tests went from fourteen to the seven that guard consent, pairing, sign-in, real touches, failures and starting or cancelling a call.

## 1.0 (25) spoken replies

Skydive's answers can be read out on the phone. The first version was silent in every call: iOS logged “Failed to start audio queue” (`what`), because during screen sharing it refuses sound that starts behind another app. When an audio engine already ran from the moment sharing began, the owner heard the reply.

Out of the speaker the voice came back into the shared microphone at −16 dB, against −36 dB for the room. The microphone stays open anyway by default, so its owner can talk over a reply, and Skydive is told it may hear its own words. A switch in Settings pauses the microphone instead.

The better voice is Paradee-8M, distilled from Kokoro. Kokoro's own Core ML version has crashed on iOS 27 inside Apple's code after up to an hour of speech (FluidAudio issue 889). Paradee runs on the main processor and its models don't use the 16-bit math those reports name. On an iPhone 18 Pro with iOS 27.3 it made 937 replies behind another app, 95 minutes of speech in 100 seconds, with no crash and at most 245 ms for a reply. If the app ever ends while the voice is working, it goes back to the phone's own voice.

Turning on Speak replies fetches it at once and shows “Preparing” with a percentage. Until it’s ready, or if that fails, the phone’s own voice speaks. Its 29 files (28 MB) come from Hugging Face, pinned to one version and checked by hash. It speaks English, French, Spanish and Hindi. Other languages use the phone's own voice. FluidAudio also brings an unused GPL word list, which the build leaves out and the archive check refuses.

In a live call on the same iPhone it had four replies ready in 62 to 135 ms each, with the microphone open. Not checked: headphones, languages other than English in a call, and how often Skydive reacts to its own voice from the speaker.

## 1.0 (26) Action button

Start a Call is an App Shortcut, so the Action button, Siri, Spotlight and Shortcuts can all run it. It opens the app and starts a call, or ends the one that is live. Unfinished setup stays on screen, and its owner still approves sharing each time. Run the way iOS runs it, in the simulator, it started from behind another app with Settings open, ended a live call and left setup alone. On an iPhone 18 Pro its owner confirmed that a real press starts and ends a call. Siri is not yet checked.

## 1.0 (26) Your own mix

On December 22, 2026 the app's own `RouterCall` ran seven requests per round against Apple's apps on an iPhone 18 Pro simulator with iOS 27.2: dark mode, Reduce Motion, a reminder, a contact, a web search, a calendar entry and a phone number. A request is right if the phone holds the result and the answer came within 50 seconds. Two rounds each:

| Model | Right | Steps per request | Time to choose a step | Ten requests |
|---|---|---|---|---|
| Claude Opus 5.6, low effort | 14 of 14 | 8.4 | 1.8 s | $1.23 |
| Claude Sonnet 5.6, low effort | 14 of 14 | 8.8 | 1.3 s | $0.69 |
| GPT-6.1 Terra, no thinking | 12 of 14 | 12 | 0.8 s on the fast tier | about $0.50 on the fast tier |
| Claude Haiku 5.5, no thinking | 11 of 14 | 10.3 | 1.1 s | $0.06 |
| DeepSeek V4.1 Flash, no thinking | 10 of 14 | 15 | 0.5 s | $0.20 |

Terra did these requests on the standard tier, where a step takes about 1.9 s, and ran out of time twice. Tencent Hy4, Hy4 Flash and GPT-6 Sol got five of seven in one round, and Gemini 3.6 Flash as well.

Quick models took more steps, so whole requests took about as long. On an iPhone 18 Pro with iOS 27.3, Sonnet and GPT-6.1 Terra each got four of four new requests right (weather, a calculation, a web search, a timer set and cancelled) in 6 to 22 seconds. Haiku got two of four. Opening a named app while its owner was talking worked every time. The one-tap model test under Advanced ran against the real service: all five models above and Gemini 3.6 Flash hit the target, at three picture sizes and with thinking from minimal to high. Gemini set to pixels was found to count in thousandths. Claude and Gemini can't turn thinking off, and OpenRouter's own message says so. Not checked: signing in with OpenRouter instead of saving a key, headphones, other languages, and calls longer than five minutes.

## 1.0 (27) No fixed length

Calls used to end after ten minutes. Offline, the app's own code now ends a call after 120 quiet seconds, keeps one with a request every 100 seconds open for three simulated hours, and renews the route once a minute. The route extension's code, run on a Mac with a two-second lease, ended after two seconds without its app and stayed up while it was asked. Not checked on a phone: a call longer than ten minutes, and how long Skydive itself allows.
