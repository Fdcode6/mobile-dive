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
