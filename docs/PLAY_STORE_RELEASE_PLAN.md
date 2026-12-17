# Carta — Google Play release readiness & plan

_Audit date: 2026-12-16. Scope: `UI/event-planner-master/mosaic` (Flutter app) and `carta_backend` (FastAPI)._

## Verdict: not ready yet

The app is feature-complete enough for a first release and the backend tests pass (14/14), but a
release build as configured today would either be **rejected by Play** or **not work on users' phones**.
Most fixes are small; the largest piece of work is securing the backend API.

## What was checked

| Check | How | Result |
|---|---|---|
| Store-rejection / secrets scan | `mobile-release-check` script over the repo | 1 high, 1 low (below) |
| Android config | Read `build.gradle.kts`, manifests, `pubspec.yaml` | Several blockers |
| Backend tests | `pytest tests/` with dummy env vars | **14 passed** |
| Backend auth | Read `app/api/routes.py`, Flutter services | No auth on API |
| Flutter build / tests | — | **Not run**: no Flutter SDK in this environment |
| Real device / release AAB | — | **Not done**: needs your machine and signing key |

## Status (updated 2026-12-16)

**Done in code** (branch `claude/relaxed-planck-6d0dw2`):
- Android: INTERNET permission, release signing from `key.properties` (`bundleRelease` fails without it),
  R8 on, target/compile SDK ≥ 36, app name "Carta", app ID **`com.joel01010.carta`** (iOS bundle ID too).
- Backend: Supabase JWT verification on all `/api/*`; user id from the token; per-IP rate limit;
  `DELETE /api/account`; `POST /api/report` + `ai_reports` table; fixed RLS insert policies that let any
  anon-key client write into other users' rows (`carta_backend/migrations/002_security_hardening.sql`). 46 tests pass.
- App: auth header with refresh-and-retry, Settings screen (privacy policy, sign out, delete account),
  report action on AI replies and plans, privacy link on login, release builds reject non-https `BACKEND_URL`,
  overflow fixes. `flutter analyze` clean, 7 tests pass (Flutter 3.50.3).
- Docs: draft privacy policy and account deletion pages (`docs/legal/`), Data safety draft
  (`docs/PLAY_DATA_SAFETY.md`), README release steps. Stray logs removed; `.mcp.json` token moved to env.

Also done (second pass): original app icon (adaptive + themed, iOS, web), Play icon and feature graphic
(`docs/store/`), store listing copy (`docs/store/listing.md`), finished legal pages with contact details,
`.nojekyll` for GitHub Pages, and a CI workflow (`tools/ci/ci.yml`) that builds the release app and the signed bundle.

**Still on you** (each needs your accounts or a permission this session doesn't have):

> Updated list: [`docs/RELEASE_CHECKLIST.md`](RELEASE_CHECKLIST.md) has these steps in order, with the database
> recommendation, and replaces the list below. Store screenshots are now ready in `docs/store/screenshots/`.

1. **Rotate the `AUTH_TOKEN` that was committed in `.mcp.json`.** The repo is public, so it is exposed in git history.
2. **Turn on GitHub Pages:** repo Settings → Pages → Deploy from a branch → `claude/relaxed-planck-6d0dw2`, folder `/docs`
   (switch to `main` after merging). Then check https://joel01010.github.io/Carta/legal/privacy-policy.html loads.
3. **Database:** "Joel01010's Project" didn't answer any query (even `select 1`) from this session. Check it in the
   Supabase dashboard (restart it if needed), then run `carta_backend/migrations/002_security_hardening.sql`,
   `003_saved_plans_bookings_ratings.sql` and `004_place_source_overpass.sql` in that order in the SQL editor,
   and paste `carta_backend/powersync_sync_rules.yaml` into the PowerSync dashboard (Sync Rules). Without 003, Save Plan fails.
4. **Install CI:** `git mv tools/ci/ci.yml .github/workflows/ci.yml` and push from your machine.
5. **Upload key:** create it with `keytool` (README), then either keep `android/key.properties` locally or add the
   repo secrets `ANDROID_KEYSTORE_BASE64`, `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_PASSWORD`, `ANDROID_KEY_ALIAS`, `APP_ENV`.
6. **Deploy the backend** on Railway (env vars from `carta_backend/.env.example`) and put its `https://` URL in the production `assets/.env`.
7. **Play Console:** create the app, upload the bundle to internal testing, take screenshots on a real phone
   (list in `docs/store/listing.md`), fill Data safety (`docs/PLAY_DATA_SAFETY.md`), content rating, target audience 18+,
   then closed testing (12 testers / 14 days for personal accounts created after Nov 2023) and production.

## Findings

### P0 — release blockers (Play rejects it, or the app is broken in release)

1. **No `INTERNET` permission in release.**
   `android/app/src/main/AndroidManifest.xml` has no `<uses-permission android:name="android.permission.INTERNET"/>`.
   Flutter only adds it in the `debug` and `profile` manifests, so a release build can't reach Supabase,
   PowerSync, the backend or the map tiles. Everything works in `flutter run` and fails in the store build.

2. **Release build signed with the debug key.**
   `android/app/build.gradle.kts` → `release { signingConfig = signingConfigs.getByName("debug") }`.
   Play rejects debug-signed uploads.

3. **Placeholder application ID `com.mosaic.mosaic`.**
   The package name can never change after the first upload, and `com.mosaic.*` doesn't belong to you.
   Pick a permanent one (for example `com.<yourname>.carta`) now. The same applies to the iOS bundle ID.

4. **The backend URL is an emulator address over plain HTTP.**
   `BACKEND_URL` defaults to `http://10.0.2.2:8000` (`lib/core/app_config.dart`, `assets/.env.example`).
   On a real phone that address doesn't exist, and Android 9+ blocks cleartext HTTP by default.
   The backend has to be deployed (Railway config exists) behind **HTTPS**, and the release `.env` must point there.

5. **Target API level.** From **31 Aug 2026**, new apps and updates must target **Android 16 (API 36)**.
   `targetSdk = flutter.targetSdkVersion` depends on the Flutter SDK you build with. Upgrade to a current
   stable Flutter and confirm `targetSdkVersion 36` in the built AAB (or set `targetSdk = 36` explicitly).

6. **Play policy requirements for apps with accounts and AI content.**
   - **Account deletion:** the app lets users create accounts, so Play requires an in-app "Delete account"
     option **and** a web link where users can request deletion. Neither exists.
   - **Privacy policy URL:** required (the app collects email, preferences, itineraries, and sends chat text to Gemini).
   - **AI-generated content:** Play's policy requires a way for users to report or flag offensive AI output inside the app.

### P1 — security (fix before real users)

7. **The backend API trusts any `user_id` sent in the request body.**
   `/api/chat`, `/api/rate` and `GET /api/profile/{user_id}` don't verify who is calling; the Flutter
   app sends no `Authorization` header. Anyone who finds the URL can read any user's profile, write to it,
   and run unlimited Gemini calls on your bill (the rate limit is keyed on the user-chosen `user_id`).
   The backend uses the Supabase **service-role** key, so RLS doesn't protect these paths.
   **Fix:** send the Supabase access token from the app (`Authorization: Bearer <jwt>`), verify it in
   FastAPI (Supabase JWT secret / JWKS), and take `user_id` from the verified token, never from the body or path.
   Add an IP-based limit too, so a stream of new anonymous accounts can't burn quota.

8. **CORS `allow_origins=["*"]`** (`app/main.py`). Not a problem for the mobile app; restrict it if a web client ships.

9. **A token is committed to the repo** in `.mcp.json` (an `AUTH_TOKEN` for a third-party MCP proxy).
   Rotate it at the provider and move it to an environment variable; it stays in git history otherwise.

10. **`assets/.env` is bundled inside the app.** Anyone can unzip the AAB and read it. That's acceptable only
    for the Supabase **anon** key, the PowerSync URL and the backend URL. Never put the service-role key or any
    API key there. Make sure RLS policies cover every table the app reads or writes directly.

### P2 — quality and store listing

11. **Branding is still the template's.** Android label is `mosaic`, iOS display name `Mosaic`, and the launcher
    icon is the default Flutter logo. Set the name to "Carta" and generate real icons (adaptive icon for Android),
    e.g. with `flutter_launcher_icons`.
12. **R8 / minification is off** for release. Enable `isMinifyEnabled` and `isShrinkResources`, then test the release
    build (Supabase / PowerSync / JSON code may need keep rules).
13. **Known layout overflow.** `lib/screens/home_screen.dart:306` overflows by 57 px; the widget test hides it by
    suppressing overflow errors. Fix the `Row` (wrap text in `Expanded`/`Flexible`) and remove the suppression.
14. **Test is a smoke test only** (`test/widget_test.dart` checks a `MaterialApp` exists). Add at least a login → chat
    → plan flow test, or a manual QA script (below).
15. **Stray files committed:** `UI/event-planner-master/w`, `mosaic/test_out*.txt`, `mosaic/test_log.txt`. Delete them.
16. **OpenStreetMap tiles** (`tile.openstreetmap.org`): OSM's tile usage policy requires a proper `userAgentPackageName`
    in `TileLayer` and visible attribution, and forbids heavy use. Plan to move to a commercial tile provider if usage grows.
17. **Versioning:** `version: 1.0.0+1` is fine for the first upload; bump the `+N` build number on every upload.

## Plan

### Phase 1 — make the release build work and be accepted (≈1–2 days)

- [ ] Add `INTERNET` permission to `android/app/src/main/AndroidManifest.xml`.
- [ ] Choose the final application ID; update `applicationId`, `namespace`, the Kotlin package folder of
      `MainActivity.kt`, and the iOS bundle ID.
- [ ] Set app name to "Carta" (`android:label`, `CFBundleDisplayName`) and replace icons.
- [ ] Create an upload keystore **outside the repo** (you run this; don't share the passwords):
      `keytool -genkey -v -keystore ~/carta-upload.jks -keyalg RSA -keysize 2048 -validity 10000 -alias upload`
- [ ] Add `android/key.properties` (already git-ignored) and a `release` `signingConfig` that reads it;
      enable Play App Signing at first upload so the upload key can be reset if lost.
- [ ] Enable R8 (`isMinifyEnabled = true`, `isShrinkResources = true`) and add keep rules as needed.
- [ ] Upgrade to current stable Flutter; confirm target SDK 36.
- [ ] Fix the home-screen overflow; remove the overflow suppression in the widget test; delete stray log files.

### Phase 2 — production backend and security (≈2–4 days)

- [ ] Add JWT verification to FastAPI; derive `user_id` from the token on all `/api/*` routes; return 401 otherwise.
- [ ] Send `Authorization: Bearer <session.accessToken>` from `carta_api_service.dart` / `backend_service.dart`.
- [ ] Add per-IP rate limiting and a daily Gemini spend cap / budget alert in Google Cloud.
- [ ] Deploy the backend to Railway with HTTPS; set production env vars there (not in the repo).
- [ ] Apply `supabase_migration.sql` and PowerSync sync rules to the **production** Supabase project;
      review RLS on every table (Supabase dashboard → Advisors).
- [ ] Create the release `assets/.env` with the production Supabase URL, anon key, PowerSync URL and the **https** backend URL.
- [ ] Rotate the `.mcp.json` token and remove it from the file.
- [ ] Optional but recommended: add crash reporting (Sentry or Firebase Crashlytics).

### Phase 3 — Play policy features (≈1–2 days)

- [ ] In-app **Delete account** (Settings/profile): call a backend endpoint that deletes the user's rows and the
      Supabase auth user with the service-role key.
- [ ] Public **account deletion request** web page (can be a simple form or email instructions).
- [ ] **Privacy policy** page hosted on a public URL, linked in the app (login screen or settings).
- [ ] **Report AI response** button on chat replies / itineraries (store reports in a Supabase table).

### Phase 4 — store listing and testing (≈2–3 weeks, mostly waiting)

- [ ] Play Console: create the app, fill in **Data safety** (email, user preferences, chat text sent to Google Gemini,
      approximate location if used), **content rating** questionnaire, target audience, ads declaration (none).
- [ ] Store listing: short + full description, 512×512 icon, 1024×500 feature graphic, at least 2 phone screenshots.
- [ ] App access: give reviewers a test account, or note that "Continue as guest" works without login.
- [ ] Build: `flutter build appbundle --release` → upload to **Internal testing**; install from Play on a real device.
- [ ] Manual QA on the Play-installed build: sign up, sign in, guest, onboarding, chat → itinerary, save plan,
      wallet, rate a stop, airplane mode (offline data), delete account.
- [ ] **If your Play developer account is a personal account created after Nov 2023:** Google requires a
      **closed test with at least 12 testers opted in for 14 continuous days** before you can apply for production
      access. Start this as early as possible — it is the longest item on the list.
- [ ] Apply for production access → staged rollout (e.g. 10% → 50% → 100%) while watching crash reports.

## Not verifiable from the files

- Whether the app builds and runs in release mode (no Flutter SDK here; needs `flutter build appbundle`).
- The actual `targetSdk` in the built AAB (depends on your Flutter version).
- Production Supabase RLS state, PowerSync configuration and the Railway deployment.
- Your Play Console account type (decides whether the 12-tester / 14-day closed test applies).

## Sources

- [Target API level requirements for Google Play apps](https://support.google.com/googleplay/android-developer/answer/11926878?hl=en-GB)
- [Google Play's target API level policy](https://support.google.com/googleplay/android-developer/answer/16561298?hl=en-GB)
- [Policy announcement: July 15, 2026](https://support.google.com/googleplay/android-developer/answer/17134731?hl=en)
