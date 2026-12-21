# A session on one phone

The owner pairs locally on Wi-Fi. The pairing is stored in the Keychain. The app and its embedded extension share a provider identifier, not a shared credentials store. The extension handles a bounded local route to developer services on this phone. A user can remove the local pairing and VPN through the tap-test menu. Revoke system trust separately under Developer Mode.

## Preparation

The setup guide checks developer support over an authenticated connection. Only a confirmed missing image offers installation. The user can review the download before starting it. The app verifies pinned files from the community mirror, obtains device-specific authorization from Apple and reopens the connection to check installation. A delayed mount may need a fresh inventory check. A stale pairing and a temporary network failure have different recovery paths.

## Voice and input

The screen and mic are shared after explicit system consent. The app rescales frames, sends them and the mic stream directly to OpenAI, and receives proposed actions and answers. The account integration is unofficial. Service access and sign-in behavior can change.

A session identifier, fresh media and a matching foreground process gate input. The local accessibility check omits values and placeholders. Visual checks add protection for sensitive screens. A changed foreground app invalidates pending input. An uncertain touch must not be repeated automatically. These protections can miss items. They cannot undo an action.

Ending a session cancels further actions, closes media, releases the driver and stops the local route. Check iPhone VPN settings if teardown reports an error. If a cellular transition is interrupted, restore Cellular Data manually.

## Evidence and open questions

Development builds on an iPhone 18 Pro with iOS 27.3 completed Calculator → Clock → Calculator with USB unplugged. The cellular test produced 1,197 then 1,205 after a manual data toggle. A second unplugged recovery test restored a deliberately removed developer image and delivered a verified tap without a manual recheck. These results are specific to a previously prepared device.

The 1.0 (14) archive contains one app and one packet-tunnel extension. No test runner, pairing file or developer disk image ships inside it. Simulator screenshots in the README use the real views with a local test model. They do not establish TestFlight control, approval, or compatibility with a never-prepared phone. Verify those separately.
