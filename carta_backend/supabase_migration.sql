-- ==========================================================================
-- Carta — Supabase Database Migration
-- Run this in the Supabase SQL Editor (Dashboard → SQL Editor → New Query)
-- ==========================================================================

-- -------------------------------------------------------------------------
-- 1. Custom ENUM types
-- -------------------------------------------------------------------------
CREATE TYPE stop_type_enum AS ENUM ('meal', 'event', 'drinks', 'fuel');
CREATE TYPE place_type_enum AS ENUM ('restaurant', 'attraction', 'fuel');
CREATE TYPE place_source_enum AS ENUM ('google_maps', 'serper', 'overpass');
CREATE TYPE booking_status_enum AS ENUM ('confirmed', 'pending', 'cancelled');

-- -------------------------------------------------------------------------
-- 2. Tables
-- -------------------------------------------------------------------------

-- user_profiles
CREATE TABLE user_profiles (
    id                  UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    user_id             UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
    city                TEXT NOT NULL DEFAULT 'Chennai',
    preferred_cuisines  TEXT[] DEFAULT '{}',
    liked_event_types   TEXT[] DEFAULT '{}',
    budget_max          INTEGER DEFAULT 2000,
    max_distance_km     FLOAT DEFAULT 15.0,
    home_lat            DOUBLE PRECISION,
    home_lng            DOUBLE PRECISION,
    created_at          TIMESTAMPTZ DEFAULT now(),
    updated_at          TIMESTAMPTZ DEFAULT now(),
    UNIQUE(user_id)
);

-- itineraries
CREATE TABLE itineraries (
    id                  UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    user_id             UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
    date                DATE NOT NULL,
    total_cost_estimate INTEGER DEFAULT 0,
    title               TEXT NOT NULL,
    summary             TEXT,
    -- true only for plans the user saved with "Save Plan" (client insert).
    -- The backend planner also stores every generated itinerary (saved=false);
    -- only saved plans are synced to the device and shown under My Plan.
    saved               BOOLEAN NOT NULL DEFAULT false,
    created_at          TIMESTAMPTZ DEFAULT now()
);
CREATE INDEX idx_itineraries_user_date ON itineraries(user_id, date);

-- itinerary_stops
CREATE TABLE itinerary_stops (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    itinerary_id    UUID NOT NULL REFERENCES itineraries(id) ON DELETE CASCADE,
    sequence_order  INTEGER NOT NULL,
    time            TEXT NOT NULL,
    stop_type       stop_type_enum NOT NULL,
    name            TEXT NOT NULL,
    address         TEXT,
    lat             DOUBLE PRECISION,
    lng             DOUBLE PRECISION,
    cost_estimate   INTEGER DEFAULT 0,
    duration_mins   INTEGER DEFAULT 60,
    notes           TEXT,
    external_url    TEXT,
    created_at      TIMESTAMPTZ DEFAULT now()
);
CREATE INDEX idx_stops_itinerary ON itinerary_stops(itinerary_id);

-- cached_places
CREATE TABLE cached_places (
    id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    itinerary_id    UUID NOT NULL REFERENCES itineraries(id) ON DELETE CASCADE,
    place_type      place_type_enum NOT NULL,
    name            TEXT NOT NULL,
    address         TEXT,
    lat             DOUBLE PRECISION,
    lng             DOUBLE PRECISION,
    rating          FLOAT,
    price_level     INTEGER,
    open_now        BOOLEAN DEFAULT false,
    source          place_source_enum NOT NULL,
    created_at      TIMESTAMPTZ DEFAULT now()
);
CREATE INDEX idx_cached_places_itinerary ON cached_places(itinerary_id);

-- booking_status
CREATE TABLE booking_status (
    id                  UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    user_id             UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
    itinerary_stop_id   UUID NOT NULL REFERENCES itinerary_stops(id) ON DELETE CASCADE,
    status              booking_status_enum NOT NULL DEFAULT 'pending',
    external_booking_url TEXT,
    created_at          TIMESTAMPTZ DEFAULT now(),
    updated_at          TIMESTAMPTZ DEFAULT now()
);
CREATE INDEX idx_booking_user ON booking_status(user_id, created_at);
CREATE INDEX idx_booking_stop ON booking_status(itinerary_stop_id);

-- stop_ratings (POST /api/rate: one rating per user per stop, written by the backend)
CREATE TABLE stop_ratings (
    id                  UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    user_id             UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
    itinerary_stop_id   UUID NOT NULL REFERENCES itinerary_stops(id) ON DELETE CASCADE,
    rating              TEXT NOT NULL CHECK (rating IN ('liked', 'skipped')),
    created_at          TIMESTAMPTZ DEFAULT now(),
    updated_at          TIMESTAMPTZ DEFAULT now(),
    UNIQUE(user_id, itinerary_stop_id)
);
CREATE INDEX idx_stop_ratings_stop ON stop_ratings(itinerary_stop_id);

-- -------------------------------------------------------------------------
-- 3. Row Level Security (RLS)
-- -------------------------------------------------------------------------
ALTER TABLE user_profiles   ENABLE ROW LEVEL SECURITY;
ALTER TABLE itineraries     ENABLE ROW LEVEL SECURITY;
ALTER TABLE itinerary_stops ENABLE ROW LEVEL SECURITY;
ALTER TABLE cached_places   ENABLE ROW LEVEL SECURITY;
ALTER TABLE booking_status  ENABLE ROW LEVEL SECURITY;
ALTER TABLE stop_ratings    ENABLE ROW LEVEL SECURITY;

-- user_profiles
CREATE POLICY "Users can view own profile"
    ON user_profiles FOR SELECT USING (user_id = auth.uid());
CREATE POLICY "Users can update own profile"
    ON user_profiles FOR UPDATE USING (user_id = auth.uid());
CREATE POLICY "Users can insert own profile"
    ON user_profiles FOR INSERT WITH CHECK (user_id = auth.uid());

-- itineraries
CREATE POLICY "Users can view own itineraries"
    ON itineraries FOR SELECT USING (user_id = auth.uid());
-- The backend uses the service role, which bypasses RLS; client inserts must be the user's own.
CREATE POLICY "Users can insert own itineraries"
    ON itineraries FOR INSERT WITH CHECK (user_id = auth.uid());
-- Lets the user delete a saved plan (stops and bookings go with it via
-- ON DELETE CASCADE) and lets the app roll back a half-saved plan.
CREATE POLICY "Users can delete own itineraries"
    ON itineraries FOR DELETE USING (user_id = auth.uid());

-- itinerary_stops (access through parent itinerary ownership)
CREATE POLICY "Users can view own stops"
    ON itinerary_stops FOR SELECT
    USING (itinerary_id IN (SELECT id FROM itineraries WHERE user_id = auth.uid()));
CREATE POLICY "Users can insert own stops"
    ON itinerary_stops FOR INSERT
    WITH CHECK (itinerary_id IN (SELECT id FROM itineraries WHERE user_id = auth.uid()));

-- cached_places (access through parent itinerary ownership)
CREATE POLICY "Users can view own cached places"
    ON cached_places FOR SELECT
    USING (itinerary_id IN (SELECT id FROM itineraries WHERE user_id = auth.uid()));
-- cached_places is written only by the backend (service role): no client insert policy.

-- booking_status
CREATE POLICY "Users can view own bookings"
    ON booking_status FOR SELECT USING (user_id = auth.uid());
CREATE POLICY "Users can update own bookings"
    ON booking_status FOR UPDATE USING (user_id = auth.uid());
CREATE POLICY "Users can insert own bookings"
    ON booking_status FOR INSERT
    WITH CHECK (
        user_id = auth.uid()
        AND itinerary_stop_id IN (
            SELECT s.id FROM itinerary_stops s
            JOIN itineraries i ON i.id = s.itinerary_id
            WHERE i.user_id = auth.uid()
        )
    );

-- stop_ratings: readable by the owner; written only by the backend (service role).
CREATE POLICY "Users can view own stop ratings"
    ON stop_ratings FOR SELECT USING (user_id = auth.uid());

-- -------------------------------------------------------------------------
-- 4. AI content reports (Google Play AI-generated content policy)
--    Idempotent: safe to run on an existing database.
--    Written only by the backend (service role). RLS is enabled with NO
--    policies, so anon/authenticated clients can neither read nor write.
--    Rows are deleted with the user (DELETE /api/account + ON DELETE CASCADE).
-- -------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS ai_reports (
    id               UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    user_id          UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
    reason           TEXT NOT NULL CHECK (char_length(reason) BETWEEN 1 AND 500),
    message_text     TEXT CHECK (message_text IS NULL OR char_length(message_text) <= 4000),
    itinerary_title  TEXT CHECK (itinerary_title IS NULL OR char_length(itinerary_title) <= 300),
    created_at       TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_ai_reports_user ON ai_reports(user_id);
CREATE INDEX IF NOT EXISTS idx_ai_reports_created ON ai_reports(created_at);
ALTER TABLE ai_reports ENABLE ROW LEVEL SECURITY;

-- -------------------------------------------------------------------------
-- 5. PowerSync replication
--    PowerSync streams changes from this publication. Without it nothing
--    reaches the device (My Plan / Wallet stay empty when offline-first reads
--    are used). Only the tables named in powersync_sync_rules.yaml are needed.
-- -------------------------------------------------------------------------
CREATE PUBLICATION powersync
    FOR TABLE user_profiles, itineraries, itinerary_stops, booking_status;

-- =========================================================================
-- Done! All 7 tables created with indexes and RLS.
-- =========================================================================
