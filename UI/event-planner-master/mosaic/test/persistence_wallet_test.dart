import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mosaic/screens/wallet_screen.dart';

/// In-memory bookings; status changes are applied and re-emitted.
class _FakeBookings extends BookingRepository {
  _FakeBookings(this.rows, {this.failUpdates = false, this.error});

  List<Booking> rows;
  final bool failUpdates;
  final Object? error;
  final updates = <String>[];

  @override
  Stream<List<Booking>> watchBookings(String userId) {
    if (error != null) return Stream.error(error!);
    return Stream.value(List.of(rows));
  }

  @override
  Future<bool> updateStatus(String bookingId, String status) async {
    updates.add('$bookingId=$status');
    if (failUpdates) return false;
    rows = [
      for (final b in rows)
        b.id == bookingId
            ? Booking(
                id: b.id,
                status: status,
                url: b.url,
                stopName: b.stopName,
                stopTime: b.stopTime,
                planTitle: b.planTitle,
                planDate: b.planDate,
              )
            : b,
    ];
    return true;
  }
}

final _gig = Booking.fromRow({
  'id': 'b1',
  'itinerary_stop_id': 'stop-1',
  'status': 'pending',
  'external_booking_url': 'https://tickets.example.com/gig',
  'stop_name': 'Indie Gig',
  'stop_time': '7:00 PM',
  'plan_title': 'Saturday night',
  'plan_date': '2026-12-19',
});

Future<void> _pump(WidgetTester tester, Widget screen) async {
  await tester.pumpWidget(MaterialApp(home: screen));
  await tester.pumpAndSettle();
}

void main() {
  test('Booking.fromRow falls back for unknown status and missing stop name', () {
    final b = Booking.fromRow({'id': 'x', 'itinerary_stop_id': 'abcdef123456', 'status': 'weird'});
    expect(b.status, 'pending');
    expect(b.stopName, 'Booking #abcdef12');
  });

  testWidgets('shows bookings with their stop, plan and status', (tester) async {
    await _pump(tester, WalletScreen(repository: _FakeBookings([_gig]), userId: 'u'));
    expect(find.text('Indie Gig'), findsOneWidget);
    expect(find.text('Saturday night · 2026-12-19 · 7:00 PM'), findsOneWidget);
    expect(find.text('PENDING'), findsOneWidget);
    expect(find.text('Open'), findsOneWidget);
  });

  testWidgets('marking a booking as booked updates its status', (tester) async {
    final repo = _FakeBookings([_gig]);
    await _pump(tester, WalletScreen(repository: repo, userId: 'u'));

    await tester.tap(find.byKey(const ValueKey('booking-b1-confirmed')));
    await tester.pumpAndSettle();

    expect(repo.updates, ['b1=confirmed']);
    expect(find.text('CONFIRMED'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('booking-b1-cancelled')));
    await tester.pumpAndSettle();
    expect(repo.updates, ['b1=confirmed', 'b1=cancelled']);
    expect(find.text('CANCELLED'), findsOneWidget);
  });

  testWidgets('a failed status update tells the user', (tester) async {
    final repo = _FakeBookings([_gig], failUpdates: true);
    await _pump(tester, WalletScreen(repository: repo, userId: 'u'));
    await tester.tap(find.byKey(const ValueKey('booking-b1-confirmed')));
    await tester.pumpAndSettle();
    expect(find.textContaining("Couldn't update the booking"), findsOneWidget);
    expect(find.text('PENDING'), findsOneWidget);
  });

  testWidgets('Open launches the booking page', (tester) async {
    final opened = <Uri>[];
    await _pump(
      tester,
      WalletScreen(
        repository: _FakeBookings([_gig]),
        userId: 'u',
        openLink: (uri) async {
          opened.add(uri);
          return true;
        },
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    expect(opened, [Uri.parse('https://tickets.example.com/gig')]);
  });

  testWidgets('no Open button for bookings without a valid link', (tester) async {
    final noLink = Booking.fromRow({
      'id': 'b2',
      'itinerary_stop_id': 's',
      'status': 'confirmed',
      'external_booking_url': 'javascript:alert(1)',
      'stop_name': 'Comedy',
    });
    await _pump(tester, WalletScreen(repository: _FakeBookings([noLink]), userId: 'u'));
    expect(find.text('Comedy'), findsOneWidget);
    expect(find.text('Open'), findsNothing);
  });

  testWidgets('empty and error states', (tester) async {
    await _pump(tester, WalletScreen(repository: _FakeBookings([]), userId: 'u'));
    expect(find.text('No bookings yet'), findsOneWidget);

    await _pump(
      tester,
      WalletScreen(
          key: const ValueKey('err'),
          repository: _FakeBookings([], error: Exception('offline')),
          userId: 'u'),
    );
    expect(find.text("Couldn't load your bookings"), findsOneWidget);
  });

  testWidgets('shows a spinner while loading', (tester) async {
    final pending = StreamController<List<Booking>>();
    addTearDown(pending.close);
    await tester.pumpWidget(MaterialApp(
      home: WalletScreen(repository: _StreamBookings(pending.stream), userId: 'u'),
    ));
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    pending.add([_gig]);
    await tester.pumpAndSettle();
    expect(find.text('Indie Gig'), findsOneWidget);
  });
}

class _StreamBookings extends BookingRepository {
  _StreamBookings(this.stream);
  final Stream<List<Booking>> stream;
  @override
  Stream<List<Booking>> watchBookings(String userId) => stream;
}
