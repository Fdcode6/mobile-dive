# Development

Use Xcode 27.3 with its iOS SDK, XcodeGen, Rust 1.95.0, Python 3 and a signing team supporting Network Extensions for both identifiers. For a first build on macOS from the repository root, run

```sh
rustup toolchain install 1.95.0
rustup target add --toolchain 1.95.0 aarch64-apple-ios
FLIGHT_FETCH_LOCKED=1 bash Tools/prepare.sh
open build/TestFlight/src/MobileDive.xcodeproj
```

The script checks the WebRTC 159 binary download against SHA-256, stages the vendored Rust sources with the pinned lockfile and generates a physical iPhone project. Later builds use the local crate cache. Edit iOS sources, then rerun preparation. Generated files are disposable. Internal Flight type names and existing storage keys remain for compatibility.

For an independent fork change both identifiers in iOS/project.yml and the matching provider in iOS/App/RecoveryTunnel.swift. Adjust the archive assertions and tests. Use your own signing team. Do not share signing keys, tokens or pairing material.

## Adding a failure

Give it a new code in `FlightFault.swift`, a title of at most 38 characters, one or two sentences and the steps that fix it. Add the same code and title to `Docs/Troubleshooting.md`. Codes are never reused. `Tests/Flight/receipts.sh` checks both.

## Checks

- `make test` runs isolated input format, session continuity, control response, route and startup tests on macOS in about 20 seconds. Run it before every release. There is no hosted CI, because GitHub often had no free Mac and reported that as a failure.
- `make ui` creates a disposable iOS 27.2 simulator and exports screenshots under build/TestFlight. It uses local service doubles and never signs in.
- `make extended` after preparation runs the remaining asset, application name, native preparation and native connection checks. Offline host tests require a populated Cargo cache.
- `bash Tests/Flight/run.sh --preview fault-31 fault-42` captures any failure screen by its code.
- Debug builds can check a paired iPhone from the command line. `-selfcheck link` measures the port lookup, a silent port, a replaced connection and the full port search. `-selfcheck check` runs Check connection. `-selfcheck tap` runs the one-tap test. `-selfcheck speed` times taps, scrolls, typing, lookups on a heavy web page, and one trip to the Home Screen and back. Results are numbers in `Documents/selfcheck.json`. Release builds don’t contain this code.

  ```sh
  xcrun devicectl device process launch --terminate-existing --device <device> <bundle id> -- -selfcheck link
  ```
- `bash Website/verify.sh` checks the static site. See [hosting](../Website/README.md).

## Release

Increment CURRENT_PROJECT_VERSION in iOS/project.yml for both targets. Keep MARKETING_VERSION at 1.0 for this beta. Archive the MobileDive scheme with Release and a generic iOS destination. Run `python3 Tests/Flight/archive.py path/to/MobileDive.xcarchive`, export using App Store Connect signing with automatic build renumbering off, and verify the final app and extension signatures. Preserve the camera purpose string for the linked WebRTC SDK even though the app does not request camera access.

Upload only with authorization. Check processing and the account holder’s export declaration before requesting external review. Describe the independent login, device control, local tunnel and developer support flow accurately. An accepted upload does not establish on-device behavior.
