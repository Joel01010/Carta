import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mosaic/screens/plan_screen.dart';

Map<String, dynamic> _itin(String id, String date, String title, {String created = ''}) => {
      'id': id,
      'user_id': 'u',
      'date': date,
      'title': title,
      'total_cost_estimate': 1200,
      'created_at': created,
    };

Map<String, dynamic> _stop(String id, String itin, int seq, String name, String type) => {
      'id': id,
      'itinerary_id': itin,
      'sequence_order': seq,
      'time': '${6 + seq}:00 PM',
      'stop_type': type,
      'name': name,
      'address': 'Addr $seq',
    };

class _FakePlans extends PlanRepository {
  _FakePlans(this.plans, {this.error});
  List<SavedPlan> plans;
  final Object? error;
  final ratings = <String>[];
  final deleted = <String>[];

  @override
  Stream<List<SavedPlan>> watchPlans(String userId) =>
      error != null ? Stream.error(error!) : Stream.value(plans);

  @override
  Future<bool> rateStop(String stopId, String rating) async {
    ratings.add('$stopId=$rating');
    return true;
  }

  @override
  Future<bool> deletePlan(SavedPlan plan) async {
    deleted.add(plan.id);
    return true;
  }
}

void main() {
  final now = DateTime.now();
  String day(int offset) {
    final d = now.add(Duration(days: offset));
    return '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
  }

  test('groupPlans attaches stops in sequence order and drops orphans', () {
    final plans = groupPlans(
      [_itin('a', '2026-12-19', 'A')],
      [
        _stop('s2', 'a', 2, 'Dinner', 'meal'),
        _stop('s1', 'a', 1, 'Gig', 'event'),
        _stop('x', 'gone', 1, 'Orphan', 'event'),
      ],
    );
    expect(plans.single.stops.map((s) => s['id']), ['s1', 's2']);
  });

  test('sortPlans: upcoming soonest first, then past most recent first', () {
    final n = DateTime(2026, 12, 17);
    final sorted = sortPlans([
      SavedPlan(_itin('past-old', '2026-11-01', ''), const []),
      SavedPlan(_itin('next-week', '2026-12-24', ''), const []),
      SavedPlan(_itin('today', '2026-12-17', ''), const []),
      SavedPlan(_itin('past-recent', '2026-12-10', ''), const []),
    ], now: n);
    expect(sorted.map((p) => p.id), ['today', 'next-week', 'past-recent', 'past-old']);
  });

  test('stopRowToItem keeps the stop id and maps emoji', () {
    final item = stopRowToItem(_stop('s1', 'a', 1, 'Gig', 'event'));
    expect(item.id, 's1');
    expect(item.title, 'Gig');
    expect(item.emoji, '🎭');
    expect(item.location, 'Addr 1');
  });

  testWidgets('renders saved plans as a timeline of stops', (tester) async {
    final repo = _FakePlans(groupPlans(
      [_itin('a', day(0), 'Tonight out'), _itin('b', day(3), 'Later plan')],
      [
        _stop('s1', 'a', 1, 'Indie Gig', 'event'),
        _stop('s2', 'a', 2, 'Biryani House', 'meal'),
        _stop('s3', 'b', 1, 'Museum', 'event'),
      ],
    ));
    await tester.pumpWidget(MaterialApp(home: PlanScreen(repository: repo, userId: 'u')));
    await tester.pumpAndSettle();

    expect(find.text('Tonight out'), findsOneWidget);
    expect(find.text('Later plan'), findsOneWidget);
    expect(find.text('Today · 2 stops'), findsOneWidget);
    // The first (upcoming) plan is expanded with its route in order.
    expect(find.text("Tonight's Route"), findsOneWidget);
    expect(find.text('Indie Gig'), findsOneWidget);
    expect(find.text('Biryani House'), findsOneWidget);
    expect(tester.getTopLeft(find.text('Indie Gig')).dy,
        lessThan(tester.getTopLeft(find.text('Biryani House')).dy));
    // Collapsed plan's stops aren't shown until expanded.
    expect(find.text('Museum'), findsNothing);
    await tester.ensureVisible(find.text('Later plan'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Later plan'));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.text('Museum'), 200,
        scrollable: find.byType(Scrollable).first);
    expect(find.text('Museum'), findsOneWidget);
  });

  testWidgets('swiping a stop rates that stop', (tester) async {
    final repo = _FakePlans(groupPlans(
      [_itin('a', day(0), 'Tonight out')],
      [
        _stop('s1', 'a', 1, 'Indie Gig', 'event'),
        _stop('s2', 'a', 2, 'Biryani House', 'meal'),
      ],
    ));
    await tester.pumpWidget(MaterialApp(home: PlanScreen(repository: repo, userId: 'u')));
    await tester.pumpAndSettle();

    await tester.drag(find.text('Biryani House'), const Offset(500, 0));
    await tester.pumpAndSettle();
    expect(repo.ratings, ['s2=liked']);
    expect(find.textContaining('Liked Biryani House'), findsOneWidget);

    await tester.drag(find.text('Indie Gig'), const Offset(-500, 0));
    await tester.pumpAndSettle();
    expect(repo.ratings, ['s2=liked', 's1=skipped']);
    // Stops stay in the plan after rating.
    expect(find.text('Indie Gig'), findsOneWidget);
    expect(find.text('Biryani House'), findsOneWidget);
  });

  testWidgets('delete asks for confirmation', (tester) async {
    final repo = _FakePlans(groupPlans([_itin('a', day(1), 'Tomorrow plan')],
        [_stop('s1', 'a', 1, 'Gig', 'event')]));
    await tester.pumpWidget(MaterialApp(home: PlanScreen(repository: repo, userId: 'u')));
    await tester.pumpAndSettle();
    expect(find.text('Tomorrow · 1 stop'), findsOneWidget);

    await tester.tap(find.text('Delete plan'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    expect(repo.deleted, ['a']);
  });

  testWidgets('empty and error states', (tester) async {
    await tester.pumpWidget(MaterialApp(home: PlanScreen(repository: _FakePlans([]), userId: 'u')));
    await tester.pumpAndSettle();
    expect(find.text('No plans yet'), findsOneWidget);

    await tester.pumpWidget(MaterialApp(
        home: PlanScreen(
            key: const ValueKey('err'),
            repository: _FakePlans([], error: Exception('offline')),
            userId: 'u')));
    await tester.pumpAndSettle();
    expect(find.text("Couldn't load your plans"), findsOneWidget);
  });
}
