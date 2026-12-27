# Mobile Dive website

Static Firebase Hosting site for the iPhone beta. Run `bash Website/verify.sh` from the repository root. It checks local links, the rules the content security policy sets and the total size, and restores the hash-pinned legacy update for already installed desktop clients. The site does not advertise desktop downloads. Both old download URLs redirect to setup.

The pages are written by hand with Tailwind classes. The phone and its demo are in `src/site.css`. After changing a page or that file, build the stylesheet:

```sh
cd Website
npm ci
npm run css
```

Preview with `python3 -m http.server 8916 --directory Website/public --bind 127.0.0.1`. Use the hosting emulator for clean URLs and redirects.

`public/site.js` plays the demo as the page scrolls. Without JavaScript the first example shows its result, and with Reduce Motion every example does. The app pages come from the isolated simulator suite. The phones and landscapes are original 3D renders. Apple devices use their system font, others load Instrument Sans, included under the SIL Open Font License.

All Get the beta links point to `/waitlist`. Keep the public TestFlight invitation out of the site. The hosted form writes to `betaWaitlist`, separate from the original `waitlist`. Document IDs are SHA-256 digests of normalized email addresses. Firestore records the first signup as the document creation time. Duplicate requests refresh `lastRequestedAt` and cannot turn a previous no into a yes for `allowPallavNews`. Local and fork previews never write to production. The form collects requests only. It sends no mail.

Run `firebase emulators:exec --only firestore --project demo-mobile-dive 'node tests/waitlist-rules.mjs'` from Website with Java 21 available to check the write rules. The tests use the default emulator port, 8080.

For an authorized release, use `firebase deploy --only hosting --project mobile-dive` from Website. When the rules change, compare the active rules first, then deploy `--only firestore:rules` separately before Hosting. Never deploy test data.
