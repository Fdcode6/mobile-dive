# Mobile Dive website

Static Firebase Hosting site for the iPhone beta. Run `bash Website/verify.sh` from the repository root. It checks local links and restores the hash-pinned legacy update for already installed desktop clients. The site does not advertise desktop downloads. Both old download URLs redirect to setup.

Preview with `python3 -m http.server 8916 --directory Website/public --bind 127.0.0.1`. Use the hosting emulator for clean URLs and redirects. The three preview screens come from the isolated simulator suite. The share card uses the same site layout at 1200 × 630. Instrument Sans is included under the SIL Open Font License.

For an authorized release, deploy only Hosting from this directory with `firebase deploy --only hosting --project mobile-dive`. Keep Firestore, waitlist records and rules separate.
