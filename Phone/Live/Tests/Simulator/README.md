# Mobile Dive answer smoke test

Run this harness against a local Mobile Dive checkout on a Mac with Xcode, the Metal Toolchain, the iOS 27.2 simulator runtime, the iPhone 18 Pro simulator profile, XcodeGen and Python 3. It creates a new simulator and a unique test application. The app uses random, disposable in-memory key material. No Apple development account or physical device is needed.

From the repository root, run the following command. Change the script path if you copied the harness elsewhere.

```sh
bash Phone/Live/Tests/Simulator/run.sh "$PWD"
```

The first line reports a temporary results directory. The runner shuts down and deletes its own simulator on exit. The directory includes a copy of the tested source files, Xcode logs and results, screenshots, an event trace and a diff of the four test substitutions to Call.swift.

## What it exercises

- First launch, the Mac download step, its requirements, Developer Mode and returning to the start screen.
- The paired home screen and sharing information, voice glow control, in-call settings, opening and closing practice, and a 0 → 2 → 1 counter check.
- The **Mobile Dive** title stays at the top while ready and listening. The **Start Skydive** button appears below **Ready to talk** and returns after the call.
- The production SwiftUI Settings sheet, **Check connection**, notification toggle, centered answer and sheet, clear action and **End session**.
- The real iOS simulator permission dialog and notification system. XCUITest selects Allow only after checking the prompt names the QA app and concerns notifications.
- The production LiveLink TLS-PSK handshake, probe, reason byte, separate control and video connections, version negotiation, answer parser, UUID receipt and cleanup.
- The foreground reply appears in the app. Pressing Home prompts a second test reply while the app is in the background. The test checks the SpringBoard banner, asks iOS for the delivered notification and confirms the same answer is shown after returning.
- An initial manual probe returns ready. The next probe simulates a Mac with its manual viewer open. The app must show the correction before requesting microphone permission or opening the picker. A second blocked start reports a Skydive usage pause. On the next start, two probes report unavailable control. The test checks **Warming up** and then automatic recovery on probe six. The trace verifies that the microphone and picker were requested exactly once, after recovery.
- The peer sends invalid and early answers as negative controls. Only the two expected replies may receive acknowledgements. The diagnostic must show two replies and no answer text.

The test taps the idle orb after a blocked start, verifies the ready state and starts a new test only via the button. After clearing an answer the simulated Mac resets both encrypted streams, holds the pause for 4.4 seconds and sends Listening again. The test checks the disabled practice button, available End action, recovery, and absence of duplicate capture startup.

## Test boundary

The simulator app uses the repository’s existing LIVE_LINK_TEST endpoint on 127.0.0.1, bound to a random high port. Both endpoints run inside the QA app. The app labels this route Wi-Fi. This test provides no evidence of real LAN, Bonjour or cellular connectivity.

The test copies Call.swift and changes two LiveLink initializer calls to the test endpoint and one microphone permission call to a local test double. It also gives the unpaired launch a separate diagnostic filename. LiveLink.swift, LiveApp.swift, Setup.swift, SetupStep.swift, Canopy.swift, VoiceLight.swift, the VoiceGlowKit sources and notice, and Orb.metal are copied verbatim. Pairing, the Apple screen picker, the microphone and all video frames are replaced. The peer emits canned answers and readiness codes. It never invokes Skydive, CoreDevice, or the installed Mac companion.

The peer takes a short UIApplication background task to send a synthetic message and query its delivery after Home. This does not establish that a long real screen share will stay alive. Physical hardware is still needed to verify actual permissions, microphone and screen capture, device control, and Skydive’s generation of answers.
