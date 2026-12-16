# Carta: Play Console Data safety, content rating and App access (draft answers)

_Drafted 2026-12-16 from the code in `carta_backend/` and `UI/event-planner-master/mosaic/lib/`. This is not legal advice. Check every answer against the build you actually upload, and redo this form whenever the app starts collecting something new (crash reporting, analytics, location, ads)._

Items marked **[REVIEW]** are judgement calls you need to make.

## What the code actually collects (evidence)

| Data | Where it comes from | Stored in |
|---|---|---|
| Email + password | `login_screen.dart` → Supabase Auth (`signUp` / `signInWithPassword`) | Supabase Auth (password hashed by Supabase) |
| Anonymous guest account | `login_screen.dart:87` `signInAnonymously()` | Supabase Auth (no email) |
| User ID (Supabase UUID) | Every table's `user_id`; sent to the backend | Supabase, PowerSync local DB, logs (first 8 chars) |
| City, cuisines, event types, budget, max distance | `onboarding_screen.dart` upserts `user_profiles`. `profile_updater.py` also adds cuisines/event types learned from plans | `user_profiles` |
| Home lat/lng | **Never set by the app.** The columns exist (`user_profiles.home_lat/home_lng`, PowerSync schema), but nothing in `lib/` writes them, there is no location plugin in `pubspec.yaml`, and there is no location permission in the manifest | — |
| Chat messages (+ previous itinerary) | `POST /api/chat`, sent to Google Gemini (`intent_parser.py`, `planner.py`) with city/cuisines/event types/budget | Not persisted as chat history. Kept in an in-memory response cache for 5 min (`utils/cache.py`). Logs store only a SHA-256 hash |
| Itineraries, stops, cached venue data | `planner.py` (backend) and `supabase_write_service.dart` (app) | `itineraries`, `itinerary_stops`, `cached_places` |
| Ratings (liked/skipped) | `POST /api/rate` | Currently **not stored as a rating**: the endpoint only rewrites profile preferences and logs `stop_id` + rating + short user ID |
| Booking status | `wallet_screen.dart` reads `booking_status` | `booking_status` |
| AI content reports | `POST /api/report` {reason, message_text, itinerary_title} | `ai_reports` (new table). Deleted with the account (`DELETE /api/account` + `ON DELETE CASCADE`) |
| Device IP / map viewport | `map_screen.dart` loads `tile.openstreetmap.org` tiles straight from the device | OpenStreetMap's servers (not ours) |
| Crash logs / diagnostics | **None today.** No Sentry/Crashlytics/analytics SDK in `pubspec.yaml` | — |

Third parties that receive personal data: **Supabase** (auth + DB), **PowerSync** (sync), **Google Gemini API** (chat text + preferences), the **backend host** (e.g. Railway: requests, logs, IPs), and **OpenStreetMap tile servers** (device IP). PredictHQ, Ticketmaster, Overpass, OpenRouteService and Serper are called **from the server**. They receive only city-centre coordinates (or home lat/lng if it is ever set), dates, event categories and the city name. They get no user identifiers.

---

## Section 1: Data collection and security (overview questions)

| Question | Answer |
|---|---|
| Does your app collect or share any of the required user data types? | **Yes** |
| Is all of the user data collected by your app encrypted in transit? | **Yes**, provided the release `BACKEND_URL` is `https://` (Supabase, PowerSync, Gemini and OSM tiles are all HTTPS). Don't answer Yes while the backend runs on plain HTTP |
| Which account creation methods does your app support? | **Username and password** (email + password) **and** guest/anonymous accounts. Select "Username, password and other authentication" or the closest option. Not OAuth |
| Do you provide a way for users to request that their data is deleted? | **Yes**: in-app *Settings → Delete account* (`DELETE /api/account`), plus the web page. **[REVIEW]** At the time of writing the backend endpoint and `account_service.dart` exist, but no Settings screen was found in `lib/`. Make sure the in-app path matches the wording on the deletion page |
| Account deletion URL | `https://joel01010.github.io/Carta/legal/account-deletion.html` (published `docs/legal/account-deletion.html`) |
| Does your app allow users to create an account? / delete data without deleting account? | Account: yes. Partial deletion without deleting the account: **No** (answer "No" unless you add it) |
| Committed to Play Families Policy? | **No** (app is 18+) |
| Independent security review (MASA)? | **No** |

## Section 2: Data types

"Shared" in Play's sense excludes transfers to **service providers** that process data on your behalf under contract. Supabase, PowerSync, the backend host and the Gemini API (paid tier) fall into that category, so the recommended answer is **Shared: No** for everything. **[REVIEW]** If you use the Gemini API **free tier**, Google may use prompts and responses to improve its products. That is arguably "sharing", so either move to a paid tier or mark the chat/preference data types as **Shared** with Google.

"Processed ephemerally": answer **No** for every type, because all of them are stored or sent to a third party.

### Personal info

| Data type | Collected | Shared | Required / optional | Purposes |
|---|---|---|---|---|
| **Email address** | Yes | No | **Optional** (users can continue as guest) | Account management; App functionality |
| **User IDs** (Supabase account UUID) | Yes | No | Required | Account management; App functionality; Fraud prevention, security and compliance (rate limiting) |
| Name, address, phone, other personal info | **No** | — | — | — |

### App activity

| Data type | Collected | Shared | Required / optional | Purposes |
|---|---|---|---|---|
| **Other user-generated content**: chat messages sent to Carta, profile preferences (cuisines, event types, budget, distance, city), saved itineraries, AI content reports | Yes | No **[REVIEW: Yes, with Google, if Gemini free tier]** | Required (chat is the core feature) | App functionality; Personalization; Fraud prevention, security and compliance (AI reports) |
| **In-app search history**: the plan requests typed into chat act as searches | Yes | No (same caveat) | Required | App functionality; Personalization |
| **App interactions**: liked/skipped ratings, booking status | Yes | No | Optional | App functionality; Personalization |
| Installed apps, other actions | No | — | — | — |

> **[REVIEW]** Some developers declare AI chat text under **Messages → Other in-app messages** instead of (or as well as) user-generated content. Play's examples for that category are user-to-user chats, so UGC + search history is the closer fit. Declaring both is the more conservative choice.

> The **city** is a typed preference, not device location. Declare it as part of user-generated content above. **[REVIEW]** If you'd rather be conservative, also declare **Location → Approximate location** (collected, not shared, required, App functionality / Personalization).

### Location

| Data type | Answer |
|---|---|
| Approximate location | **Not collected** in the current build (see the city note above) |
| Precise location | **Not collected.** `home_lat` / `home_lng` exist in the schema but the app never sets them, has no location plugin and asks for no location permission |

**If you later add "use my location" or a home pin:** declare **Location → Precise** (or Approximate if you round to ≥3 km²) as *collected, optional, App functionality / Personalization*. Also update the privacy policy and add the permission rationale. The backend forwards those coordinates to PredictHQ, Ticketmaster, Overpass and OpenRouteService. They carry no identifiers, but mention it.

### App info and performance

| Data type | Answer |
|---|---|
| Crash logs, diagnostics, other performance data | **Not collected today.** If you add Sentry or Firebase Crashlytics (recommended in the release plan), declare **Crash logs** and **Diagnostics** as *collected, not shared (service provider), required or optional per your SDK config, purpose: Analytics / App functionality*, and update the privacy policy |

### Everything else

Financial info, health and fitness, messages (unless you choose that option above), photos/videos, audio, files and docs, calendar, contacts, web browsing, device or other IDs: **Not collected.** The app has no ads SDK and doesn't read the advertising ID. OpenStreetMap seeing the device IP when loading tiles is not a "data type" you collect, but the privacy policy discloses it.

---

## Content rating questionnaire (IARC) cheat sheet

| Question | Suggested answer |
|---|---|
| Category | **All Other App Types** (it isn't a game, social network or news app) |
| Violence, fear, sexuality, nudity, crude humour, profanity | **No** |
| Controlled substances (alcohol, tobacco, drugs) | **[REVIEW]** Itineraries include a `drinks` stop type and can suggest bars/pubs. Answer **Yes: references to alcohol** (no depiction of use, no purchase). This usually gives about 12+/Teen (PEGI 12/16). Answering No risks a rating correction later |
| Gambling / simulated gambling | **No** |
| Do users interact or exchange content with each other? | **No** (no user-to-user chat or sharing) |
| Does the app share the user's current physical location with other users? | **No** |
| Does the app allow users to purchase digital goods? | **No** (booking links open external sites; no in-app purchases) |
| Unrestricted internet / web browser access? | **No** (only opens specific external booking links in the system browser) |
| AI-generated content (if asked) | **Yes**: AI-generated text itineraries, with in-app reporting of offensive output |
| Is it a "meta" app (e.g. app store, launcher)? | **No** |

**Other App content declarations**
- **Target audience and content:** select **18 and over** only. **[REVIEW]** This matches the privacy policy's 18+ statement and avoids the DPDP Act's parental-consent requirements for under-18s. If you pick younger age groups, the Families policy applies.
- **Ads:** **No, the app does not contain ads.**
- **News app:** No. **Government app:** No. **Financial features:** None. **Health app:** No.
- **Privacy policy URL:** `https://joel01010.github.io/Carta/legal/privacy-policy.html`.
- **AI-generated content policy:** in-app "Report" on AI replies/itineraries (`POST /api/report` → `ai_reports`). Mention it in the reviewer notes below.

---

## App access (reviewer instructions)

Choose **"All or some functionality in my app is restricted"**, then add one instruction set:

> **Name:** Guest access (no credentials needed)
>
> **Instructions:**
> 1. Launch Carta. On the sign-in screen tap **"Continue as Guest"**. This creates an anonymous account, so no email or password is needed.
> 2. Complete onboarding (pick a city, cuisines and budget) and tap **"Let's Go"**.
> 3. In chat, type a request such as *"Plan Saturday evening in Chennai, budget ₹1500, I love biryani"*. An itinerary is generated (it can take 10–20 seconds).
> 4. To report an AI response, use the **Report** option on a reply or itinerary.
> 5. To delete the account, open **Settings → Delete account**.
>
> Email/password sign-up is also available on the same screen if you want to test it.

Optionally add a second set with a pre-created email account: `[TEST ACCOUNT EMAIL]` / `[TEST ACCOUNT PASSWORD]`. Use a dedicated test mailbox and never a personal one. The backend must be deployed and reachable over HTTPS during review, or the chat step fails.

---

## Placeholders to fill

`https://joel01010.github.io/Carta/legal/account-deletion.html`, `https://joel01010.github.io/Carta/legal/privacy-policy.html`, and optionally `[TEST ACCOUNT EMAIL]` / `[TEST ACCOUNT PASSWORD]`.
