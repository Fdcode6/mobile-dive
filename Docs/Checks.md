# Release checks for 1.0 (14)

- 10 simulator UI tests passed with the isolated service model. They cover the pairing guide, missing support, recovery, preparing, the touch target, sign-in entry, voice presentation and answers. The views run without a live sign-in.
- 43 startup scenarios passed, including late developer support availability and connection teardown.
- Input policy checks, 53 synthetic vision checks, four app resolution cases and both local route configurations passed.
- Nine offline native image checks passed. The optional download-dependent test was skipped. No physical developer image was removed during release testing.
- The distribution export passed deep signature verification for the app and local tunnel. App Store Connect processed build 14 as valid.
- The website loaded at 320, 390, 820, 1200 and 1440 CSS pixels. Preview switching and FAQ expansion worked in Chrome.

Run the commands in [Development](Development.md) to repeat the local checks. A development-signed device test and an App Store Connect upload do not prove a TestFlight installation can control a device.
