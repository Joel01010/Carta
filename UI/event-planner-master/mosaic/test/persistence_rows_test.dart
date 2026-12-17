import 'package:flutter_test/flutter_test.dart';
import 'package:mosaic/core/supabase_connector.dart';
import 'package:mosaic/models/chat_response.dart';
import 'package:mosaic/services/supabase_write_service.dart';
import 'package:mosaic/services/sync_service.dart';

const _user = '11111111-1111-4111-8111-111111111111';

ItineraryModel _plan({String date = '2026-12-19', List<StopModel>? stops}) => ItineraryModel(
      title: 'Saturday night',
      date: date,
      totalCostEstimate: 1800,
      summary: 'Gig then dinner',
      stops: stops ??
          const [
            StopModel(
              time: '7:00 PM',
              stopType: 'event',
              name: 'Indie Gig',
              address: 'Hall 1',
              lat: 13.0,
              lng: 80.2,
              costEstimate: 800,
              durationMins: 120,
              externalUrl: 'https://tickets.example.com/gig',
            ),
            StopModel(
              time: '9:30 PM',
              stopType: 'Restaurant',
              name: 'Biryani House',
              costEstimate: 600,
            ),
            StopModel(time: '11 PM', stopType: 'bar', name: '', externalUrl: 'not a url'),
          ],
    );

/// Records writes; can be told to fail for a table.
class _FakeBackend implements WriteBackend {
  final calls = <String>[];
  final inserted = <String, List<Map<String, dynamic>>>{};
  final updates = <String, Map<String, dynamic>>{};
  final Set<String> failInsert;
  _FakeBackend({this.failInsert = const {}});

  @override
  Future<void> insert(String table, List<Map<String, dynamic>> rows) async {
    calls.add('insert:$table');
    if (failInsert.contains(table)) throw Exception('insert $table failed');
    inserted.putIfAbsent(table, () => []).addAll(rows);
  }

  @override
  Future<void> update(String table, String id, Map<String, dynamic> values) async {
    calls.add('update:$table:$id');
    updates[id] = values;
  }

  @override
  Future<void> delete(String table, String id) async {
    calls.add('delete:$table:$id');
  }
}

void main() {
  group('buildItineraryRows', () {
    var n = 0;
    String ids() => 'id-${n++}';
    setUp(() => n = 0);

    test('maps ChatResponse itinerary to insert payloads', () {
      final rows = buildItineraryRows(_user, _plan(), newId: ids);

      expect(rows.itinerary, {
        'id': 'id-0',
        'user_id': _user,
        'date': '2026-12-19',
        'total_cost_estimate': 1800,
        'title': 'Saturday night',
        'summary': 'Gig then dinner',
        'saved': true,
      });

      expect(rows.stops, hasLength(3));
      final first = rows.stops[0];
      expect(first['itinerary_id'], 'id-0');
      expect(first['sequence_order'], 1);
      expect(first['time'], '7:00 PM');
      expect(first['stop_type'], 'event');
      expect(first['name'], 'Indie Gig');
      expect(first['address'], 'Hall 1');
      expect(first['lat'], 13.0);
      expect(first['cost_estimate'], 800);
      expect(first['duration_mins'], 120);
      expect(first['external_url'], 'https://tickets.example.com/gig');

      // Every stop_type is a valid stop_type_enum value.
      expect(rows.stops.map((s) => s['stop_type']), ['event', 'meal', 'drinks']);
      expect(rows.stops.map((s) => s['sequence_order']), [1, 2, 3]);
      // NOT NULL name gets a fallback.
      expect(rows.stops[2]['name'], 'Stop 3');
    });

    test('creates a pending booking only for stops with a booking link', () {
      final rows = buildItineraryRows(_user, _plan(), newId: ids);
      expect(rows.bookings, hasLength(1));
      final b = rows.bookings.single;
      expect(b['user_id'], _user);
      expect(b['itinerary_stop_id'], rows.stops[0]['id']);
      expect(b['status'], 'pending');
      expect(b['external_booking_url'], 'https://tickets.example.com/gig');
    });

    test('uses unique ids by default', () {
      final rows = buildItineraryRows(_user, _plan());
      final all = {
        rows.itinerary['id'],
        ...rows.stops.map((s) => s['id']),
        ...rows.bookings.map((b) => b['id']),
      };
      expect(all, hasLength(1 + 3 + 1));
    });

    test('invalid or missing date falls back to today as YYYY-MM-DD', () {
      final now = DateTime(2026, 3, 7, 22, 15);
      expect(buildItineraryRows(_user, _plan(date: ''), now: now).itinerary['date'], '2026-03-07');
      expect(buildItineraryRows(_user, _plan(date: 'Saturday'), now: now).itinerary['date'],
          '2026-03-07');
      expect(normalizePlanDate('2026-12-19T18:00:00Z'), '2026-12-19');
    });
  });

  test('normalizeStopType maps planner output onto the enum', () {
    expect(normalizeStopType('meal'), 'meal');
    expect(normalizeStopType(' Drinks '), 'drinks');
    expect(normalizeStopType('Dinner'), 'meal');
    expect(normalizeStopType('cocktail bar'), 'drinks');
    expect(normalizeStopType('petrol'), 'fuel');
    expect(normalizeStopType('concert'), 'event');
    expect(normalizeStopType(null), 'event');
  });

  test('isBookableUrl accepts only absolute http(s) links', () {
    expect(isBookableUrl('https://a.example/x'), isTrue);
    expect(isBookableUrl('http://a.example'), isTrue);
    expect(isBookableUrl('javascript:alert(1)'), isFalse);
    expect(isBookableUrl('/relative'), isFalse);
    expect(isBookableUrl(''), isFalse);
    expect(isBookableUrl(null), isFalse);
  });

  group('SupabaseWriteService.saveItinerary', () {
    test('inserts plan, stops, then bookings', () async {
      final rest = _FakeBackend();
      final id = await SupabaseWriteService(rest: rest).saveItinerary(_user, _plan());
      expect(id, isNotNull);
      expect(rest.calls,
          ['insert:itineraries', 'insert:itinerary_stops', 'insert:booking_status']);
      expect(rest.inserted['itineraries']!.single['id'], id);
      expect(rest.inserted['itinerary_stops']!.every((s) => s['itinerary_id'] == id), isTrue);
    });

    test('rolls the plan back when its stops cannot be saved', () async {
      final rest = _FakeBackend(failInsert: {'itinerary_stops'});
      final id = await SupabaseWriteService(rest: rest).saveItinerary(_user, _plan());
      expect(id, isNull);
      expect(rest.calls.last, startsWith('delete:itineraries:'));
    });

    test('a failed booking insert still saves the plan', () async {
      final rest = _FakeBackend(failInsert: {'booking_status'});
      expect(await SupabaseWriteService(rest: rest).saveItinerary(_user, _plan()), isNotNull);
    });

    test('a failed plan insert reports failure without further writes', () async {
      final rest = _FakeBackend(failInsert: {'itineraries'});
      expect(await SupabaseWriteService(rest: rest).saveItinerary(_user, _plan()), isNull);
      expect(rest.calls, ['insert:itineraries']);
    });

    test('notifies listeners after a save', () async {
      final before = SupabaseWriteService.changes.value;
      await SupabaseWriteService(rest: _FakeBackend()).saveItinerary(_user, _plan());
      expect(SupabaseWriteService.changes.value, before + 1);
    });
  });

  group('updateBookingStatus', () {
    test('writes status and updated_at', () async {
      final local = _FakeBackend();
      final ok = await SupabaseWriteService(rest: _FakeBackend(), local: local)
          .updateBookingStatus('b1', 'confirmed');
      expect(ok, isTrue);
      expect(local.updates['b1']!['status'], 'confirmed');
      expect(DateTime.tryParse(local.updates['b1']!['updated_at'] as String), isNotNull);
    });

    test('rejects values outside booking_status_enum', () async {
      final local = _FakeBackend();
      expect(
          await SupabaseWriteService(local: local).updateBookingStatus('b1', 'booked'), isFalse);
      expect(local.calls, isEmpty);
    });
  });

  test('upload errors: constraint/RLS errors are fatal, others retried', () {
    expect(isFatalUploadError('23505'), isTrue); // unique violation
    expect(isFatalUploadError('22P02'), isTrue); // invalid enum / uuid text
    expect(isFatalUploadError('42501'), isTrue); // RLS
    expect(isFatalUploadError('PGRST204'), isTrue); // unknown column
    expect(isFatalUploadError('08006'), isFalse); // connection failure
    expect(isFatalUploadError(null), isFalse);
  });

  test('sync indicator status mapping', () {
    expect(mapSyncState(), SyncStatus.offline);
    expect(mapSyncState(connecting: true), SyncStatus.syncing);
    expect(mapSyncState(connected: true, hasSynced: false), SyncStatus.syncing);
    expect(mapSyncState(connected: true, hasSynced: true, downloading: true), SyncStatus.syncing);
    expect(mapSyncState(connected: true, hasSynced: true), SyncStatus.synced);
  });
}
