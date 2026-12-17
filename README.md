# Carta — AI-Powered Evening Planner for Indian Cities

Carta is a hyper-local evening planner that uses Gemini AI to create personalized itineraries based on your mood, budget, and location. Built with a FastAPI + LangGraph backend and a Flutter frontend with offline-first sync via PowerSync.

## Architecture

```
┌─────────────┐     ┌──────────────────────────────────────┐     ┌───────────┐
│  Flutter App │────▶│  FastAPI Backend (LangGraph Pipeline) │────▶│  Supabase │
│  (Dart)      │◀────│                                      │     │  (Postgres)│
└──────┬───────┘     │  intent_parser → event_search ─┐     │     └───────────┘
       │             │                   map_scraper ──┤     │
       │             │                                 ▼     │
       │             │               planner → profile_updater│
       ▼             └──────────────────────────────────────┘
  ┌──────────┐
  │ PowerSync│  (offline-first sync)
  └──────────┘
```

## Backend Setup

### Prerequisites
- Python 3.11+
- A Supabase project with the migration applied
- Google AI (Gemini) API key

### Environment Variables

> **⚠️ IMPORTANT:** All `.env` files are git-ignored to prevent leaking API keys and database credentials. When cloning or pulling this repository to a new machine, you **must** manually create these files.

Create `carta_backend/.env`:

```env
# Required (crash if missing)
GOOGLE_API_KEY=your_gemini_api_key
SUPABASE_URL=https://your-project.supabase.co
SUPABASE_KEY=your_service_role_key

# Optional (warn if missing, features disabled gracefully)
PREDICTHQ_API_KEY=your_key
TICKETMASTER_API_KEY=your_key
SERPER_API_KEY=your_key
OPENROUTESERVICE_API_KEY=your_key

# Optional
SUPABASE_DB_URL=postgresql://...
SUPABASE_JWT_SECRET=your_legacy_jwt_secret  # optional: local HS256 token verification (else JWKS / Supabase Auth)
POWERSYNC_URL=https://...
RAILWAY_PORT=8000
```

### Run

```bash
cd carta_backend
pip install -r requirements.txt
uvicorn app.main:app --reload --port 8000
```

### API Endpoints

Every `/api/*` route requires `Authorization: Bearer <Supabase access token>` and returns `401` without a valid token.
The user ID comes from the verified token, never from the request body or path.

| Method | Path | Body | Description |
|--------|------|------|-------------|
| `GET` | `/health` | — | Health check (Supabase + Gemini connectivity). Public, no token |
| `POST` | `/api/chat` | `{message, previous_itinerary?}` | Send message → get AI itinerary |
| `POST` | `/api/rate` | `{stop_id, rating}` | Rate a stop (`liked` / `skipped`) |
| `GET` | `/api/profile` | — | Get the current user's profile |
| `GET` | `/api/profile/{user_id}` | — | Get a profile. `403` unless `user_id` is your own |
| `DELETE` | `/api/account` | — | Delete the current user's data and Supabase auth account |
| `POST` | `/api/report` | `{reason, message_text?, itinerary_title?}` | Report an AI response (stored in `ai_reports`) |

### API Contract

`POST /api/chat` always returns HTTP 200:
```json
{
  "reply": "string",
  "itinerary": { "title": "...", "stops": [...] } | null
}
```
Never returns 500. A missing or invalid token returns 401, and an empty `message` returns 400.

### LangGraph Pipeline

```
START → intent_parser (Gemini 2.5 Flash)
      → [event_search, map_scraper] (parallel fan-out)
      → planner (Gemini 2.5 Flash with fallback chain)
      → profile_updater
      → END
```

**Model fallback chain:** gemini-2.5-flash → gemini-2.0-flash → gemini-2.0-flash-lite

**Data sources:**
- PredictHQ (events)
- Ticketmaster (events)
- Overpass API (restaurants, attractions, fuel — free, no key)
- Serper (web context enrichment)

### Tests

```bash
cd carta_backend
python -m pytest tests/ -v
```

## Flutter Setup

### Prerequisites
- Flutter 3.x
- Android SDK or iOS toolchain

### Environment Variables

> **⚠️ IMPORTANT:** The Flutter assets `.env` file is also git-ignored. You must create it locally to pass the `_isInitialized` check during app startup.

Create `UI/event-planner-master/mosaic/assets/.env`:

```env
SUPABASE_URL=https://your-project.supabase.co
SUPABASE_ANON_KEY=your_anon_key
POWERSYNC_URL=https://your-powersync-url
BACKEND_URL=http://10.0.2.2:8000
PRIVACY_POLICY_URL=https://your-host/legal/privacy-policy.html
ACCOUNT_DELETION_URL=https://your-host/legal/account-deletion.html
```

> `10.0.2.2` is the Android emulator's alias for host `localhost`, so use it only for emulator development.
> For a physical device during development, run `adb reverse tcp:8000 tcp:8000` and use `BACKEND_URL=http://localhost:8000`. Debug builds allow plain HTTP only to `10.0.2.2` and `localhost` (`android/app/src/debug/res/xml/network_security_config.xml`).
> **Release builds must set `BACKEND_URL` to the deployed `https://` backend.** Android blocks cleartext HTTP, and `10.0.2.2` doesn't exist on real phones.
> `assets/.env` is bundled inside the app, so put only public values in it (anon key and URLs). Never put the service-role key or API keys there.
> `PRIVACY_POLICY_URL` / `ACCOUNT_DELETION_URL` point to the published pages from [`docs/legal/`](docs/legal/).

### Run

```bash
cd UI/event-planner-master/mosaic
flutter pub get
flutter run
```

### Release build (Android)

1. Create an upload keystore **outside the repo** (keep the passwords safe and never commit them):
   ```bash
   keytool -genkey -v -keystore ~/carta-upload.jks -keyalg RSA -keysize 2048 -validity 10000 -alias upload
   ```
2. Copy `android/key.properties.example` to `android/key.properties` (git-ignored) and fill in the keystore path, alias and passwords.
3. Make sure `assets/.env` has the production values and an `https://` `BACKEND_URL`, then build:
   ```bash
   flutter build appbundle --release
   ```
4. Upload `build/app/outputs/bundle/release/app-release.aab` to Play Console and enable **Play App Signing**, so a lost upload key can be reset.

See [`docs/RELEASE_CHECKLIST.md`](docs/RELEASE_CHECKLIST.md) for the steps left before the upload, [`docs/PLAY_STORE_RELEASE_PLAN.md`](docs/PLAY_STORE_RELEASE_PLAN.md) for the full plan, [`docs/PLAY_DATA_SAFETY.md`](docs/PLAY_DATA_SAFETY.md) for the Data safety form, and [`docs/legal/`](docs/legal/) for the privacy policy and account deletion pages.

### App Flow

1. **Login** → Email/password, sign up, or continue as guest
2. **Onboarding** → Set city, cuisines, event preferences, budget
3. **Chat** → Tell Carta what you want (e.g., "Plan Saturday evening, budget ₹1500, I love biryani")
4. **My Plan** → View saved itineraries with timeline
5. **Wallet** → Track booking statuses
6. **Settings** → Privacy policy, delete account (AI replies can be reported from the chat)

### Offline-First

The app uses PowerSync for local-first sync. If PowerSync is unavailable, screens fall back to direct Supabase REST queries. The app works in airplane mode for previously synced data.

## Database

Apply the migration in `carta_backend/supabase_migration.sql` to a new Supabase project.
For a database created from an earlier version of that file, run the scripts in `carta_backend/migrations/` (002, 003, 004) in order instead. They fix insert policies that let any client write into other users' rows and add `ai_reports`, `itineraries.saved`, `stop_ratings` and the `powersync` publication.
After changing `carta_backend/powersync_sync_rules.yaml`, deploy it in the PowerSync dashboard.

Key tables:
- `user_profiles` — city, cuisines, event types, budget, distance preferences
- `itineraries` — generated plans with title, date, cost estimate
- `itinerary_stops` — individual stops with time, type, location, cost
- `booking_status` — external booking tracking
- `cached_places` — cached venue data from Overpass/Serper
- `ai_reports` — user reports of AI responses (reason, reported message text, itinerary title)

## Security Notes

- The Flutter app uses the **anon key** (safe for client-side)
- The backend uses the **service role key** (server-side only)
- Every `/api/*` request is authenticated: the backend verifies the Supabase JWT and takes the user ID from it, so clients can't act as another user
- User messages are hashed in logs (never plaintext)
- Rate limiting on `/api/chat`: 10 requests per user and 30 per client IP per minute; `/api/report`: 10 per user per minute
- Input sanitization before LLM calls
