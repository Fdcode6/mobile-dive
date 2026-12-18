# Mobile Dive release checks

Start from a clean checkout. The Mac build signs a clean staging directory and replaces its previous output only after validation. Set `LIVE_BUILD_DIR` to keep a separate build tree. Build without `LIVE_TARGET` and sign the companion and HAL driver with the same Developer ID Application team and secure timestamps. The Mac app uses the build host’s architecture. Label the download with the architecture printed by the check. The embedded driver contains both arm64 and x86_64 slices.

Run `python3 -B Phone/Live/Build/test_release.py` on macOS to exercise the release checks on synthetic packages. It simulates Apple trust results and uses a real local ZIP round trip. For a signed development pair use `sh Phone/Live/Build/check.sh`.

## Distribution

From the repository root, set `MAC` to the final `Mobile Dive.app` and `PHONE` to `Payload/SkydiveLive.app` extracted from the matching TestFlight IPA. A local development build or an unexported archive cannot stand in for the IPA. Keep the phone package private.

1. Run `sh Phone/Live/Build/check.sh candidate "$MAC" "$PHONE"`. This checks the [signing requirements](https://developer.apple.com/documentation/technotes/tn3127-inside-code-signing-requirements), runtime and timestamps, distribution entitlements, resources, driver factory and the three files the installer copies.
2. Follow [Apple’s custom notarization workflow](https://developer.apple.com/documentation/security/customizing-the-notarization-workflow/). Submit the final signed HAL payload first and review the result. Preserve its signed bytes. Then submit the containing Mac app, review its log for both binaries and staple the app. The check does not submit anything.
3. Run `sh Phone/Live/Build/check.sh public "$MAC" "$PHONE"` for ticket and execution policy assessment. To also generate a Mac-only ZIP, run `sh Phone/Live/Build/check.sh package "$MAC" "$PHONE" "./Mobile-Dive-Mac.zip"`. This mode requires a new file path, rechecks the extracted app and prints the ZIP’s SHA-256.
4. Test the actual downloaded ZIP on a clean Mac for every advertised architecture. With a real user approving prompts, install the bundled microphone, restart, pair, start and end voice, and confirm the previous microphone returns. Verify the TestFlight invitation and both download links independently. The local checks cannot establish those results.

## Mac-only notarization

For standalone Mac distribution, use a new build directory and leave `LIVE_TARGET` unset. The paired release checks above additionally require a matching iOS distribution export. The Apple notary service takes only the Mac software.

If no local Developer ID Application identity is available, use an authorized Xcode account for cloud signing. Archive the signed development app under `Products/Applications/Mobile Dive.app` in a macOS app archive. Export with `xcodebuild -exportArchive`, an export options plist specifying `method=developer-id`, `destination=export`, `signingStyle=automatic`, the app’s team ID and `stripSwiftSymbols=false`, and `-allowProvisioningUpdates`. Check the exported app and both slices of `Contents/PlugIns/SkydiveMicrophone.driver` for matching Developer ID signatures, hardened runtime and secure timestamps. Verify both executables have mode 755 and inspect `syspolicy_check notary-submission`.

Use `ditto -c -k --keepParent --norsrc --noextattr --noacl` to archive the exported driver. Submit via `asc notarization submit --file "$DRIVER_ZIP" --wait`. Fetch the acceptance log using `asc notarization log --id "$ID" --fetch` and match both signed code hashes. Leave the driver unchanged inside the app. Repeat for the whole app, then run `xcrun stapler staple "$MAC"` and `xcrun stapler validate "$MAC"`.

Make a new ZIP from the stapled app. After extracting that ZIP into a clean directory, verify the staple, deep signatures, driver notarization, `syspolicy_check distribution` and Gatekeeper’s `spctl --assess --type execute` result. Keep separate SHA-256 records for the uploads and the final ZIP. Changing anything signed requires new verification and may require new submissions.

## TestFlight and Mac updates

Keep the iOS marketing version at 1.0 for beta iterations. Increment the build number in both `iOS/project.yml` and `Build/Info.plist`. Upload the IPA to the existing app, select External Testing, provide current test notes, request beta review and verify approval in App Store Connect. Check the public group and [join page](https://testflight.apple.com/join/v1aUvTQM) before announcing. Approval time is up to Apple.

The Mac app embeds [Sparkle](https://sparkle-project.org/documentation/) from a checksum-pinned release. After pairing, release builds check every six hours by default and automatically download updates. The standard updater handles installation and relaunch. Check for Updates and Automatic Updates are in the application menu. The Apple signing identity and Sparkle signing key serve different purposes. The latter lives in the release user's login Keychain under account `mobile-dive.web.app`. Protect it with an encrypted offline backup. Never commit a private key or replace the public key for a normal release.

Use a new directory containing only the verified, stapled, versioned ZIP. Keep the name unique, for example `Mobile-Dive-1.0-11-Mac-arm64.zip`. From the project root run

```sh
sdk=$(sh Phone/Live/Build/sparkle.sh)
"$sdk/bin/generate_appcast" --account mobile-dive.web.app \
  --download-url-prefix https://mobile-dive.web.app/updates/ "$STAGE"
xcrun swift Phone/Live/Build/CheckUpdate.swift "$MAC/Contents/Info.plist" "$STAGE"
```

Never edit the signed XML. Copy the verified ZIP and appcast together into the site's `public/updates/`. Point both Mac links in `public/download.html` at the corresponding Vercel disk image. Preserve earlier release URLs. See the website deployment guide. Download the published XML and ZIP into an empty directory and repeat the verification with the downloaded app plist. Also validate Gatekeeper, the ticket and the privacy page. An older build without Sparkle needs a one-time manual install.

## Finder disk image

Use the verified Sparkle ZIP as the input so that initial installs and updates contain identical application code. The packaging tools run only on the release Mac.

```sh
tools=Phone/Live/Build/DiskImage
python3 -m venv build/dmg-tools
. build/dmg-tools/bin/activate
python3 -m pip install -r "$tools/requirements.txt"
sh "$tools/make.sh" "$ZIP" "$DMG"
sh "$tools/check.sh" "$DMG" "$ZIP"
asc notarization submit --file "$DMG" --wait
# Confirm Accepted and match the Apple log's SHA-256 to the submitted DMG before stapling.
xcrun stapler staple "$DMG"
xcrun stapler validate "$DMG"
sh "$tools/check.sh" "$DMG" "$ZIP"
```

For a local signing identity, set `DEVELOPER_ID_APPLICATION` to its name before packaging. The initial 1.0 build 11 DMG contains a cloud-signed Developer ID app and a stapled Apple ticket for the submitted disk image. The outer image has no separate Developer ID signature. Apple's [cloud signing guidance](https://developer.apple.com/forums/thread/799215) explains the distinction. An explicit primary-signature assessment on the container therefore reports no usable signature. Always verify the copied app itself and the notarization ticket.

Keep the .app filename unchanged. Adding Finder metadata to hide the extension breaks strict signature checks. Compare the hosted file to the **post-staple** checksum and verify a normal Chrome download opens the drag-to-Applications window. See [hosting steps](../../../Website/README.md).
