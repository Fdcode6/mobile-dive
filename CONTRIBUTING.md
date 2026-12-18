# Contributing to Mobile Dive

Start with the [setup guide](Phone/Live/README.md). For a bug, describe the smallest sequence that reproduces it, the two app build numbers, and whether the phone was on Wi-Fi or cellular. Follow [the security policy](SECURITY.md) for sensitive reports.

## Find the code

| Area | Entry points |
| --- | --- |
| iPhone | [Voice session](Phone/Live/iOS/App/Call.swift), [onboarding](Phone/Live/iOS/App/Setup.swift), [screen capture](Phone/Live/iOS/App/ScreenShare.swift) |
| Mac | [Dashboard](Phone/Live/Mac/Dashboard.swift), [companion](Phone/Live/Mac/Companion.swift), [voice bridge](Phone/Live/Mac/VoiceCall.swift) |
| Controls | [Device service](Phone/Sources/Service.swift), [vendored dependencies](Phone/Vendor/README.md), [Skydive integration](Sources) |
| Media | [Transport](Phone/Live/Shared/README.md), [virtual microphone](Phone/Live/Audio/README.md) |
| Website | [Local preview and release hosting](Website/README.md) |

## Build a development copy

Use an Apple silicon Mac with Xcode 27, the Metal Toolchain, XcodeGen, Python 3, and Rust 1.95. The first build downloads pinned dependencies, including Sparkle and the Rust device library. The CLI is built from this checkout. There is no npm install step.

```sh
make live-mac
make live-ios
```

The unsigned iOS check needs no developer account. For physical devices, see [signing and installation](Phone/Live/README.md#build-locally). Use your own team and bundle identifiers. Keep local profiles and keys outside the checkout. The Mac ad hoc build skips automatic updates. Preserve existing pairings and never run two Mac companions against the same phone.

## Test your change

Run the checks relevant to your change. These commands do not require a paired phone or a live Skydive call.

| Command | Coverage |
| --- | --- |
| `make test` | CLI arguments and answer parsing |
| `make phone-test live-test` | Control routing, media recovery, audio and video |
| `python3 -B Phone/Live/Build/test_release.py` | Offline release checks using synthetic packages |
| `sh Phone/Live/Tests/Cellular/test.sh` | Synthetic loopback replies |
| `bash Phone/Live/Tests/Simulator/run.sh` | [Isolated iOS UI tests](Phone/Live/Tests/Simulator/README.md) |
| `node --test Website/tests/*.mjs` | Waitlist preview safety and form validation with mocked requests |

The [cellular experiment](Phone/Live/Tests/Cellular/README.md) is separate from the shipping app. Distinguish a retained connection from a fresh one in test results.

## Open a pull request

Explain the user-visible change, tests run, and anything you couldn’t verify. For UI changes, include a screenshot with sample data. Remove QR codes, pairing codes, personal notifications, device identifiers, and account details. Keep release uploads and signing changes separate from routine fixes. [Release checklist](Phone/Live/Build/RELEASE.md)
