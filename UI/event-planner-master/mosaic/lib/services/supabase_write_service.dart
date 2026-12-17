import 'package:flutter/foundation.dart';
import 'package:powersync/powersync.dart' show uuid;
import '../core/powersync_connector.dart';
import '../core/supabase_connector.dart';
import '../models/chat_response.dart';

/// Values allowed by the `stop_type_enum` Postgres type.
const stopTypes = {'meal', 'event', 'drinks', 'fuel'};

/// Values allowed by the `booking_status_enum` Postgres type.
const bookingStatuses = {'pending', 'confirmed', 'cancelled'};

/// Maps whatever stop type the planner produced onto `stop_type_enum`.
/// An unknown value would make Postgres reject the whole save.
String normalizeStopType(String? raw) {
  final t = (raw ?? '').trim().toLowerCase();
  if (stopTypes.contains(t)) return t;
  const meal = ['meal', 'food', 'restaurant', 'dinner', 'lunch', 'breakfast',
      'brunch', 'cafe', 'café', 'dessert', 'snack', 'eat'];
  const drinks = ['drink', 'bar', 'pub', 'cocktail', 'brewery', 'nightcap', 'lounge'];
  const fuel = ['fuel', 'petrol', 'gas', 'charging', 'diesel'];
  if (meal.any(t.contains)) return 'meal';
  if (drinks.any(t.contains)) return 'drinks';
  if (fuel.any(t.contains)) return 'fuel';
  return 'event';
}

/// Returns [raw] as a `YYYY-MM-DD` string valid for a Postgres DATE column,
/// or [now]'s date when the planner returned no / an unparseable date.
String normalizePlanDate(String? raw, {DateTime? now}) {
  final parsed = DateTime.tryParse((raw ?? '').trim());
  final d = parsed ?? (now ?? DateTime.now());
  String two(int v) => v.toString().padLeft(2, '0');
  return '${d.year.toString().padLeft(4, '0')}-${two(d.month)}-${two(d.day)}';
}

/// True for absolute http(s) links that can be opened as a booking page.
bool isBookableUrl(String? url) {
  if (url == null || url.trim().isEmpty) return false;
  final uri = Uri.tryParse(url.trim());
  return uri != null &&
      (uri.scheme == 'https' || uri.scheme == 'http') &&
      uri.host.isNotEmpty;
}

/// The rows written for one saved plan.
class ItineraryRows {
  final Map<String, dynamic> itinerary;
  final List<Map<String, dynamic>> stops;
  final List<Map<String, dynamic>> bookings;
  const ItineraryRows(this.itinerary, this.stops, this.bookings);
}

/// Builds the `itineraries`, `itinerary_stops` and `booking_status` insert
/// payloads for [itinerary]. Ids are generated here so the three inserts can
/// reference each other without reading rows back.
///
/// Every stop with a bookable `external_url` gets a 'pending' booking so it
/// shows up in the Wallet, where the user can open the link and mark it
/// confirmed or cancelled.
ItineraryRows buildItineraryRows(
  String userId,
  ItineraryModel itinerary, {
  String Function()? newId,
  DateTime? now,
}) {
  final id = newId ?? () => uuid.v4();
  final itinId = id();
  final title = itinerary.title.trim();

  final stops = <Map<String, dynamic>>[];
  final bookings = <Map<String, dynamic>>[];
  for (var i = 0; i < itinerary.stops.length; i++) {
    final s = itinerary.stops[i];
    final stopId = id();
    final name = s.name.trim();
    final url = s.externalUrl?.trim();
    stops.add({
      'id': stopId,
      'itinerary_id': itinId,
      'sequence_order': i + 1,
      'time': s.time.trim(),
      'stop_type': normalizeStopType(s.stopType),
      'name': name.isEmpty ? 'Stop ${i + 1}' : name,
      'address': s.address,
      'lat': s.lat,
      'lng': s.lng,
      'cost_estimate': s.costEstimate,
      'duration_mins': s.durationMins,
      'notes': s.notes,
      'external_url': (url == null || url.isEmpty) ? null : url,
    });
    if (isBookableUrl(url)) {
      bookings.add({
        'id': id(),
        'user_id': userId,
        'itinerary_stop_id': stopId,
        'status': 'pending',
        'external_booking_url': url,
      });
    }
  }

  return ItineraryRows(
    {
      'id': itinId,
      'user_id': userId,
      'date': normalizePlanDate(itinerary.date, now: now),
      'total_cost_estimate': itinerary.totalCostEstimate,
      'title': title.isEmpty ? 'My plan' : title,
      'summary': itinerary.summary,
      'saved': true,
    },
    stops,
    bookings,
  );
}

/// Minimal table access used by [SupabaseWriteService]; swapped for a fake in tests.
abstract class WriteBackend {
  Future<void> insert(String table, List<Map<String, dynamic>> rows);
  Future<void> update(String table, String id, Map<String, dynamic> values);
  Future<void> delete(String table, String id);
}

/// Writes straight to Supabase over REST (RLS: users may only write their own rows).
class SupabaseRestBackend implements WriteBackend {
  const SupabaseRestBackend();

  @override
  Future<void> insert(String table, List<Map<String, dynamic>> rows) =>
      supabase.from(table).insert(rows);

  @override
  Future<void> update(String table, String id, Map<String, dynamic> values) =>
      supabase.from(table).update(values).eq('id', id);

  @override
  Future<void> delete(String table, String id) =>
      supabase.from(table).delete().eq('id', id);
}

/// Writes to the local PowerSync database; the connector uploads them later,
/// so they work offline and show up on screen immediately.
class PowerSyncBackend implements WriteBackend {
  const PowerSyncBackend();

  @override
  Future<void> insert(String table, List<Map<String, dynamic>> rows) async {
    await powersyncDatabase.writeTransaction((tx) async {
      for (final row in rows) {
        final cols = row.keys.toList();
        await tx.execute(
          'INSERT INTO $table (${cols.join(', ')}) VALUES (${List.filled(cols.length, '?').join(', ')})',
          [for (final c in cols) row[c] is bool ? (row[c] ? 1 : 0) : row[c]],
        );
      }
    });
  }

  @override
  Future<void> update(String table, String id, Map<String, dynamic> values) async {
    final cols = values.keys.toList();
    await powersyncDatabase.execute(
      'UPDATE $table SET ${cols.map((c) => '$c = ?').join(', ')} WHERE id = ?',
      [...cols.map((c) => values[c]), id],
    );
  }

  @override
  Future<void> delete(String table, String id) async {
    await powersyncDatabase.execute('DELETE FROM $table WHERE id = ?', [id]);
  }
}

/// Writes plan / booking data.
///
/// Saving a plan always goes to Supabase directly so "Plan saved" means the
/// server has it; PowerSync then syncs it down to My Plan. Booking status
/// changes and plan deletion go through the local PowerSync database when it
/// holds synced data (offline-capable, uploaded by the connector), otherwise
/// straight to Supabase.
class SupabaseWriteService {
  SupabaseWriteService({WriteBackend? rest, WriteBackend? local})
      : _rest = rest ?? const SupabaseRestBackend(),
        _local = local;

  static final SupabaseWriteService instance = SupabaseWriteService();

  final WriteBackend _rest;
  final WriteBackend? _local;

  /// Ticks after every successful write. Screens reading over REST (which
  /// has no live updates) reload on it; PowerSync reads update by themselves.
  static final ValueNotifier<int> changes = ValueNotifier<int>(0);
  void _changed() => changes.value++;

  WriteBackend get _localOrRest =>
      _local ?? (hasPowerSyncData ? const PowerSyncBackend() : _rest);

  /// Save an itinerary + its stops (+ a pending booking per bookable stop).
  /// Returns the itinerary UUID on success, null on failure.
  Future<String?> saveItinerary(String userId, ItineraryModel itinerary) async {
    final rows = buildItineraryRows(userId, itinerary);
    final itinId = rows.itinerary['id'] as String;
    try {
      await _rest.insert('itineraries', [rows.itinerary]);
    } catch (e) {
      debugPrint('SupabaseWriteService.saveItinerary error: $e');
      return null;
    }

    try {
      if (rows.stops.isNotEmpty) await _rest.insert('itinerary_stops', rows.stops);
    } catch (e) {
      debugPrint('SupabaseWriteService.saveItinerary stops error: $e');
      // Don't leave a plan without stops behind.
      try {
        await _rest.delete('itineraries', itinId);
      } catch (e2) {
        debugPrint('SupabaseWriteService.saveItinerary rollback error: $e2');
      }
      return null;
    }

    if (rows.bookings.isNotEmpty) {
      try {
        await _rest.insert('booking_status', rows.bookings);
      } catch (e) {
        // The plan itself is saved; only the Wallet entries are missing.
        debugPrint('SupabaseWriteService.saveItinerary bookings error: $e');
      }
    }

    _changed();
    debugPrint('Saved itinerary $itinId with ${rows.stops.length} stops, '
        '${rows.bookings.length} bookings');
    return itinId;
  }

  /// Set a Wallet booking to pending / confirmed / cancelled.
  Future<bool> updateBookingStatus(String bookingId, String status) async {
    if (!bookingStatuses.contains(status) || bookingId.isEmpty) return false;
    try {
      await _localOrRest.update('booking_status', bookingId, {
        'status': status,
        'updated_at': DateTime.now().toUtc().toIso8601String(),
      });
      _changed();
      return true;
    } catch (e) {
      debugPrint('SupabaseWriteService.updateBookingStatus error: $e');
      return false;
    }
  }

  /// Delete a saved plan. On the server its stops and bookings cascade.
  Future<bool> deletePlan(String itineraryId, {List<String> stopIds = const []}) async {
    if (itineraryId.isEmpty) return false;
    final backend = _localOrRest;
    try {
      if (backend is PowerSyncBackend) {
        // Remove the children locally too so they vanish right away; their
        // uploaded deletes are no-ops after the server-side cascade.
        await powersyncDatabase.writeTransaction((tx) async {
          for (final stopId in stopIds) {
            await tx.execute('DELETE FROM booking_status WHERE itinerary_stop_id = ?', [stopId]);
          }
          await tx.execute('DELETE FROM itinerary_stops WHERE itinerary_id = ?', [itineraryId]);
          await tx.execute('DELETE FROM itineraries WHERE id = ?', [itineraryId]);
        });
      } else {
        await backend.delete('itineraries', itineraryId);
      }
      _changed();
      return true;
    } catch (e) {
      debugPrint('SupabaseWriteService.deletePlan error: $e');
      return false;
    }
  }

  /// Upsert user profile.
  Future<bool> saveUserProfile(Map<String, dynamic> profile) async {
    try {
      await supabase.from('user_profiles').upsert(profile, onConflict: 'user_id');
      return true;
    } catch (e) {
      debugPrint('SupabaseWriteService.saveUserProfile error: $e');
      return false;
    }
  }
}
