import 'package:flutter_test/flutter_test.dart';
import 'package:mosaic/models/chat_response.dart';
import 'package:mosaic/services/local_store.dart';
import 'package:mosaic/screens/plan_screen.dart';
import 'package:mosaic/screens/wallet_screen.dart';
import 'package:mosaic/services/local_write_service.dart';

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

  group('LocalWriteService', () {
    late MemoryStoreFile file;
    late LocalStore store;
    late LocalWriteService svc;
    setUp(() async {
      file = MemoryStoreFile();
      store = LocalStore(file: file);
      await store.load();
      svc = LocalWriteService(store: store);
    });

    test('saves plan, stops and bookings, and persists them', () async {
      final ticks = store.changes.value;
      final id = await svc.saveItinerary(_user, _plan());
      expect(id, isNotNull);
      expect(store.rows('itineraries').single['id'], id);
      expect(store.rows('itinerary_stops'), hasLength(3));
      expect(store.rows('itinerary_stops').every((s) => s['itinerary_id'] == id), isTrue);
      expect(store.rows('booking_status'), hasLength(1));
      expect(store.changes.value, greaterThan(ticks));

      // A fresh store reading the same file sees the same data.
      final reopened = LocalStore(file: file);
      await reopened.load();
      expect(reopened.rows('itineraries').single['title'], 'Saturday night');
    });

    test('updateBookingStatus writes status and updated_at', () async {
      await svc.saveItinerary(_user, _plan());
      final bookingId = store.rows('booking_status').single['id'] as String;
      expect(await svc.updateBookingStatus(bookingId, 'confirmed'), isTrue);
      final b = store.rows('booking_status').single;
      expect(b['status'], 'confirmed');
      expect(DateTime.tryParse(b['updated_at'] as String), isNotNull);
    });

    test('updateBookingStatus rejects unknown values and ids', () async {
      expect(await svc.updateBookingStatus('b1', 'booked'), isFalse);
      expect(await svc.updateBookingStatus('missing', 'confirmed'), isFalse);
    });

    test('deletePlan removes its stops, bookings and ratings', () async {
      final id = await svc.saveItinerary(_user, _plan());
      final stopId = store.rows('itinerary_stops').first['id'] as String;
      expect(await svc.rateStop(stopId, 'liked'), isTrue);
      expect(await svc.deletePlan(id!), isTrue);
      for (final t in LocalStore.tables.where((t) => t != 'ai_reports')) {
        expect(store.rows(t), isEmpty, reason: t);
      }
      expect(await svc.deletePlan(id), isFalse);
    });

    test('rateStop keeps one rating per stop with its name', () async {
      await svc.saveItinerary(_user, _plan());
      final stop = store.rows('itinerary_stops').first;
      await svc.rateStop(stop['id'] as String, 'liked');
      await svc.rateStop(stop['id'] as String, 'skipped');
      final r = store.rows('stop_ratings').single;
      expect(r['rating'], 'skipped');
      expect(r['stop_name'], stop['name']);
      expect(await svc.rateStop('unknown', 'liked'), isFalse);
      expect(await svc.rateStop(stop['id'] as String, 'meh'), isFalse);
    });
  });

  group('LocalStore', () {
    test('profile, API key and deleteAll', () async {
      final file = MemoryStoreFile();
      final store = LocalStore(file: file);
      await store.load();
      expect(store.hasProfile, isFalse);
      await store.saveProfile({'user_id': localUserId, 'city': 'Chennai'});
      await store.setGeminiApiKey('  abc  ');
      expect(store.profile!['city'], 'Chennai');
      expect(store.geminiApiKey, 'abc');
      await store.deleteAll();
      expect(store.hasProfile, isFalse);
      expect(store.geminiApiKey, isEmpty);
      expect(file.contents, isNull);
    });

    test('a corrupt file starts empty instead of crashing', () async {
      final store = LocalStore(file: MemoryStoreFile('{not json'));
      await store.load();
      expect(store.hasProfile, isFalse);
      expect(store.rows('itineraries'), isEmpty);
    });

    test('newUuid makes v4 UUIDs', () {
      final id = newUuid();
      expect(RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$').hasMatch(id), isTrue);
      expect(newUuid(), isNot(id));
    });
  });

  test('My Plan and Wallet read live from the local store', () async {
    final store = LocalStore(file: MemoryStoreFile());
    await store.load();
    final svc = LocalWriteService(store: store);
    final plans = <List<SavedPlan>>[];
    final bookings = <List<Booking>>[];
    final s1 = LocalPlanRepository(store: store).watchPlans(_user).listen(plans.add);
    final s2 = LocalBookingRepository(store: store).watchBookings(_user).listen(bookings.add);
    await Future<void>.delayed(Duration.zero);
    expect(plans.last, isEmpty);

    final id = await svc.saveItinerary(_user, _plan());
    await Future<void>.delayed(Duration.zero);
    expect(plans.last.single.id, id);
    expect(plans.last.single.stops.map((s) => s['sequence_order']), [1, 2, 3]);
    final b = bookings.last.single;
    expect(b.stopName, 'Indie Gig');
    expect(b.planTitle, 'Saturday night');
    expect(b.status, 'pending');

    await svc.deletePlan(id!);
    await Future<void>.delayed(Duration.zero);
    expect(plans.last, isEmpty);
    expect(bookings.last, isEmpty);
    await s1.cancel();
    await s2.cancel();
  });
}
