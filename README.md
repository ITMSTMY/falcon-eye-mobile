# Falcon Eye Mobile

Falcon Eye Early Warning System (FEWS) · عين الصقر للإنذار المبكر

Native Flutter app for iPhone and Android. The reference release and backend contract are Falcon Eye V4.9.18. The app uses the production palette and icon, with Arabic right-to-left and English layouts.

Owner: Tahseen M. Yaseen · © 2026 · All rights reserved.

Production: https://cyber-alert-global.onrender.com/

## Data and reporting

- The app reads `GET /api/alerts` and checks `meta.scope_version` before displaying records. All alert views and exports use today and the preceding two UTC dates from the server's qualifying `date` field. The historical `archive` field is excluded. The API is read-only for the app.
- Priority uses CVSS 9–10 or confirmed exploitation, ordered by exploitation, score, then date. The new exploitation filter uses `new_exploitation`. Executive reports use the separate `exploited` field. Pending means both CVSS and source severity are absent. Saudi CERT / NCA matches the exact source component.
- Vendor and product selections match a single affected pair. The dashboard deduplicates records by vendor, product, and advisory ID and counts product-family/day groups. The executive report uses all matching records and counts each matching vendor once per record. CSV and native print/PDF include the source-reported fields and snapshot metadata.
- Foreground refresh runs every three minutes and on resume. You can refresh manually. If a fetch fails, the native UI marks the failure and continues to apply the three-day window to the last available snapshot for that session.
- The website remains the entry point for account, administration, and commercial workflows. The native preferences screen links to the website.

## Push and sound

The iPhone target includes the APNs entitlement, requests alert and sound permission, and can register or unregister the device with APNs. A received push can refresh the live alert feed. The app displays Apple registration status and explains the current server delivery limitation.

Production's published push contract is browser Web Push. `GET /api/push/config` advertises VAPID, and the website sends a browser subscription with endpoint and keys to `POST /api/push/subscribe`. The website also has token-based test and disable operations. There is no native device registration contract exposed by that integration. The app keeps the APNs token out of logs and does not send it to the Web Push endpoint.

Server-originated background alerts require an owner-approved APNs sender and registration contract. The contract must support token rotation, deregistration, language, vendor/product filters, the existing critical/exploited modes, and audible preference. Background sound is set by the sender's APNs payload and governed by iOS. Verify delivery and sound on a signed physical iPhone once approved. While the app is open, its independent sound preference and test button use the bundled Falcon Eye tone. The tone follows the website rule for newly observed critical or confirmed-exploited records matching vendor and product selections.

## Verify and build

Use Flutter **3.38.5**. GitHub Actions is the primary build platform. The Linux workflow checks formatting, analyzes the app, and runs tests on pull requests. The iOS workflow is manually dispatched and stores an unsigned app ZIP for inspection. GitHub Support ticket **#5130659** tracks the existing macOS runner queue issue.

```sh
flutter pub get
dart format --output=none --set-exit-if-changed lib test
flutter analyze --no-pub
flutter test --no-pub
```

For a read-only contract check against a fresh response:

```sh
curl -fsS https://cyber-alert-global.onrender.com/api/alerts -o /tmp/falcon-eye-alerts.json
FALCON_LIVE_SNAPSHOT=/tmp/falcon-eye-alerts.json flutter test --no-pub test/alerts_test.dart
```

## TestFlight and App Store handoff

1. On a macOS runner with an App Store-accepted Xcode/iOS SDK, check the unsigned artifact first with `flutter build ios --release --no-codesign`. The project targets iPhone and uses the existing generated bundle ID `com.falconeye.falconEyeMobile`. Confirm ownership of that ID or select the owner's existing App Store bundle ID before signing.
2. In the Apple Developer account, enable Push Notifications for the confirmed App ID. Configure the owner’s signing team and matching provisioning profiles for Runner. Debug uses the development APNs environment. Profile and Release use production. Keep signing keys and credentials in owner-managed secret storage.
3. With signing configured and an unused build number, run `flutter build ipa --release --build-name 4.9.18 --build-number <number>`. Validate the archive and confirm the signed entitlements, bundled privacy manifest, and App Store icon. The unsigned GitHub artifact cannot be submitted.
4. Verify the Arabic and English layouts, live fetch and error states, source links, report sharing and printing, notification permission, and audio on a physical iPhone. Test end-to-end APNs after the sender contract is available. Complete the App Store Connect privacy disclosures, screenshots, support details, and review metadata from the owner’s account. Upload, distribute through TestFlight, and submit for review only with owner approval.

## Android review build

The Android app shares the three-day V4.9.18 feed, filters, reports, and bilingual interface. It supports in-app alert audio, Android's CSV share sheet, and the system print dialog for saving PDFs. Android background push requires a separate sender integration.

```sh
flutter pub get
flutter build apk --release
```

Install `build/app/outputs/flutter-apk/app-release.apk` on an Android test device. The review build uses a local debug certificate. Google Play distribution requires the owner's production signing configuration.

## Account sign-in

The account screen supports existing usernames and verified email accounts.
Email registration and password reset appear when the server advertises
`email_auth`. The app keeps the authenticated session in memory. For local
review against an approved HTTPS staging server, build with
`--dart-define=FALCON_ACCOUNT_ORIGIN=https://your-staging-host`. The alert feed
continues to use the existing production URL.
