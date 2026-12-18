# Mobile Dive media transport

The iPhone initiates two encrypted connections to Mobile Dive on the paired Mac. Apple device control runs on an independent CoreDevice tunnel. Both must work for an interactive voice session.

| Purpose | Route | Authentication |
|---|---|---|
| Screen, microphone, status and replies on Wi-Fi | Bonjour `_mobiledive._tcp`, TCP 8423 | Both channels require a matching TLS pre-shared key and session ID. |
| Optional remote media | Tailscale IPv4, TCP 8422 | Same TLS handshake, both endpoints bound to their configured addresses and Mac filtering on the paired phone’s source IP. |
| Device input and manual viewer | Apple RemotePairing, normally TCP 49152, then the negotiated tunnel | Verify the pinned Apple device key on each new connection. |
| Legacy dictation shortcut | Tailscale IPv4, TCP 8421 | Same-account identity check, paired peer address and one-time signed challenge. The HTTP receiver stays off in Wi-Fi-only mode. |

## Discovery and migration

The Wi-Fi QR record uses `nearby` for both address fields. The app discovers the server by an opaque service name derived from the media key. The name is stable across address changes. The QR parser rejects arbitrary hostnames, mixed address modes and raw LAN addresses. For local availability the Mac checks the Bonjour registration as well as the listening socket. An outstanding Local Network permission prompt can leave a socket open without an advertisement.

A remote record has two distinct IPv4 addresses in `100.64.0.0/10`. When enabled, the client tries the VPN first. It can fall back to Bonjour before sending a channel hello. An established call never silently switches routes or restarts capture. Enabling remote access requires rescanning the updated code so the iPhone receives the remote addresses.

The Mac derives a 32-byte media key using HKDF-SHA256 with the Apple pairing material, original versioned salt and two stable identifiers. Older records retain the original Tailscale IDs. New local pairings generate IDs at setup. Changing the remote route preserves these inputs. The QR code contains the media key, Mac name and route details. Keep it private. The Apple control key stays on the Mac.

For control recovery the Mac can use the verified PIN exchange address, the last known local endpoint, a matching Apple `_remotepairing._tcp` announcement or the authenticated media peer as a hint. The discovery code checks the TXT identity tag against the pairing’s `alt_irk` and restricts LAN candidates to directly attached networks. The control tunnel must still pass Apple PairVerify. A replayed Bonjour record cannot grant control by itself.

## Authentication and framing

1. Configure callbacks before `start()` and retain the link through `onEnd`. The link uses a serial queue. Avoid blocking it on rendering or permission prompts.
2. Network.framework uses [Apple’s pre-shared key API](https://developer.apple.com/documentation/security/sec_protocol_options_add_pre_shared_key(_:_:_:)) with TLS 1.2 PSK AES-128-GCM. Both peers check the negotiated suite. Static PSK mode alone has no forward secrecy.
3. The client sends one channel byte (0 for audio and control, 1 for video) and a random 16-byte session ID shared by the channels. The Mac accepts one of each on the same route with matching IDs, then echoes the channel byte. Both sides wait for the pair before opening the media queues.
4. Each application frame starts with a kind byte and a three-byte big-endian payload length. Video is limited to 4 MiB, audio to 64 KiB and status to 8 KiB. Keyframes normally carry HEVC Annex B with complete parameter sets. JPEG keyframes provide independent pictures during encoder recovery. Discard HEVC deltas until a fresh HEVC keyframe arrives.
5. Types 254 and 255 carry an opaque eight-byte ping and its echo. Both channels have liveness checks. Hang up with `stop()`. Create a fresh link for another session.

## Travel startup

Build 10 requests an eight-second TCP keepalive on the paired Apple tunnel only for the Tailscale IPv4 range. It preserves system retransmission limits. While the travel tunnel is idle the Mac checks Apple service reachability about every 15 seconds. A remote preflight also requests an up-to-date check. This adds a small amount of background network traffic and may cost battery on cellular.

A phone that reaches the Mac can still lack a working Apple control connection. On a control reconnect response, the iPhone repeats only the authenticated preflight, with a 1.2 second delay and an overall 18 second deadline. Cancelling invalidates the request ID. Setup, permission, account and busy errors are terminal. Once sharing starts, a separate 13 second preparation window can retry control verification before creating the viewer. No command or microphone prompt is replayed.

TCP keepalives cannot force the iPhone to expose its pairing service, or reopen an Apple tunnel that iOS terminates. During a handoff keep the existing process running and the same verified peer selected.

## In-call recovery

Build 9 negotiates recovery inside the authenticated control channel via `resume-media-v1` and `resume-media-ok-v1`. Both peers must opt in. A missing audio stream blocks input at 650 ms and a missing display blocks it at four seconds. The Mac detects these gaps on its timer and before accepting another media sample. A transport error or an unanswered heartbeat on either stream can also start recovery.

- Discard both streams and unsent buffers. Keep the existing capture, viewer, Skydive session and Apple tunnel. Invalidate input tickets before checking that tunnel. A previously dispatched action may already have happened.
- Retry the two encrypted connections for up to 15 seconds with increasing delays capped at 1.5 seconds. The original network path stays pinned. The Mac accepts resume tags 3 and 4 only during recovery, with the same session ID, paired key, route and source address. A fresh listener cannot start a call from a retry.
- Reset the decoder, request a new keyframe and wait for a displayed frame less than a second old, microphone signal and at least 200 ms of continuous fresh audio. Check the retained Apple control session and Skydive voice availability before enabling input. A successful handshake alone is insufficient.
- An explicit end cancels local retries. If the peer cannot receive the end frame, it remains blocked until its deadline. Closing the picker, ending capture, device lock, consent loss and quota stops never authorize a new session.

## Check connection

**Check connection** and the start button use a single authenticated TLS connection before the iPhone requests microphone access or presents the screen picker. The client sends channel byte 2 and a fresh session ID. A build 3 or newer server returns byte 2 followed by a readiness byte. A build 2 server closes after the first byte, which the new client treats as reachable with readiness unknown. A build 2 phone reads the first byte and closes normally. Use matching app versions for the full check.

A probe reports a locked Mac, an open viewer, other work, a missing microphone driver or Accessibility permission, a revoked control pairing, or a pending connection. The Mac may refresh the paired Apple control route using the authenticated app address as a discovery hint. It sends no taps, creates no viewer, and does not switch audio inputs or launch Skydive. The normal call checks still run after the user opts in. Readiness is a point-in-time result. It cannot establish Skydive sign-in, availability or permission to capture the iPhone.

Build 4 also checks for an active Skydive task or a visible usage pause in the signed app’s launcher. The check looks for the Usage label, never a draft or the text of an answer. It passes a status code to the phone, not the numerical allowance. A low remaining percentage alone does not block starting. If a pause appears during startup or a session, the app ends sharing and directs the user to the prompt. The app never continues a paused task on its own.

The Mac status fields `wifi_listening` and `remote_listening` identify the active media listeners independently. A pending Local Network request must not be reported as a working Wi-Fi listener. A usable VPN route keeps `live_listening` true without hiding the Wi-Fi issue under **Away from home**.

## Answers and receipts

The iPhone advertises `answers-v2` on the authenticated status channel. When supported, the viewer’s **Send answer** emits an answer frame containing a 36-byte UUID string followed by up to 4,096 bytes of UTF-8. The phone accepts answers during a live call, rejects empty or invalid text and treats the body as display text only. It stores the latest answer in memory and replies on the status channel with `received:` plus the matching UUID.

The Mac displays **Received on iPhone** only for a matching receipt. After five seconds without one it displays **Delivery unconfirmed**. Avoid automatic resends. A receipt confirms the app accepted the text. It says nothing about whether a person saw it or whether the answer was accurate.

## Backpressure and verification

The link sheds old queued PCM and keeps up to five pending video units, bounded to 4 MiB total. A gap drops dependent frames and asks the encoder for a fresh keyframe. TCP buffering can still add latency. Check media freshness before dispatching input.

`onMetrics` reports payload bytes, dropped frames or buffers, and control-channel round-trip milliseconds once a second. These measurements exclude gesture-to-display latency. The transport does not record payloads.

Run `sh Phone/Live/Shared/Tests/test.sh` from the repository root. The test-only transport binds IPv4 loopback on a random high port. Tests cover configuration, migration, invalid keys, both channels, a large payload, replies, receipts, keyframe requests, graceful end, overload and a stalled peer. `make phone-test` also checks signed discovery fixtures, address filtering and HTTP isolation. Physical devices are needed to verify Bonjour permissions, speech, input and handoffs.

For an opt-in local integration test run `sh Phone/Live/Shared/Tests/bonjour.sh`. It announces an ephemeral service with a random key and checks an authenticated probe followed by both channels and a matching answer receipt. Both test endpoints run on the same Mac. No real pairing, media or input is used.

## Display budget

The live iPhone capture requests an even portrait size within 804 × 1920. For a 1206 × 2622 display the target is 804 × 1748. iOS can supply callbacks faster than needed, so the encoder drops surplus callbacks before compression and targets 15 fps and 1.6 Mbit/s HEVC. Keyframe requests can go through immediately. The software JPEG fallback has a 160 ms minimum spacing. These are targets, not measured network consumption. Microphone conversion remains independent. The separate CoreDevice manual viewer decodes interdependent frames in order and converts only the latest frame for presentation at up to 20 fps. The phone controls that stream’s source rate.
