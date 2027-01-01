# Carta standalone (branch `claude/carta-standalone`)

This version of the app needs no Supabase, no PowerSync, no Carta server and no sign-in.

## How it works
| Feature | Standalone version |
|---|---|
| Sign-in | None. The first launch shows onboarding (city, tastes, budget, distance, optional Gemini key). |
| Storage | `carta_data.json` in the app's private folder on the phone. It holds the profile, saved plans, Wallet bookings, stop ratings, AI reports and the Gemini key. Uninstalling the app removes it. |
| AI planning | The app calls Google Gemini directly (`gemini-2.5-flash`, falling back to `gemini-2.5-flash-lite`) with **the user's own API key**. It makes two calls per plan: one to understand the request and one to build the plan. |
| Real places | Nominatim finds the area and Overpass lists up to 60 restaurants, cafés, bars and venues nearby. Gemini picks stops from that list, and matched stops get map pins. If OpenStreetMap is unreachable, planning still works without pins. |
| Follow-ups and Regenerate | Work as before. The plan's request context (area, date, budget, mood) is carried forward. |
| Learning tastes | Swipe ratings are stored on the phone, and the planner is told which places were liked or skipped. |
| Report AI content | The report is saved on the phone. If the app was built with `--dart-define=CARTA_REPORT_EMAIL=...`, an email to that address also opens with the reported text. |
| Delete data | Settings → "Delete all my data" erases the file and returns to onboarding. |

What was removed:
- the login screen and account deletion on a server;
- Supabase, PowerSync and `flutter_dotenv` (so `assets/.env` is no longer needed);
- live ticketed-event search (PredictHQ/Ticketmaster), because those keys can't be shipped in an app.

## Run it
```bash
cd UI/event-planner-master/mosaic
flutter pub get
flutter run                      # then paste a key from https://aistudio.google.com/apikey
flutter build appbundle --release --dart-define=CARTA_REPORT_EMAIL=you@example.com
```

## Before publishing this version on Google Play
- **Update the privacy policy.** It currently describes Supabase accounts and servers. For this version it should say:
  - data stays on the phone;
  - chat messages and the taste profile are sent to Google Gemini under the user's own key;
  - area names are sent to OpenStreetMap (Nominatim/Overpass).
- **Update the Data safety form** to match: no data is collected by the developer, but data is shared with Google and OpenStreetMap to provide the feature.
- **Users need their own Gemini key.** That's fine for testers, but a rough first experience for the public.
- The Gemini key is stored unencrypted in app-private storage. It's safe from other apps, but not on a rooted phone.
