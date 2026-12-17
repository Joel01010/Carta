import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mosaic/models/chat_response.dart';
import 'package:mosaic/services/supabase_write_service.dart';

/// Contract test between the backend and the app.
///
/// The fixture is the real /api/chat response produced by the backend's
/// offline end-to-end pipeline test (carta_backend/tests/test_pipeline_e2e.py).
/// If the backend changes its response shape, this test shows whether the app
/// can still read it and save it.
const _fixture = '../../../carta_backend/tests/fixtures/chat_response_example.json';

void main() {
  late Map<String, dynamic> raw;

  setUpAll(() {
    raw = jsonDecode(File(_fixture).readAsStringSync()) as Map<String, dynamic>;
  });

  test('app parses the backend chat response', () {
    final resp = ChatResponse.fromJson(raw);
    expect(resp.reply, isNotEmpty);
    final plan = resp.itinerary!;
    final rawPlan = raw['itinerary'] as Map<String, dynamic>;
    expect(plan.title, rawPlan['title']);
    expect(plan.date, rawPlan['date']);
    expect(plan.totalCostEstimate, (rawPlan['total_cost_estimate'] as num).round());
    expect(plan.stops, hasLength((rawPlan['stops'] as List).length));
    for (final s in plan.stops) {
      expect(s.name, isNotEmpty);
      expect(s.time, isNotEmpty);
      expect(s.lat, isNot(0.0), reason: 'backend fills coordinates');
    }
  });

  test('follow-up / regenerate echo keeps the request context', () {
    final plan = ChatResponse.fromJson(raw).itinerary!;
    final echoed = plan.toJson();
    expect(echoed['request_context'], (raw['itinerary'] as Map)['request_context']);
    expect(ItineraryModel.fromJson(echoed).toJson(), echoed);
  });

  test('a backend plan becomes rows the database accepts', () {
    final plan = ChatResponse.fromJson(raw).itinerary!;
    var n = 0;
    final rows = buildItineraryRows(
      '11111111-1111-4111-8111-111111111111',
      plan,
      newId: () => 'id-${n++}',
    );
    expect(rows.itinerary['saved'], isTrue);
    expect(rows.itinerary['date'], matches(RegExp(r'^\d{4}-\d{2}-\d{2}$')));
    expect(rows.stops, hasLength(plan.stops.length));
    for (final s in rows.stops) {
      expect(const ['meal', 'event', 'drinks', 'fuel'], contains(s['stop_type']));
      expect(s['name'], isNotEmpty);
      expect(s['time'], isNotEmpty);
      expect(s['sequence_order'], greaterThanOrEqualTo(1));
    }
  });
}
