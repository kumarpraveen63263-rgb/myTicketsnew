# MyTickets

MyTickets is a Flutter demo for booking movies, events and Chennai Metro trips. The default build uses local catalogues, simulated payments and digital tickets. It works without accounts at external services. No money changes hands.

## Run the Android demo

Install Flutter with Dart 3.11.1 or later in the Dart 3 series, Android SDK tools and a compatible JDK. From the directory containing `pubspec.yaml` run

```sh
flutter pub get
flutter devices
flutter run
```

To build and install the evaluation APK on one connected device or emulator

```sh
flutter build apk --release
adb install -r build/app/outputs/flutter-apk/app-release.apk
```

The Android release configuration uses the debug signing key for evaluation. A store release requires a separate signing configuration. The Android demo uses core library desugaring for local notifications. For Firebase mode, regenerate lib/firebase_options.dart and supply android/app/google-services.json for your own project.

## Demo walkthrough

1. Skip or finish onboarding. Enter a fictional 10-digit Indian mobile number beginning with 6, 7, 8 or 9. Use `9000000001` and the displayed demo OTP `123456`. No SMS is sent.
2. **Movies** — Choose a now-showing film, theatre, date and time. Select up to ten available seats. Drag or pinch the map for more seats. Complete checkout within ten minutes of opening the seat map.
3. **Events** — Open an event, choose a category and adjust the ticket quantity with the plus and minus controls. The limit is ten tickets or the remaining category inventory, whichever is smaller.
4. **Metro** — Select two distinct stations, such as Chennai Central and Guindy. Check the route, set one to six passengers and review the group fare.
5. **Checkout** — Select a simulated payment method, optionally apply an eligible coupon, then tap **Demo pay**. The confirmation shows the saved amount and a demo QR code.
6. **My Tickets** — Tap the ticket icon on Home, the Profile entry or the confirmation shortcut. Select an upcoming ticket for details. **Cancel demo ticket** moves it to Cancelled, removes the QR and releases its local inventory. Refunds are simulated.
7. Close and reopen the app to check session and ticket restoration. Log out in Profile and sign in as `9000000002` to check account isolation. Use the first number again to retrieve its history.

## Pricing

Movie seats use the selected show's row prices. Event tickets use the category price multiplied by quantity. Both add ₹30 per ticket and 18% GST on the subtotal plus the fee. Discounts apply to the subtotal after tax is calculated. Values are rounded to paise. For example, two ₹999 event tickets cost ₹2,428.44 before a coupon and ₹2,028.84 with EVENT20.

Metro fares use the local station-count table multiplied by passengers, without fees or GST. Chennai Central to Guindy costs ₹30 per passenger. Tickets expire after 90 minutes.

| Code | Demo eligibility |
| --- | --- |
| FIRST100 | ₹100 off a movie if the user has no uncancelled movie bookings |
| EVENT20 | 20% off the event subtotal |
| METRO5 | ₹25 off a trip for at least five passengers |
| WEEKEND15 | 15% off a Saturday or Sunday movie subtotal above ₹300 |

Codes are case-insensitive, accept surrounding whitespace and are checked again at payment. One code applies per checkout. The sample catalogue and offer windows are generated on app startup.

## Architecture

Flutter screens and reusable widgets live in `lib/presentation`. GoRouter handles the tab shell and protected routes. Riverpod providers manage the active session, seat selection, checkout draft and ticket lists. Models, repositories and services in `lib/data` handle pricing, validation, inventory and Hive persistence. The demo stores each booking under its owner's ID and a unique checkout ID. Availability is shared locally across demo accounts. Older records lacking ownership are excluded from user history.

Firebase Auth, Firestore, Google Sign-In, Razorpay and TypeScript Cloud Functions are separate integration paths. The default `DEMO_MODE=true` uses offline authentication and skips the gateway. An explicit `--dart-define=DEMO_MODE=false` selects Firebase authentication and user-scoped Firestore history. This requires a configured project, enabled sign-in providers and matching Android signing fingerprints. Production checkout is blocked pending a trusted backend integration.

## Verification

```sh
flutter analyze
flutter test
flutter test test/demo_journeys_test.dart
npm --prefix functions install --ignore-scripts
npm --prefix functions run build
```

The Flutter tests cover OTP, session restoration, seat selection, pricing, coupons, payment rejection, duplicate submissions, capacity, route calculation, cross-account isolation, Hive reopening and cancellation. The widget test drives all three checkout screens through confirmation and My Tickets. The TypeScript build checks compilation only. Functions target Node 18. No deployment is part of the demo.

## Limitations

- Demo phone numbers identify local profiles. Anyone with the same test number can access that profile on the device. Use fictional data only.
- Timetables, inventory, offers, fares and price comparisons are samples. There is no cross-device synchronization. Remote artwork uses placeholders offline. The map uses the local route view and station search without Maps credentials.
- Demo QR codes cannot grant venue entry or travel. The app has no production ticket scanner, real refunds or live payment processing.
- Production payment verification requires server-side Razorpay credentials, a separate QR signing secret and authoritative seat inventory. Payment capture, reconciliation, production refunds and deployment require separate integration and testing.
- Some account and support actions display informational messages. Ticket sharing uses the system share sheet. Tickets remain available inside the app.
