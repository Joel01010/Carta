import 'package:powersync/powersync.dart';

/// PowerSync local-SQLite schema for the Supabase tables the app syncs.
///
/// Must match carta_backend/powersync_sync_rules.yaml and the columns in
/// carta_backend/supabase_migration.sql. Each table also has an implicit
/// text `id` column. Postgres types arrive as: uuid/date/timestamptz/enum →
/// text, boolean → integer (0/1), text[] → JSON array text.
/// (cached_places is backend-only and is not synced.)
final schema = Schema([
  Table('user_profiles', [
    Column.text('user_id'),
    Column.text('city'),
    Column.text('preferred_cuisines'),   // stored as JSON array string
    Column.text('liked_event_types'),    // stored as JSON array string
    Column.integer('budget_max'),
    Column.real('max_distance_km'),
    Column.real('home_lat'),
    Column.real('home_lng'),
    Column.text('created_at'),
    Column.text('updated_at'),
  ]),

  Table('itineraries', [
    Column.text('user_id'),
    Column.text('date'),                 // YYYY-MM-DD
    Column.integer('total_cost_estimate'),
    Column.text('title'),
    Column.text('summary'),
    Column.integer('saved'),             // 1 = saved with "Save Plan"
    Column.text('created_at'),
  ]),

  Table('itinerary_stops', [
    Column.text('itinerary_id'),
    Column.integer('sequence_order'),
    Column.text('time'),
    Column.text('stop_type'),            // meal | event | drinks | fuel
    Column.text('name'),
    Column.text('address'),
    Column.real('lat'),
    Column.real('lng'),
    Column.integer('cost_estimate'),
    Column.integer('duration_mins'),
    Column.text('notes'),
    Column.text('external_url'),
    Column.text('created_at'),
  ]),

  Table('booking_status', [
    Column.text('user_id'),
    Column.text('itinerary_stop_id'),
    Column.text('status'),              // confirmed | pending | cancelled
    Column.text('external_booking_url'),
    Column.text('created_at'),
    Column.text('updated_at'),
  ]),
]);
