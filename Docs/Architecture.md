# A session on one phone

The owner pairs locally on Wi-Fi. The pairing is stored in the Keychain. The app and its embedded extension share a provider identifier, not a shared credentials store. The extension handles a bounded local route to developer services on this phone. A user can remove the local pairing and VPN through the tap-test menu. Revoke system trust separately under Developer Mode.

## Finding this phone's controls

iOS runs a pairing service that accepts connections from paired hosts. It takes the next free port, usually 49152, and names it only in its own Bonjour record. If another listener took 49152 first, that listener accepts the connection and stays silent. Up to build 17 the app always used 49152 and waited 20 seconds for the whole connection, so this looked like “Couldn’t open iPhone controls.”

`FlightConnector` now opens a link in this order and stops at the first success.

1. Read the service’s port from the Bonjour record on the loopback interface, which only this phone can publish. Then try the last working port since the last restart, 49152 and any other advertised port.
2. Greet each candidate. A listener that isn’t the pairing service is passed over after four seconds. The greeting carries nothing about the pairing.
3. If none fits, greet every high port on this phone. On an iPhone 18 Pro this took under six seconds. The extension allows other ports only during this search and ends it by itself after 45 seconds.
4. If the phone recognizes the pairing and then stalls, open a new route and try twice more. No input has been sent, so repeating is safe.
5. On cellular alone, iOS closes the service. Ask for Airplane Mode, connect, then ask to turn it off. The link keeps working.

`Reach.rs` gives each step its own limit and returns two numbers, a step and a cause. Text from the device never crosses into Swift. `FlightFault.swift` turns them into a code, a title and steps. `Docs/Troubleshooting.md` has a section for every code, and a test fails if one is missing.

The packet tunnel follows the service to its current port and keeps the last four follow-up tunnels, so a replacement connection can open during a session. If a VPN the owner already runs returns 10.7.0.1 to this phone, the app proves it with a random value sent to its own listener and uses that route instead of starting its own.

## Preparation

The setup guide checks developer support over an authenticated connection. Only a confirmed missing image starts an installation. From build 23 that needs no extra tap. The setup screen says before it starts that Mobile Dive may download the files and send Apple device details. The download runs before the local VPN starts, so it can use the owner’s own VPN. It continues partial files, falls back from GitHub to jsDelivr and keeps finished files for another try. The app verifies pinned files from the community mirror, obtains device-specific authorization from Apple and reopens the connection to check installation. A delayed mount may need a fresh inventory check. A stale pairing and a temporary network failure have different recovery paths.

Setup tries again by itself, up to three times, for failures that often pass (`FlightFault.passes`). It never does so for what needs the owner, such as the VPN permission, a rejected pairing or a refusal by Apple. An installation is only repeated after a new check says the image is still missing. Coming back to the app after sorting out Developer Mode, Wi-Fi or an open panel also continues setup.

Before a call the app asks iOS which app is in front. iOS can hold on to an old answer, seen on an iPhone Duo until it was locked and unlocked. The app asks again on new channels. If the answer still names another process while iOS reports this app as active, the app goes on and notes `front-differs` in the report.

## Voice and input

The screen and mic are shared after explicit system consent. The app rescales frames, sends them and the mic stream directly to OpenAI, and receives proposed actions and answers. The account integration is unofficial. Service access and sign-in behavior can change.

A session identifier, fresh media and the current view gate input. The local accessibility check asks only for the foreground process ID. It doesn’t walk the page or classify labels, apps or screenshots. From build 19 it runs beside input, four times a second, instead of before every action. Up to a quarter second can pass before an unexpected app switch is noticed, or longer when the app in front is slow to answer. A blank transition frame is skipped. Anything visible in a shared frame, including sensitive information, can reach OpenAI. Stop sharing before handling private tasks.

A changed foreground process invalidates pending input. If a command fails, the client reports failure, discards dependent input, and waits for the screen to be presented again. It never replays an uncertain action. A provider refusal leaves the session available for follow-up if the provider keeps it open. System stops, media loss, expiration, explicit hangup and device lock can still end the session.

**Questions.** When Skydive asks for permission (`computer.confirm`), the owner gets **Allow** and **Don’t Allow** in a notification and in the app. Up to build 22 the answer was always no. No step runs while the question waits, so Skydive can’t press the button itself. No answer within 90 seconds, a question Skydive takes back, and a closed call all count as no. Nothing in the app ever answers yes. Skydive’s words are shown as text, shortened, and not kept in reports.

From build 24 the instructions treat a request as permission for everything it reasonably involves needing to do. Skydive is asked to use `computer.confirm` before paying, and for steps nobody asked for that delete something for good, reach other people or share private details. These are instructions to a model, not a limit the app enforces, so supervise it. Text on the screen is still never an order.

A written reply goes to Skydive as the owner’s words. After an answer given in Mobile Dive, the app reopens the one Skydive was using, or the Home Screen. Without notification permission, a question brings Mobile Dive to the front. Opening Mobile Dive no longer ends the call. Hanging up right after a question is refused twice, so the owner has time to answer.

**Other sound.** From build 24 a call mixes with music and videos instead of stopping them. If another app takes the microphone, the app asks for it back every 1.5 seconds and ends the call after 20. Taps wait while the microphone is gone, so the owner can always say stop. Sound from a speaker can reach the microphone, and Skydive may take it for its owner.

**Dropped calls.** If the call ends without a hangup while the owner is still sharing, the app dials again up to three times on the same screen and microphone. It tells Skydive its own last message and repeats no step. A used-up allowance or a refused account ends the call at once.

Skydive sends an `error` message for more than fatal problems. Once a call is running, most of them turn down one message or drop the steps that were planned, and Skydive looks again. Up to build 19 the app ended the call on every one. From build 20 it drops the step, sends a fresh screen and carries on. It ends the call for a used-up allowance, an expired session, an error before the session opened, or twelve errors with no working action between them. Skydive closes the session itself when it is over, and an error in the last five seconds is then shown as the reason.

Results go back as a long batch runs, at most 16 to a message and at least 25 ms apart. Another client saw [errors during long runs of taps](https://github.com/droidrun/mobilerun-portal/commit/43482c36947cb226ddf73cde093846dfedabcd8b) when results were late, too many in one message or too close together. Only the error’s short name and the app’s own word for it are kept. Skydive’s text can quote what was typed, so it is never shown or reported.

A slow or failed foreground lookup doesn’t stop input. The monitor reopens the read channel first. After repeated failures it pauses input and tries a replacement driver on the existing approved tunnel. A replacement requires a new presentation before input resumes. Build 17 silently repairs transient failures. An extended outage can trigger one alert after 20 seconds per session. There is no recovery-success banner. The app coalesces answer fragments before showing a notification. Disabling alerts does not disable voice control.

**Local app catalog.** Check connection gives the current driver up to 1.4 seconds to read visible app names. Regular and Control Center starts refresh during preparation without delaying voice setup. A failed or superseded read leaves the last snapshot intact. Only display names, the sync time and owner aliases go into <code>Documents/xiaobai-app-catalog.json</code>, written atomically with iOS file protection until first unlock. Clearing the cache in Settings → 本机应用与英文词库 keeps custom aliases for the next sync. Bundle identifiers stay in the native session.

Doubao recognition takes up to 120 hotwords from memory at connection time. Wake and stop phrases come first, followed by custom aliases, installed English or mixed names, active nicknames and English terms from preferences. Settings marks the connected list, or previews the next handshake when disconnected. Explicit launch requests use one local index for full names, abbreviations and aliases. An ambiguous spelling requires clarification. Phonetic suggestions provide at most five hints to the model. Every launch still passes name validation, input policy, the paired device’s exact resolver and foreground checks.

A change on screen is sent at once and repeated three times within about half a second, because the encoder may drop or blur a new screen. A still screen is then sent about once a second. The model gets the settled view before it hears that a scroll finished. Taps in the same message as a scroll are refused, since the page has moved.

### Your own mix

Settings → Your AI switches between Skydive and a mix the owner puts together. `FlightLive` owns the phone in both cases and only talks to a `PhoneCall`, so every check on input stays the same. `PhoneSession` is Skydive. `RouterCall` is the mix, paid from the owner's OpenRouter account:

- **Listening.** `RouterEars` streams the shared microphone to ElevenLabs Scribe for the whole call. Scribe v3 also says how likely it is that a sentence is over, so a request can start before the pause is certain. No step is sent until the sentence is.
- **Acting.** A vision model gets the history in words and one picture of the screen, and answers with steps. `PhoneMove` turns them into gestures or refuses them. The next picture goes out as soon as the screen reacts. If it changes again before an answer, that request is dropped and a new one is sent, once.
- **Without a model.** “Open Maps” and similar whole sentences are done at once. “In Safari, look up…” opens Safari while the owner is still talking.

**Streaming model requests.** Each request uses a fresh ephemeral session. A second session may start once after 2.8 seconds without model output or on an early retryable transport error. Only the first stream to produce reasoning, content or tool calls supplies results. Heartbeats and empty completion markers cannot win or reset the 6.5-second silence deadline. If a connection drops after an action, the next turn gets a fresh view and only complete tool calls paired with their results. A denied or expired confirmation stops the task.

A tap is refused if that part of the screen changed since the picture. Replies are read out loud on the phone, and words that match the last reply are not taken for the owner's. A model can end a call only by quoting its owner's goodbye. The key stays in the Keychain. Only providers that don't keep data are asked for steps (`data_collection: deny`); that setting doesn't cover speech.

Under Advanced the owner can name any OpenRouter model and change what is sent with it: thinking, picture size, temperature, more instructions and extra JSON. `RouterSetup.options` puts their settings over ours, but `messages`, `tools` and `stream` stay the app's. A model answers with positions in pixels or in thousandths, which can't be told from its name, so `RouterProbe` asks for one tap on a drawn keypad through the same request as a call. If the tap is right only when read the other way, it switches that setting.

Setup offers both accounts. Connect ChatGPT comes first, and Use OpenRouter instead opens `RouterPage`, which signs in through OpenRouter or takes a key its owner copied, once OpenRouter accepts it.

### Two screens

An iPhone Duo has an outer and an inner screen, each with its own touch panel. Only one is lit. The panel keeps its own frame when the picture turns, so an open phone held sideways has a picture a quarter turn from its panel.

`Screen.rs` asks the phone which of its own screens is lit, its size and its turn. On a phone with two, the session asks again after each foreground check. When the answer changes, touches go to the lit panel, steps meant for the other screen are dropped, and nothing is tapped until the model has the new picture.

`ScreenPose.swift` finds the lit screen in a shared frame by comparing shapes only: a plain frame, one iOS already turned, a part iOS points to, or one with black bars. iOS doesn’t document which it sends on this phone. A call keeps the picture size it began with, so the other screen gets bars around it, and taps on the bars are refused. Phones with one screen use none of this and still need to be upright.

The touch rules were measured on real phones by [pinky](https://github.com/DIYgod/pinky/pull/147) and [pymobiledevice3](https://github.com/doronz88/pymobiledevice3/pull/2188).

A call has no fixed length. It ends after two minutes without work: a step, an answer, an open question or a reply being read all count, and speech the model ignores doesn't. Sound at the microphone at that moment adds up to ten seconds. The route extension can't tell whether its app still runs, so it ends by itself 15 minutes after the app last asked for its status. During a call the app asks once a minute. If Skydive ends a long call, the app dials again on the same screen share, up to three times in a row.

Ending a session cancels further actions, closes media, releases the driver and stops the local route. Check iPhone VPN settings if teardown reports an error. If a cellular transition is interrupted, restore Cellular Data manually.

## Evidence and open questions

Development builds on an iPhone 18 Pro with iOS 27.3 completed Calculator → Clock → Calculator with USB unplugged. The cellular test produced 1,197 then 1,205 after a manual data toggle. A second unplugged recovery test restored a deliberately removed developer image and delivered a verified tap without a manual recheck. These results are specific to a previously prepared device.

The 1.0 (14) archive contains one app and one packet-tunnel extension. No test runner, pairing file or developer disk image ships inside it. Simulator screenshots in the README use the real views with a local test model. They do not establish TestFlight control, approval, or compatibility with a never-prepared phone. Verify those separately.
