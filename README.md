# CoopIQ (Flutter)

Poultry and livestock health app for urbanmunda.com. Structure follows DawaMom:
Home, Ask (grounded chat), Diagnose (computer vision), Flock, Vet.

The Vet tab is a marketplace of independent vets: vets register and are approved by an
admin, farmers pick a vet or send a request to any available vet, the farmer pays the vet
directly and CoopIQ takes a commission from the vet's wallet. Sign-in is by a one-time code
sent by SMS, phone call or email. Setup steps are in `SUPABASE_SETUP.md`.

## First run

```bash
unzip coopiq_flutter.zip && cd coopiq
flutter create --org africa.coopiq --project-name coopiq .   # adds android/ and ios/, keeps lib/
flutter pub get
cp config/env.example.json config/env.json   # then fill in the Supabase URL and anon key
flutter run
```

## Platform setup after `flutter create`

iOS, `ios/Runner/Info.plist`:
```xml
<key>NSCameraUsageDescription</key><string>Take photos of droppings, birds and livestock for diagnosis.</string>
<key>NSPhotoLibraryUsageDescription</key><string>Choose photos for diagnosis.</string>
<key>LSApplicationQueriesSchemes</key><array><string>https</string><string>mailto</string></array>
```

Android, `android/app/src/main/AndroidManifest.xml`, inside `<manifest>`:
```xml
<uses-permission android:name="android.permission.INTERNET"/>
<queries>
  <intent><action android:name="android.intent.action.VIEW"/><data android:scheme="https"/></intent>
  <intent><action android:name="android.intent.action.SENDTO"/><data android:scheme="mailto"/></intent>
</queries>
```

## Where things live

- `assets/data/poultry_rag.jsonl`: the grounding file (105 passages). Retrieval is on-device (`services/rag_service.dart`), so the library and the offline chat fallback work without signal.
- `services/gemini_service.dart`: grounded chat and the image diagnosis call. Retrieved passages are passed in as context for both.
- `screens/diagnose_screen.dart`: the CV tab (camera or upload, subject picker, notes, result card, escalate to agrovet, history).
- `core/models.dart`: broiler vaccination schedule, taken from the grounding file.
- `core/theme.dart`: all colors. Replace with the exact hex values from the website CSS.
- `screens/auth_screen.dart`: sign in with a code (SMS, call or email), or email and password.
  `screens/onboarding_screen.dart` asks new accounts for a name and farmer or vet.
- `screens/agrovet_screen.dart` and `screens/vet_directory_screen.dart`: the farmer side of the
  vet marketplace. The vet side: vets get their own tabs (Home, Diagnose, Jobs, Money,
  Profile) instead of the farm tabs, chosen in `screens/shell.dart`. Those are
  `screens/vet_home_screen.dart`, `screens/vet_dashboard_screen.dart` (Jobs),
  `screens/vet_money_screen.dart` and `screens/vet_wallet.dart`, sharing their data through
  `core/vet_desk.dart`. Also `screens/vet_registration_screen.dart`.
  `screens/admin_screen.dart`: approvals, top-ups and commission.
- `services/market_db.dart` and `core/market.dart`: marketplace calls and models. The rules
  (who can accept what, commission, wallet limits) are database functions in
  `supabase/migrations/20261129000100_vet_marketplace.sql`.
- `supabase/functions/send-sms-hook`: sends sign-in codes by SMS or phone call through Twilio.
- `screens/records_screen.dart`, `core/records.dart` and `services/records_db.dart`: record keeping
  (farm spending and sales, vet earnings). `core/strings_translated.dart` holds the Nyanja, Bemba,
  Tonga and Lozi text, generated from first drafts for native speakers to review.

## Before shipping

1. The Diagnose tab uses a general vision model, not a trained classifier. To match how CaCx works in DawaMom, train or fine-tune on labelled droppings and livestock images, then implement the same `diagnose()` signature against that model (on-device TFLite or your API). Nothing in the UI changes.
3. Have an agrovet review the prompt in `diagnose()` and the disease list.
4. Nyanja, Bemba, Lozi and Tonga replies come from the model's own ability in those languages. Have native speakers check them.
