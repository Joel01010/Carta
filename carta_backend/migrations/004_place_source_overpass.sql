-- ==========================================================================
-- Carta — let the planner store places found via OpenStreetMap (Overpass).
-- The planner writes cached_places rows with source = 'overpass', which the
-- original enum ('google_maps', 'serper') rejected. Safe to run more than once.
-- Run after 003_saved_plans_bookings_ratings.sql.
-- ==========================================================================
ALTER TYPE place_source_enum ADD VALUE IF NOT EXISTS 'overpass';
