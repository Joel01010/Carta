-- ==========================================================================
-- Carta — upgrade for databases created before saved plans / ratings.
-- Safe to run more than once. Run in the Supabase SQL Editor AFTER
-- 002_security_hardening.sql, then redeploy powersync_sync_rules.yaml in the
-- PowerSync dashboard.
--
-- 1. itineraries.saved — the backend planner stores every generated plan;
--    only plans saved with "Save Plan" (saved = true) are synced and shown
--    under My Plan. Backfill: rows that existed before this migration and
--    have no cached_places were written by the app's Save Plan (the planner
--    always attaches cached places when it finds any), so they are marked saved.
-- 2. Users may delete their own itineraries (delete a plan, roll back a
--    half-saved plan). Stops, bookings and ratings cascade.
-- 3. stop_ratings — one 'liked' / 'skipped' per user per stop (POST /api/rate).
-- 4. PowerSync publication (was missing, so nothing could replicate).
-- ==========================================================================

DO $$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM information_schema.columns
        WHERE table_schema = 'public' AND table_name = 'itineraries' AND column_name = 'saved'
    ) THEN
        ALTER TABLE itineraries ADD COLUMN saved BOOLEAN NOT NULL DEFAULT false;
        UPDATE itineraries i SET saved = true
        WHERE NOT EXISTS (SELECT 1 FROM cached_places c WHERE c.itinerary_id = i.id);
    END IF;
END
$$;

DROP POLICY IF EXISTS "Users can delete own itineraries" ON itineraries;
CREATE POLICY "Users can delete own itineraries"
    ON itineraries FOR DELETE USING (user_id = auth.uid());

CREATE INDEX IF NOT EXISTS idx_booking_stop ON booking_status(itinerary_stop_id);

CREATE TABLE IF NOT EXISTS stop_ratings (
    id                  UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    user_id             UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
    itinerary_stop_id   UUID NOT NULL REFERENCES itinerary_stops(id) ON DELETE CASCADE,
    rating              TEXT NOT NULL CHECK (rating IN ('liked', 'skipped')),
    created_at          TIMESTAMPTZ DEFAULT now(),
    updated_at          TIMESTAMPTZ DEFAULT now(),
    UNIQUE(user_id, itinerary_stop_id)
);
CREATE INDEX IF NOT EXISTS idx_stop_ratings_stop ON stop_ratings(itinerary_stop_id);
ALTER TABLE stop_ratings ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Users can view own stop ratings" ON stop_ratings;
CREATE POLICY "Users can view own stop ratings"
    ON stop_ratings FOR SELECT USING (user_id = auth.uid());

DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_publication WHERE pubname = 'powersync') THEN
        CREATE PUBLICATION powersync
            FOR TABLE user_profiles, itineraries, itinerary_stops, booking_status;
    END IF;
END
$$;
