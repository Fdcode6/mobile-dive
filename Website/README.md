# Mobile Dive

The production site is [mobile-dive.web.app](https://mobile-dive.web.app/). Firebase Hosting publishes only the static files in `public/`. No build step is required. The WebP, JPEG and MP4 files in that folder are ready to serve.

## Download destinations

The [home page](https://mobile-dive.web.app/) stays waitlist-only. [Get Mobile Dive](https://mobile-dive.web.app/download) offers iPhone and Mac previews, device handoff and a short setup guide. The apps use `/download#mac` on iPhone and `/download#iphone` on Mac. [Privacy and control](https://mobile-dive.web.app/privacy) explains the data flow and how to disconnect.

The device selector reads the links in `public/download.html`. Update both copies of each link, including the no-JavaScript fallback. Preserve earlier ZIPs by keeping their hashes and filenames in `SHA256SUMS`. For a new release, copy the verified ZIP and signed appcast to `public/updates/`, then regenerate the manifest with `(cd public/updates && shasum -a 256 *.zip > ../../SHA256SUMS)` after checking that previous entries are intact. The signed XML is tracked. The ZIPs are restored from Hosting by `verify.sh` on a fresh checkout. Never deploy directly from an incomplete checkout, as Firebase replaces the site.

## Waitlist

Open the [waitlist in Cloud Firestore](https://console.firebase.google.com/project/mobile-dive/firestore/databases/-default-/data/~2Fwaitlist) with a project member account. The collection appears once the first person joins. Each document holds the normalized email and the server time of its latest request. The document creation time records the initial signup.

Firestore rules validate the fields and require the lowercase email's SHA-256 digest as the document key. This keeps repeated submissions in one record. The address is stored in readable form for the owner. Anonymous web visitors can submit a valid address. They cannot list, fetch or delete records, change another address, or add arbitrary fields. Server-side invite delivery and email verification are outside the signup flow. The page uses a honeypot and Firestore validation, without a captcha or an IP-based rate limit.

## Local preview and publishing

Run the following command from this directory to view the site at http://127.0.0.1:8878. The form writes to the live database, so use a reserved example.com address for tests and clean it up afterward.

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
