# Carta: steps left before the Play Store upload

The code, store text, icon, feature graphic, screenshots, privacy policy and account deletion page
are ready on this branch. What's left needs your accounts, a key only you should hold, or a choice
of database. The steps are in the order to do them; the ones that cost money or go live are last.

Commands assume you're in `UI/event-planner-master/mosaic` unless they say otherwise.

## 1. Lock down the leaked token (do this first)

- [ ] Rotate the `AUTH_TOKEN` that was once committed in `.mcp.json`. The repo is public, so the
      old value is readable in git history. The file now reads it from the environment.

## 2. Publish the legal pages

- [ ] Repo Settings > Pages > Deploy from a branch > this branch (or `main` after you merge), folder `/docs`.
- [ ] Check that both pages open:
      - https://joel01010.github.io/Carta/legal/privacy-policy.html
      - https://joel01010.github.io/Carta/legal/account-deletion.html
- [ ] Keep `PRIVACY_POLICY_URL` in the production `assets/.env` pointing at the privacy policy page above
      (`.env.example` already has that address).

## 3. Database (waits on your pick)

Recommended: a **new free Supabase project** just for Carta. "Joel01010's Project" already holds
another app's tables (children, story_progress, streaks, earned_badges, subscriptions, profiles).
Sharing it would also share sign-in accounts, so deleting a Carta account in the app would delete
that person's account in the other app too.

- [ ] Create the project (Supabase free plan, region ap-south-1 / Mumbai is closest).
- [ ] In its SQL editor, run `carta_backend/supabase_migration.sql`, then
      `carta_backend/migrations/002_security_hardening.sql`, `003_saved_plans_bookings_ratings.sql`
      and `004_place_source_overpass.sql`, in that order. Without 003, Save Plan fails.
- [ ] In the PowerSync dashboard, point the instance at the new project and paste
      `carta_backend/powersync_sync_rules.yaml` into Sync Rules.
- [ ] Put the new project's URL and publishable (anon) key in `assets/.env`, and its URL and
      service-role key in the backend's environment (never in the app).

## 4. Backend

- [ ] Deploy `carta_backend` on Railway with the variables from `carta_backend/.env.example`.
- [ ] Put its `https://` address in `BACKEND_URL` in the production `assets/.env`.
      Release builds refuse a plain `http://` address.
- [ ] Set a daily budget alert for the Gemini API in Google Cloud. If you stay on the Gemini free
      tier, answer "Shared: Yes, with Google" for chat and preferences in Data safety
      (see `docs/PLAY_DATA_SAFETY.md`).

## 5. Upload key and release build

- [ ] Create the upload key outside the repo:
      ```
      keytool -genkey -v -keystore ~/carta-upload.jks -keyalg RSA -keysize 2048 -validity 10000 -alias upload
      ```
- [ ] Copy `android/key.properties.example` to `android/key.properties` (git-ignored) and fill it in.
- [ ] Build: `flutter build appbundle --release`. The bundle is at
      `build/app/outputs/bundle/release/app-release.aab`.
- [ ] Optional, for builds on GitHub: `git mv tools/ci/ci.yml .github/workflows/ci.yml`, push, and add
      the secrets `ANDROID_KEYSTORE_BASE64`, `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_PASSWORD`,
      `ANDROID_KEY_ALIAS` and `APP_ENV`.

## 6. Play Console (costs money and goes public, so it's last)

- [ ] Developer account: a one-time US$25 registration fee if you don't have one yet.
- [ ] Create the app "Carta", free, category Travel & Local.
- [ ] Store listing: copy from `docs/store/listing.md`, icon `docs/store/play-icon-512.png`,
      feature graphic `docs/store/feature-graphic-1024x500.png`, screenshots from
      `docs/store/screenshots/` in their numbered order.
- [ ] App content: privacy policy URL, account deletion URL, Data safety (answers in
      `docs/PLAY_DATA_SAFETY.md`), content rating questionnaire, target audience 18+, no ads.
- [ ] App access: tell reviewers that "Continue as Guest" works without an account.
- [ ] Turn on Play App Signing, then upload the bundle to **Internal testing** and install it from
      Play on a real phone. Check sign up, guest, onboarding, chat to plan, save plan, wallet,
      offline mode and delete account.
- [ ] If your developer account is a personal one made after November 2023, run a **closed test with
      at least 12 testers for 14 days in a row** before you can apply for production. Start this early,
      since it is the longest wait.
- [ ] Apply for production and roll out in stages (for example 10%, 50%, 100%).

## What was checked on this branch

- `flutter analyze`: no issues. `flutter test`: 83 passed.
- Backend `pytest`: 106 passed.
- Release config: applicationId `com.joel01010.carta`, target API 36, R8 on, release signing read
  from `key.properties`, `INTERNET` permission present, no cleartext traffic.
- The Outfit font is now bundled with the app (`assets/google_fonts/`, OFL licence shown in the
  app's licence page), so the app no longer downloads fonts from Google at runtime.

Not checked here: the release `.aab` itself, because this environment can't download the Android SDK.
Build it once on your machine (step 5) before the upload.
