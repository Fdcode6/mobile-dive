# Can the phone start its own control connection?

## Findings from December 18

A fresh connection and a handoff are separate experiments. Build 10 retained an Apple tunnel across the original switch to 5G, then lost it after an idle period. See [the device log summary](../../../field-notes.md#build-10--later-failure-after-idle-time-on-cellular). During the later investigation the paired phone responded to Tailscale while its last confirmed RemotePairing endpoint refused connections on both Tailscale IPv4 and IPv6. The Mac reported no new connection during 48 samples spanning 143 seconds. No device restart, re-pairing or input was attempted. This does not identify which component sent the refusal or guarantee the port stayed constant. The phone was unavailable in Xcode.

The Mac's [connection implementation](../../../Vendor/RoamRun/RoamRunDevice/src/lib.rs) uses two connections. First it verifies the already-paired peer through RemotePairing. Apple then assigns a second endpoint for the authenticated tunnel. The remote media link authenticates the two Mobile Dive apps separately. Working audio, a reachable VPN peer or a successful TCP connect alone cannot substitute for either Apple step.

## Physical test on iOS 27.3

A temporary development app used this diagnostic on an iPhone 18 Pro alongside Mobile Dive build 10. The labels reflected the network state selected by the tester. The app stored only the outcome labels, which we verified from its container before uninstalling it.

| Origin | iPhone network | Fresh greeting |
| --- | --- | --- |
| Dive Check on the phone | Wi-Fi | Both local IP families connected, then closed |
| Dive Check on the phone | 5G | Both connected, then closed |
| Dive Check with nearby discovery | Cellular, Wi-Fi disconnected | Both connected, then closed on two attempts |
| Paired Mac over Tailscale | Cellular | Connection refused |
| Paired Mac over Tailscale | Back on Wi-Fi | Valid Apple handshake response |

The Mac received a reply with the same greeting bytes and parser as the app. This makes a malformed greeting less likely. The phone's local connections closed before a usable response. This does not establish the cause of closure. The Mac's existing control session recovered after a two-second interruption without incrementing its connection count. That is a successful handoff, not a fresh tunnel.

## Private experiment

This directory is excluded from normal app builds. To run the synthetic tests on a Mac and generate a disposable iOS development project, run these commands at the root of this checkout.

```sh
sh Phone/Live/Tests/Cellular/test.sh
sh Phone/Live/Tests/Cellular/build.sh
```

The second command prints a temporary project path. It builds the standalone Dive Check app by default. To sign it using a local development profile, supply `LAB_TEAM` and a separate `LAB_BUNDLE_ID`. The script never installs or uploads. Open Dive Check, choose the button that matches the network state, and keep it in the foreground. If iOS asks for Local Network access during nearby discovery, repeat the trial after approving. Uninstall the temporary app after testing.

For the integrated panel only, use `sh Phone/Live/Tests/Cellular/build.sh --in-app`. That variant shares the Mobile Dive app ID, so installing it would replace the existing copy. Its panel is under Settings → Control diagnostics.

In both variants, each manual test sends only the ordinary first handshake message from the pinned [idevice implementation](https://github.com/mh-mobile/idevice/tree/89cdb2409643deabab99999286b4c4d091c7c068/idevice/src/remote_pairing) to this phone's two loopback addresses at port 49152. Recheck the port against the Mac on Wi-Fi after a reboot before interpreting a negative result. The test never sends a proof, starts pairing, transfers a key or opens a tunnel. It discards the response. The second button briefly enables [Apple peer-to-peer discovery](https://developer.apple.com/documentation/technotes/tn3151-choosing-the-right-networking-api) for the existing Mobile Dive Bonjour service. It creates no hotspot and needs no new entitlement. This is an experiment in radio state, with no evidence yet that it changes RemotePairing availability.

| Trial | What to check |
| --- | --- |
| Unlocked and on the Mac's Wi-Fi | Run the local check with the Mac connected. This controls for iOS refusing all self-connections even when external control works. |
| Cellular only, Wi-Fi off | Run the local check again. Record both family outcomes and the Mac's connection count. |
| Cellular data, Wi-Fi on but unassociated | Run the baseline, then the nearby discovery check. Watch for an independently verified fresh connection on the Mac. |
| Another trusted network or hotspot from a second device | Keep Tailscale active. Check whether the Mac opens a fresh session when the phone associates, even on a different LAN. |

For each observation also check the Mac's `iphone status --json`. Require a new connection count, `travel_ready: true`, and a successful harmless device operation before declaring a cold start. A resumed tunnel or handshake alone is inconclusive. Record only timing and statuses. Testing the Developer Mode screen separately with a user present can help isolate service availability. No such phone-side test was confirmed during this investigation.

## Decision

- **If the phone gets a valid response on cellular**, test a paired, phone-initiated path in a private build. Keep Apple's existing verification and the Mac's pairing key. Bind it to the existing authenticated session and just the two Apple-negotiated connections. Never offer an arbitrary destination proxy. Verify the second connection and reject phone input until control is authenticated. Stop on permission failure. Review distribution constraints before any TestFlight change.
- **If the phone connects but immediately resets**, further TCP retries are weak evidence. [A field report](https://github.com/jkcoxson/LocalDevVPN/issues/31) saw loopback TCP connect on iOS 27. [A separate study](https://github.com/barismd/BariStore/blob/main/docs/pairing.md) observed protocol resets. Neither tested this phone.
- **If a separate Wi-Fi network succeeds**, document it as the practical travel option. [Another project's trials](https://github.com/Pendia/Omarchy-Apple-Dev/blob/main/docs/OVER-TAILNET.md) support this route. [Apple's own setup](https://developer.apple.com/documentation/xcode/managing-your-simulated-and-physical-devices-in-device-hub) uses the same Wi-Fi for discovery.
- **A local VPN is a poor first choice.** [Tailscale](https://tailscale.com/kb/1105/other-vpns) documents the single-VPN conflict on iOS. [Pinky's proof of concept](https://github.com/DIYgod/pinky/blob/main/docs/notes/standalone-phone.md) needed Wi-Fi for local control. [SideStore's cellular refresh](https://github.com/SideStore/SideStore/issues/1505) involves toggling data, unsuitable for a continuous voice connection. On-device developer protocols also warrant [App Review](https://developer.apple.com/app-store/review/guidelines/#software-requirements) evaluation.
- **Fallback:** Offer a clearly labeled, opt-in guidance session over the existing screen and audio link. Keep iPhone inputs disabled while offline and never queue actions for later. Use the existing Answer channel to show the next step. This would require a separate permission flow because Skydive could still interact with the Mac.
