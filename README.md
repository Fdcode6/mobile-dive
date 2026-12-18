<p align="center">
  <img src="Phone/Live/iOS/App/Assets.xcassets/AppIcon.appiconset/Icon.png" width="78" alt="">
</p>

<h1 align="center">Mobile Dive</h1>

<p align="center">
  <strong>Talk to Skydive on your iPhone. Your Mac handles the taps, swipes, and typing.</strong>
</p>

<p align="center">
  <a href="https://mobile-dive.web.app/">Website</a> ·
  <a href="https://mobile-dive.web.app/download#mac">Download for Mac</a> ·
  <a href="https://testflight.apple.com/join/v1aUvTQM">Join TestFlight</a> ·
  <a href="Phone/Live/README.md">Setup guide</a>
</p>

https://github.com/user-attachments/assets/15baad3b-0065-44ff-857f-5a939783c87d

<p align="center"><a href="https://mobile-dive.web.app/mobile-dive.mp4">Watch the 30-second demo with sound</a></p>

## One conversation, across apps

Say **“Open Notes and make a gear list for tonight’s shoot.”** Then **“Add a spare battery.”** Then **“Check off the camera.”** Keep talking as you switch apps, or take over on the phone at any time.

Mobile Dive sends your screen and voice to your paired Mac. Skydive works in a live iPhone viewer, and the Mac sends controls back through Apple’s developer tools. You can also use the viewer manually or ask Skydive to send a written answer to your phone.

<details>
<summary><strong>See the current iPhone and Mac apps</strong></summary>

<p align="center">
  <img src="Website/public/ready-blue.webp" width="25%" alt="Mobile Dive on iPhone, ready to start Skydive">
  &nbsp;&nbsp;
  <img src="Website/public/viewer-blue.webp" width="46%" alt="Mac viewer with iPhone display, app switcher, typing, and answer controls">
  &nbsp;&nbsp;
  <img src="Website/public/session-blue.webp" width="25%" alt="The iPhone listening during an active voice session">
</p>

</details>

## Try the beta

You’ll need an **Apple silicon Mac** running macOS 26 or later with Skydive access in ChatGPT, and an **iPhone** running iOS 27 or later with Developer Mode enabled.

1. [Install both apps](https://mobile-dive.web.app/download). Start on the same Wi-Fi with both devices unlocked.
2. Choose **Pair iPhone** on the Mac. Enter the control code in iPhone Settings → Privacy & Security → Developer Mode. Then scan the private QR code with Mobile Dive.
3. Finish the Mac’s microphone and Accessibility checks. Close the manual viewer, tap **Start Skydive** on iPhone, enable the microphone, and choose **Share Entire Screen**.

Once you see **Listening**, try “Open Calculator and calculate 83 times 17.” Tap **×** to stop. You can also [set up the Action Button](Phone/Live/iOS/README.md).

**Away from home?** [Tailscale is optional](Phone/Live/README.md#away-from-home). A connection started on Wi-Fi can survive the switch to cellular. If it drops, you may need Wi-Fi again to restore control.

## Privacy and control

Skydive can see and operate **both devices**. Screen sharing includes visible notifications. Stop sharing before opening sensitive content. Mobile Dive sends media directly to the paired Mac over an encrypted connection. Skydive uses its own online service.

[Privacy](https://mobile-dive.web.app/privacy) · [Disconnect and remove the microphone](Phone/Live/Audio/README.md) · [Troubleshooting](Phone/Live/README.md#troubleshooting)

## Build from source

With Xcode 27, the Metal Toolchain, XcodeGen, and Rust 1.95 installed, run these commands from the repository root.

```sh
make live-mac   # Builds build/live/Mobile Dive.app
make live-ios   # Checks the iPhone build without signing by default
```

[Contributing](CONTRIBUTING.md) · [Device control](Phone/README.md) · [Media transport](Phone/Live/Shared/README.md) · [Security](SECURITY.md)

Mobile Dive is an independent project and is unaffiliated with OpenAI or Apple. Released under the [MIT license](LICENSE). Thanks to [RoamRun and iphone-control](Phone/Vendor/README.md), [VoiceGlowKit](Phone/Live/Design/README.md#voiceglowkit), and [Sparkle](Phone/Live/Build/Sparkle-LICENSE.txt).
