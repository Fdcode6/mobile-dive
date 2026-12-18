# Skydive Microphone

Mobile Dive for Mac includes a Core Audio HAL driver named **Skydive Microphone**. It exposes one mono input and one playback endpoint at 48 kHz. Only the input can become a system default. The companion sends incoming phone PCM to that playback endpoint and Skydive reads it through the input. The driver has no network, filesystem or persistence code.

## Setup

Use the companion’s microphone install button when prompted. macOS requires administrator approval to place the signed bundle in `/Library/Audio/Plug-Ins/HAL/SkydiveMicrophone.driver`. Save any work involving sound first. Installation restarts Mac audio and may interrupt calls. If the device still does not appear, restart the Mac. The installer leaves existing copies untouched.

If the Mac already has a compatible Skywire Microphone installed, the companion can use it without running the Skywire app. The bundled Skydive device takes precedence. No third-party driver is shipped.

## During a call

The Mac input default changes for the duration of the call. Other applications that use that microphone can hear the phone. Close unrelated recording or conferencing apps first. The bridge rejects an already busy virtual device. Start Skydive only after the route is verified. When ending a call, stop Skydive voice before restoring the original input.

On normal shutdown the bridge restores the previous microphone if it is still available and Skydive still owns the default route. An application crash or disconnected source can leave the virtual input selected. Stop any active recording and choose your normal microphone in **System Settings → Sound → Input**. To remove the driver, quit the companion, select another microphone, remove only `SkydiveMicrophone.driver` from the folder above and restart the Mac.

## Developer checks

From this directory use `sh Tests/check.sh`. It builds the universal driver, verifies its signature, loads it into a test process, and checks the HAL interface and real-time audio path using synthetic samples. The Swift tests cover jitter buffering, drops, idle state and generation of the staged installer. These tests do not install the driver, start an audio device or change the system microphone.

Use `sh Driver/build.sh "$APP/Contents/PlugIns"` before signing the surrounding Mac bundle. Local builds use an ad hoc signature. For distribution, set `DRIVER_SIGN_IDENTITY` to the appropriate signing identity and sign and notarize the containing app. Test the installed driver on a clean Mac before release.
