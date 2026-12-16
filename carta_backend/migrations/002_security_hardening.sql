-- ==========================================================================
-- Carta — upgrade for databases created from an earlier supabase_migration.sql
-- Safe to run more than once. Run in the Supabase SQL Editor.
--
-- 1. Replaces the old "Service role can insert ..." policies. They used
--    WITH CHECK (true) with no role, so ANY client holding the public anon key
--    could insert rows into other users' itineraries, stops and bookings.
--    The backend uses the service role, which bypasses RLS and needs no policy.
-- 2. Creates the ai_reports table used by POST /api/report.
-- ==========================================================================

DROP POLICY IF EXISTS "Service role can insert itineraries"   ON itineraries;
DROP POLICY IF EXISTS "Service role can insert stops"         ON itinerary_stops;
DROP POLICY IF EXISTS "Service role can insert cached places" ON cached_places;
DROP POLICY IF EXISTS "Service role can insert bookings"      ON booking_status;

DROP POLICY IF EXISTS "Users can insert own itineraries" ON itineraries;
CREATE POLICY "Users can insert own itineraries"
    ON itineraries FOR INSERT WITH CHECK (user_id = auth.uid());

DROP POLICY IF EXISTS "Users can insert own stops" ON itinerary_stops;
CREATE POLICY "Users can insert own stops"
    ON itinerary_stops FOR INSERT
    WITH CHECK (itinerary_id IN (SELECT id FROM itineraries WHERE user_id = auth.uid()));

DROP POLICY IF EXISTS "Users can insert own bookings" ON booking_status;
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
