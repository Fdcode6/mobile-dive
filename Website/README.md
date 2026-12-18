# Mobile Dive

The production site is [mobile-dive.web.app](https://mobile-dive.web.app/). Firebase Hosting publishes only the static files in `public/`. No build step is required. The WebP, JPEG and MP4 files in that folder are ready to serve.

## Download destinations

The [home page](https://mobile-dive.web.app/) stays waitlist-only. [Get Mobile Dive](https://mobile-dive.web.app/download) offers iPhone and Mac previews, device handoff and a short setup guide. The apps use `/download#mac` on iPhone and `/download#iphone` on Mac. [Privacy and control](https://mobile-dive.web.app/privacy) explains the data flow and how to disconnect.

The device selector reads the links in `public/download.html`. The Mac buttons point to the versioned DMG on the [Vercel download site](https://mobile-dive-downloads.vercel.app/). The signed Sparkle feed and ZIP stay on Firebase. Firebase Spark rejects DMGs, so keep them outside the Hosting public folder.

## Publish a new installer

1. From a fresh checkout run `sh verify.sh` in this folder **before** bumping versions. It restores earlier public artifacts from both hosts and verifies the hashes. Never deploy from an incomplete checkout.
2. Follow the [release checklist](../Phone/Live/Build/RELEASE.md). Place the new signed appcast and ZIP in `public/updates/` and the corresponding stapled DMG in `installers/`. Use matching filenames apart from the extension. Keep all earlier ZIPs and DMGs. Update the two Mac URLs and advertised file size in the HTML and JS.
3. Append hashes with `(cd public/updates && shasum -a 256 "$ZIP_NAME") >> SHA256SUMS` and `(cd installers && shasum -a 256 "$DMG_NAME") >> SHA256SUMS`. Run `sh verify.sh` again and check the old hashes remain unchanged.
4. Stage only public installer files in a new empty folder with `python3 installer-site.py "$STAGE"`. Inspect the Vercel target with `vercel project inspect mobile-dive-downloads --scope pallav-agarwals-projects`. Deploy from that staging folder with `vercel deploy --prod --scope pallav-agarwals-projects --project mobile-dive-downloads`. Verify the public DMG hash before deploying Firebase Hosting below. Never deploy this repo root to Vercel.
5. Test the production download in Chrome and check both device handoff links. Keep the main website waitlist-only until launch.

## Waitlist

Open the [waitlist in Cloud Firestore](https://console.firebase.google.com/project/mobile-dive/firestore/databases/-default-/data/~2Fwaitlist) with a project member account. The collection appears once the first person joins. Each document holds the normalized email and the server time of its latest request. The document creation time records the initial signup.

Firestore rules validate the fields and require the lowercase email's SHA-256 digest as the document key. This keeps repeated submissions in one record. The address is stored in readable form for the owner. Anonymous web visitors can submit a valid address. They cannot list, fetch or delete records, change another address, or add arbitrary fields. Server-side invite delivery and email verification are outside the signup flow. The page uses a honeypot and Firestore validation, without a captcha or an IP-based rate limit.

## Local preview and publishing

Run the following command from this directory to view the site at http://127.0.0.1:8878. The waitlist form validates addresses locally and skips submission outside the production hosting origins. Use a made-up address such as `preview@example.com` in local tests.

```sh
python3 -m http.server 8878 --directory public --bind 127.0.0.1
```

Deploy with an authorized Firebase CLI session. For changes confined to the website, use only the hosting target.

```sh
sh verify.sh && firebase deploy --project mobile-dive --only hosting
```

If you modify the Firestore rules, deploy those separately with `firebase deploy --project mobile-dive --only firestore:rules`.

## Art and social assets

The site uses the graphite device mark from `art/Icon.svg`. Its device screenshots use demonstration data. The homepage and download page share a 1200 × 600 X card and a 1200 × 630 Open Graph image. The waitlist share menu offers a 30-second H.264 MP4 with sound as a separate download. Social apps choose which preview to show.

Run `node art/orbit.cjs` to render the wireframe backdrop. With Chromium and Playwright installed and the preview on port 8878, run `node art/card.cjs` to render both share images. Keep the Figtree and Anybody license in `public/OFL.txt`. The 720p web clip is an encode of the separate Mobile Dive launch film. The film package includes source, audio and higher resolution exports.
