# Continuous Skydive voice from iPhone

**Recommendation · [Device test results](#live-comparison-on-december-18)** · Use iOS ScreenCaptureKit for live voice and keep CoreDevice for input. Direct screenshots also worked with the mic. [Mobile Dive](Live/README.md) now implements full-display sharing. See the [later end-to-end results](field-notes.md#native-voice-results).

## Live comparison on December 18

One iPhone 18 Pro, iOS 27.3, macOS 27.2.1, Xcode 27.3. The paired control link used Tailscale over Wi-Fi. The temporary Voice Lab app measured signal levels and frame counts in memory. A moving test pad counted real touches. The Mac probe used a separate verified connection to the same paired device and only tapped a matching test pad. We removed the app afterward and verified that the original service was ready, idle and still on its first connection.

| Screen source | Observed with the built-in mic | Decision |
|---|---|---|
| CoreDevice live video | Starting the mic first caused both the normal audio-first stream and a video-only variant to fail with a mic/camera conflict. Starting the normal viewer first produced silent microphone buffers. | Keep this for dictation after mic release. Avoid it for continuous voice. |
| Direct CoreDevice PNGs | All four taps landed while the mic continued delivering signal. Median fetch plus decode was 268 ms across 12 images in three repeat runs. | Useful for a low-friction mode with slower visual feedback. |
| iOS ScreenCaptureKit | 2,218 screen callbacks at 1206 × 2622 in about 58 s, 2,514 of 2,514 mic buffers with signal, both test taps landed. Sharing and mic continued across a switch to Calculator and back. | Best candidate for responsive voice control. Requires the user to approve sharing. |

**Measurement boundary.** This tested coexistence on the phone and real Mac-to-phone input. ScreenCaptureKit frames and mic samples were counted locally. The app sent neither to Skydive. It wrote only metrics. No recording, transcription, visual content check of the shared frames, end-to-end latency measurement, or cellular media test was performed. A signal means the peak exceeded 0.000001 of full scale. It does not establish speech intelligibility. The test app starts manually without an App Intent.

### What the order of operations changed

- With the mic off, the default stream and the video-only variant delivered 215 and 205 compressed frames respectively in about 5.5 s each. With the mic on, the phone refused the first at audio start and the second at video start. Removing the audio request did not solve the conflict.
- Starting the installed viewer first yielded 662 displayed frames over 23 s. When the user started the mic during viewing, 268 consecutive audio buffers measured below threshold while the user reported silence or error. This continued through the last reading about 18 s after the viewer closed. We excluded the first partial bucket, which contained residual samples from the preceding screen-share test. The viewer can retain its stream briefly after close. Check real signal after switching modes and offer a deliberate restart if needed.
- During the earlier mic-first session, 632 of 632 measured mic buffers had signal. The installed viewer’s automatic fallback displayed just four frames during a five-second observation. It tries a stream before the PNG and sleeps 400 ms between reads. Avoid that fallback in a dedicated voice mode.

### How the screenshot path performed

The probe called `rr_device_screenshot` directly and enabled `rr_device_bare_inputs`. It decoded each native PNG immediately, then checked the pad before any tap. Four short bursts each stopped on the first post-tap frame when the strict color check no longer matched. The app independently logged each touch. Its next pre-tap check succeeded. These short runs do not establish sustained throughput.

After the first burst, the three repeat bursts totaled 1,544,052 bytes across 12 frames. Median fetch was 245 ms and median decode and pad verification was 21.5 ms. They delivered 1.9–2.5 images/s including one cold input per burst, with 2.0–2.5 Mbit/s of PNG payload on this simple screen. A detailed photo could cost much more. Each new connection had to initialize the input path. The 485–754 ms first-tap acknowledgment times do not predict warm input latency.

### What the screen-sharing path proved

The test used `SCContentSharingPicker`, microphone enabled, app audio off and separate screen and mic outputs. Voice Lab counted a median of 27 screen callbacks per one-second foreground bucket. On the switch to Calculator it saw a burst, then about one per second as the display settled. All 309 mic buffers in the seven background buckets around Calculator contained signal. The moving pad registered both taps while sharing, with no mic interruption. The Mac used a direct PNG solely to verify the target before each tap. Production should use the received video frame instead.

Frame arrival varies with motion. Check the control link and capture health separately from visual changes. Treat disconnection, rotation, an interrupted capture or an unconfirmed action as reasons to suspend input. Require a fresh view before resuming. Do not assume a quiet screen disconnected or guarantee 60 fps.

## Original design goals

Hold the Action Button on an unlocked iPhone. Approve sharing the display with the microphone enabled in Apple’s picker. Feel a short pulse when Skydive is listening and can see the phone. Open another app and talk naturally. Say “Open Calculator and do 47 times 29,” then “Actually, change 29 to 30” while it works. Follow up with “Now divide that by three.” The final display should read **470**. The test passes only if the phone actually shows the changes in one voice session.

Show **Connecting**, **Listening**, **Paused** or **Disconnected** in a Live Activity with a prominent End control. A second Action Button hold should end the session. Keep one-shot dictation available as a separate shortcut. The picker is a deliberate consent step for full-screen sharing. A one-hold mode without the picker is a separate experiment below.

## Split the work between devices

| Direction | Proposed path |
|---|---|
| iPhone → Mac | A small iOS app uses ScreenCaptureKit to send screen frames and microphone samples over an authenticated connection inside Tailscale. Leave app audio off. |
| Mac → Skydive | Render frames in the existing large iPhone window. Send the voice track to a virtual microphone. Start Skydive’s native voice session once. |
| Mac → iPhone | Send taps, swipes and keys through the existing paired CoreDevice connection with its display stream disabled. |
| Feedback | The user sees changes directly on the phone. Return session state separately. If Skydive emits useful spoken responses, test a Skydive-only return audio track. |

[OpenAI documents real-time speech and interruption](https://learn.chatgpt.com/docs/features/skydive). The installed Skydive build 26.1216.1002597 exposed an enabled **Session → Start Voice**. The desktop CLI’s text flow in `Sources/Session.swift` deliberately stops voice when it opens a composer. The phone service also closes the window on the first title reply. A voice session needs its own lifecycle, with one window and one voice connection spanning multiple actions. Do not run the text command per utterance or watch a title to decide when to hang up.

**Why change the screen source?** [Apple documents camera and microphone conflicts in Device Hub](https://developer.apple.com/documentation/xcode/interacting-with-your-app-in-device-hub). The [upstream experiment](https://github.com/mh-mobile/RoamRun/blob/4be01ce4711f9067368de9c8833da6fcf1a2d00d/docs/sound-while-looking.md) also saw silent dictation with video alone. Starting a microphone app next to the current viewer risks silent audio or a refused stream. Let iOS own both capture sources.

[Apple’s iOS 27 sample](https://developer.apple.com/documentation/screencapturekit/capturing-screen-content-on-ios) supports full-display sharing across apps using the system picker, the `screen-capture` and `audio` background modes, and an active `AVAudioSession.playAndRecord`. Request microphone permission with a clear purpose. Respect the picker’s microphone choice. Ending system sharing must stop the whole session.

## What we checked locally

| Probe | Result and limit |
|---|---|
| iOS SDK | Compiled arm64 iOS 27 objects with Xcode’s 27.3 SDK for picker presentation, the mic-enabled filter, separate screen and microphone outputs, audio session activation and capture start/stop. Also compiled references to AudioRecordingIntent and Live Activity request/end. These are compile checks only. |
| Platform differences | The iOS SDK rejects the Mac’s `SCStreamConfiguration.minimumFrameInterval` and marks `captureMicrophone` unavailable. Check `filter.isMicrophoneEnabled` and attach the microphone output. Throttle at the encoder. |
| Mac audio | The installed Skywire Microphone exposes one input and one output at 48 kHz. Core Audio reports it eligible for default input. A mono PCM output queue bound to its output and returned the exact requested device ID. No queue was started. Its loopback, Skydive pickup, and any reply audio remain untested. |
| Driver-free test | A muted Core Audio tap scoped to the silent probe itself was added to a temporary aggregate. A second process discovered it in AVFoundation. It had one input stream, but Core Audio returned 0 for default-input eligibility with and without the Mac output as clock. Both temporary devices and taps were destroyed. The default mic stayed unchanged. |
| Input without the viewer | The fork’s Rust library exports `rr_device_bare_inputs` and `rr_device_screenshot`. The former still needs a C header declaration and Swift wiring. The [upstream device notes](https://github.com/mh-mobile/RoamRun/blob/4be01ce4711f9067368de9c8833da6fcf1a2d00d/docs/device-control.md) report working PNG reads and taps during mic use on another device. The lab verified taps in both modes using a test-only C declaration. The installed preview is unchanged. |

Skydive’s local build contains default-microphone observation and audio-device selection code. Treat the default mic as a working hypothesis until a live route test succeeds. [Core Audio taps](https://developer.apple.com/documentation/coreaudio/capturing-system-audio-with-core-audio-taps) remain attractive for narrowly capturing playback. Avoid promising a driver-free microphone. For distribution, evaluate a supported user-installed loopback or a signed driver of our own. Keep the installed third-party driver out of the package.

## Original prototype plan

1. **Prove Skydive hears the intended input.** With explicit user participation, preflight an idle Skydive, empty draft and unused virtual device. Save the current input, select the verified virtual device, confirm the route and start voice. Use a short, benign test phrase. Check a visible response and a correction. Verify whether Skydive speaks, shows text, or merely plays cues. Do not relay the entire Mac audio mix.
2. **Connect the shared screen and mic to the Mac.** Use the system picker and the iOS capture path described above. Feed a low-latency encoder, prioritize audio and discard late video. Reuse the Mac decoder where the format matches. Track orientation, scaling and cropping. Require a fresh image after geometry changes. Set bare input before the first action and after every link replacement. Never fall back to the normal stream mid-call.
3. **Evaluate an optional one-hold mode.** Use an [AudioRecordingIntent](https://developer.apple.com/documentation/appintents/audiorecordingintent) and keep its required Live Activity running. Pair once with the Mac. Send microphone audio and drive the viewer with direct PNG snapshots after actions, plus occasional refreshes. Use `rr_device_screenshot` directly. Both `liveStream()` and `look()` can start the conflicting stream. Measure frame age, data use and speech continuity. If responsive, this is the best one-hold option.
4. **Run the interruption test** on Wi-Fi, then over cellular with the existing tunnel retained. Test Bluetooth changes, screen lock, an incoming call, stop from iOS, dropped audio, frozen video, viewer close and Mac service termination. Check that the mic is restored and the next one-shot task still works. The [earlier 5G result](field-notes.md#results-and-limits-of-the-evidence) covered dictation. A working media link cannot repair a lost CoreDevice connection on cellular.

## Session boundaries

- Bind media to the paired peer and a short-lived authenticated session. Use separate audio, video and control channels with health checks. Keep audio and video in memory. Never store raw speech, frames or pairing keys in logs. Tailscale covers the device link. Skydive still processes the Mac display and microphone through its normal service.
- Before listening, verify both routes, show the phone window, and establish the phone-only task instructions. Validate that Skydive retains those instructions across turns. Window focus and prompts cannot enforce isolation from the Mac. Keep sensitive actions and all consent decisions with the person.
- Reject input on stale frames or loss of either connection. On stop, cancel any owned action, stop voice, close capture, end the Live Activity and restore the previous Mac input only if the bridge still owns the route. Include a watchdog for crashes and virtual mic removal. Changing the system input affects other Mac apps. Pause if the user changes devices. Never silently fall back to the room mic or auto-resume recording.
- Background listening consumes Skydive usage even during silence. Offer a visible idle warning and automatic end. Keep the paired control tunnel warm where possible. A voice session must always require a deliberate start.
