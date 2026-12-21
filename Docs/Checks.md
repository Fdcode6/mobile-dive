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
