import 'package:flutter/foundation.dart';
import 'local_store.dart';
import '../models/chat_response.dart';

/// Allowed stop types.
const stopTypes = {'meal', 'event', 'drinks', 'fuel'};

/// Allowed booking statuses.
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
  final id = newId ?? newUuid;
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

/// Saves plans, bookings, ratings and the profile to the on-device [LocalStore].
class LocalWriteService {
  LocalWriteService({LocalStore? store}) : _storeOverride = store;

  static final LocalWriteService instance = LocalWriteService();

  final LocalStore? _storeOverride;
  LocalStore get _store => _storeOverride ?? LocalStore.instance;

  /// Save an itinerary + its stops (+ a pending booking per bookable stop).
  /// Returns the itinerary id on success, null on failure.
  Future<String?> saveItinerary(String userId, ItineraryModel itinerary) async {
    try {
      final rows = buildItineraryRows(userId, itinerary);
      await _store.insert('itineraries', [rows.itinerary]);
      if (rows.stops.isNotEmpty) await _store.insert('itinerary_stops', rows.stops);
      if (rows.bookings.isNotEmpty) await _store.insert('booking_status', rows.bookings);
      return rows.itinerary['id'] as String;
    } catch (e) {
      debugPrint('LocalWriteService.saveItinerary error: $e');
      return null;
    }
  }

  /// Set a Wallet booking to pending / confirmed / cancelled.
  Future<bool> updateBookingStatus(String bookingId, String status) async {
    if (!bookingStatuses.contains(status) || bookingId.isEmpty) return false;
    try {
      return await _store.update('booking_status', bookingId, {
        'status': status,
        'updated_at': DateTime.now().toUtc().toIso8601String(),
      });
    } catch (e) {
      debugPrint('LocalWriteService.updateBookingStatus error: $e');
      return false;
    }
  }

  /// Delete a saved plan with its stops, bookings and ratings.
  Future<bool> deletePlan(String itineraryId) async {
    if (itineraryId.isEmpty) return false;
    try {
      return await _store.deletePlan(itineraryId);
    } catch (e) {
      debugPrint('LocalWriteService.deletePlan error: $e');
      return false;
    }
  }

  /// Records a liked / skipped stop. The planner reads these to learn tastes.
  /// One rating per stop: a new swipe replaces the old one.
  Future<bool> rateStop(String stopId, String rating) async {
    if (stopId.isEmpty || !const {'liked', 'skipped'}.contains(rating)) return false;
    final stop = _store.rows('itinerary_stops').where((s) => s['id'] == stopId).firstOrNull;
    if (stop == null) return false;
    try {
      await _store.deleteWhere('stop_ratings', (r) => r['itinerary_stop_id'] == stopId);
      await _store.insert('stop_ratings', [
        {
          'id': newUuid(),
          'user_id': localUserId,
          'itinerary_stop_id': stopId,
          'rating': rating,
          'stop_name': stop['name'],
          'stop_type': stop['stop_type'],
        }
      ]);
      return true;
    } catch (e) {
      debugPrint('LocalWriteService.rateStop error: $e');
      return false;
    }
  }
}
