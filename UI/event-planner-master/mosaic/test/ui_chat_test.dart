import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mosaic/models/chat_response.dart';
import 'package:mosaic/screens/home_screen.dart';
import 'package:mosaic/services/carta_api_service.dart';
import 'package:mosaic/widgets/itinerary_bottom_sheet.dart';
import 'package:mosaic/widgets/itinerary_card.dart';

const _itinerary = ItineraryModel(
  title: 'Saturday in Chennai',
  date: '2026-12-19',
  totalCostEstimate: 1800,
  summary: 'Breakfast, a gallery and the beach.',
  stops: [
    StopModel(
        time: '09:00', stopType: 'meal', name: 'Murugan Idli Shop',
        address: 'T Nagar', lat: 13.04, lng: 80.23, costEstimate: 300),
    StopModel(
        time: '11:30', stopType: 'event', name: 'DakshinaChitra',
        address: 'ECR', lat: 12.82, lng: 80.24, costEstimate: 500),
    StopModel(
        time: '18:00', stopType: 'drinks', name: 'Beach cafe',
        address: 'Besant Nagar', lat: 0, lng: 0, costEstimate: 1000),
  ],
);

class _Call {
  final String message;
  final Map<String, dynamic>? previousItinerary;
  final bool regenerate;
  _Call(this.message, this.previousItinerary, this.regenerate);
}

/// Fake backend: returns [responses] in order, or throws [error].
class _FakeApi extends CartaApiService {
  _FakeApi({this.error}) : super(apiKey: () => 'key');

  final Object? error;
  final calls = <_Call>[];
  Completer<void>? gate;

  @override
  Future<ChatResponse> sendChat({
    required String message,
    Map<String, dynamic>? previousItinerary,
    bool regenerate = false,
  }) async {
    calls.add(_Call(message, previousItinerary, regenerate));
    if (gate != null) await gate!.future;
    if (error != null) throw error!;
    return const ChatResponse(reply: 'Here is your Saturday!', itinerary: _itinerary);
  }
}

void _usePhoneSize(WidgetTester tester) {
  tester.view.physicalSize = const Size(1080, 1920);
  tester.view.devicePixelRatio = 3.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}


Future<void> _pumpHome(
  WidgetTester tester,
  CartaApiService api, {
  Future<void> Function()? onSessionExpired,
}) async {
  _usePhoneSize(tester);
  await tester.pumpWidget(MaterialApp(
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(context).copyWith(disableAnimations: true),
      child: child!,
    ),
    home: HomeScreen(
      api: api,
      userId: () => 'user-1',
      saveItinerary: (_, __) async => 'itin-1',
      onSessionExpired: onSessionExpired ?? () async {},
    ),
  ));
}

Future<void> _send(WidgetTester tester, String text) async {
  await tester.enterText(find.byType(TextField), text);
  await tester.tap(find.byTooltip('Send'));
  await tester.pump();
}

/// Lets futures and the bottom-sheet animation finish.
Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 500));
  }
}

void main() {
  group('HomeScreen chat', () {
    testWidgets('send → loading → reply → itinerary bottom sheet', (tester) async {
      final api = _FakeApi()..gate = Completer<void>();
      await _pumpHome(tester, api);

      await _send(tester, 'Plan my Saturday');
      expect(find.text('Plan my Saturday'), findsOneWidget);
      expect(find.text('Carta is planning…'), findsOneWidget);
      expect(api.calls.single.previousItinerary, isNull);
      expect(api.calls.single.regenerate, isFalse);

      api.gate!.complete();
      await _settle(tester);

      expect(find.text('Here is your Saturday!'), findsOneWidget);
      expect(find.byType(ItineraryBottomSheet), findsOneWidget);
      expect(find.text('Save Plan'), findsOneWidget);
      expect(find.text('Regenerate'), findsOneWidget);
      expect(find.text('₹1800'), findsWidgets);
      await tester.scrollUntilVisible(
        find.text('View on map'),
        100,
        scrollable: find
            .descendant(
                of: find.byType(ItineraryBottomSheet), matching: find.byType(Scrollable))
            .first,
      );
      expect(find.text('View on map'), findsOneWidget);
      expect(find.textContaining('Ask for them in the chat'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('Regenerate sends regenerate:true with the current plan', (tester) async {
      final api = _FakeApi();
      await _pumpHome(tester, api);
      await _send(tester, 'Plan my Saturday');
      await _settle(tester);

      await tester.tap(find.text('Regenerate'));
      await _settle(tester);

      expect(api.calls, hasLength(2));
      expect(api.calls.last.regenerate, isTrue);
      expect(api.calls.last.previousItinerary?['title'], 'Saturday in Chennai');
    });

    testWidgets('follow-up messages send previous_itinerary', (tester) async {
      final api = _FakeApi();
      await _pumpHome(tester, api);
      await _send(tester, 'Plan my Saturday');
      await _settle(tester);
      // Close the sheet.
      Navigator.of(tester.element(find.byType(ItineraryBottomSheet))).pop();
      await _settle(tester);

      await _send(tester, 'Make it cheaper');
      await _settle(tester);
      expect(api.calls.last.message, 'Make it cheaper');
      expect(api.calls.last.regenerate, isFalse);
      expect(api.calls.last.previousItinerary?['stops'], hasLength(3));
    });

    testWidgets('offline shows the internet-connection message', (tester) async {
      final api = _FakeApi(
          error: const CartaApiException(CartaApiService.offlineMessage,
              kind: CartaApiErrorKind.network));
      await _pumpHome(tester, api);
      await _send(tester, 'Plan my Saturday');
      await _settle(tester);
      expect(find.textContaining('needs an internet connection'), findsOneWidget);
      expect(find.byType(ItineraryBottomSheet), findsNothing);
      // The input is usable again.
      expect(find.text('Type below to start'), findsOneWidget);
    });

    testWidgets('timeout shows a try-again message', (tester) async {
      final api = _FakeApi(
          error: const CartaApiException(CartaApiService.timeoutMessage,
              kind: CartaApiErrorKind.timeout));
      await _pumpHome(tester, api);
      await _send(tester, 'Plan my Saturday');
      await _settle(tester);
      expect(find.textContaining('That took too long'), findsOneWidget);
    });

    testWidgets('a missing or rejected API key explains it and opens Settings', (tester) async {
      var opened = 0;
      final api = _FakeApi(
          error: const CartaApiException(CartaApiService.missingKeyMessage,
              kind: CartaApiErrorKind.auth));
      await _pumpHome(tester, api, onSessionExpired: () async => opened++);
      await _send(tester, 'Plan my Saturday');
      await _settle(tester);
      expect(opened, 1);
      expect(find.textContaining('Gemini API key'), findsWidgets);
    });

    testWidgets('typed text is kept while a reply is loading', (tester) async {
      final api = _FakeApi()..gate = Completer<void>();
      await _pumpHome(tester, api);
      await _send(tester, 'Plan my Saturday');
      await tester.enterText(find.byType(TextField), 'and Sunday');
      await tester.tap(find.byTooltip('Send'));
      await tester.pump();
      expect(api.calls, hasLength(1));
      expect(find.text('and Sunday'), findsOneWidget);
      api.gate!.complete();
      await _settle(tester);
    });
  });

  group('CartaApiService (Gemini planner)', () {
    http.Response gemini(Object json) => http.Response(
        jsonEncode({
          'candidates': [
            {
              'content': {
                'parts': [
                  {'text': jsonEncode(json)}
                ]
              }
            }
          ]
        }),
        200,
        headers: {'content-type': 'application/json'});

    final intent = {
      'wants_plan': true,
      'reply': '',
      'city': 'Chennai',
      'area': 'Besant Nagar',
      'date': '2026-12-19',
      'start_time': '19:00',
      'budget': 1500,
      'mood': 'chill',
      'constraints': '',
    };
    final plan = {
      'reply': 'Here you go!',
      'itinerary': {
        'title': 'Beach evening',
        'date': '2026-12-19',
        'summary': 'Dinner then dessert',
        'total_cost_estimate': 999,
        'stops': [
          {'time': '21:00', 'stop_type': 'dessert', 'name': 'Sweet Spot', 'cost_estimate': 300, 'external_url': 'not-a-url'},
          {'time': '19:00', 'stop_type': 'restaurant', 'name': 'Ponnusamy Hotel', 'cost_estimate': 1400, 'external_url': ''},
        ],
      },
    };
    final overpass = {
      'elements': [
        {
          'type': 'node', 'lat': 13.0, 'lon': 80.27,
          'tags': {'name': 'Ponnusamy Hotel', 'amenity': 'restaurant', 'cuisine': 'indian',
                   'addr:street': '2nd Ave', 'website': 'https://ponnusamy.example'}
        },
        {'type': 'way', 'center': {'lat': 13.01, 'lon': 80.26},
         'tags': {'name': 'Elliots Beach Park', 'leisure': 'park'}},
        {'type': 'node', 'lat': 13.0, 'lon': 80.2, 'tags': {'amenity': 'cafe'}},
      ]
    };

    late List<http.Request> requests;
    CartaApiService planner(http.Response Function(http.Request req, int geminiCall) handler,
        {String key = 'test-key', List<Map<String, dynamic>> ratings = const []}) {
      requests = [];
      var geminiCalls = 0;
      return CartaApiService(
        client: MockClient((req) async {
          requests.add(req);
          if (req.url.host.contains('googleapis')) return handler(req, geminiCalls++);
          return handler(req, -1);
        }),
        apiKey: () => key,
        profile: () => {
              'city': 'Chennai',
              'budget_max': 2000,
              'max_distance_km': 10,
              'preferred_cuisines': ['Seafood'],
              'liked_event_types': ['Concerts'],
            },
        ratings: () => ratings,
        now: () => DateTime.utc(2026, 12, 19, 8),
      );
    }

    http.Response osm(http.Request req) {
      if (req.url.host.contains('nominatim')) {
        return http.Response(jsonEncode([{'lat': '13.0', 'lon': '80.27'}]), 200);
      }
      return http.Response(jsonEncode(overpass), 200);
    }

    test('plans with Gemini, grounded in OpenStreetMap places', () async {
      final api = planner((req, n) => n < 0 ? osm(req) : gemini(n == 0 ? intent : plan),
          ratings: [
            {'rating': 'liked', 'stop_name': 'Marina Cafe'},
            {'rating': 'skipped', 'stop_name': 'Loud Bar'},
          ]);
      final res = await api.sendChat(message: 'Chill evening in Besant Nagar under 1500');

      final it = res.itinerary!;
      expect(it.stops.map((s) => s.name), ['Ponnusamy Hotel', 'Sweet Spot']); // time order
      expect(it.stops.map((s) => s.stopType), ['meal', 'meal']); // normalised
      expect(it.stops.first.lat, 13.0); // matched to a real place
      expect(it.stops.first.externalUrl, 'https://ponnusamy.example');
      expect(it.stops.last.lat, isNull);
      expect(it.stops.last.externalUrl, isNull); // invalid links dropped
      expect(it.totalCostEstimate, 1700); // recomputed from stops
      expect(it.requestContext!['area'], 'Besant Nagar');
      expect(res.reply, contains('over your ₹1500 budget'));

      // The key goes in a header, never the URL; OSM requests identify the app.
      final g = requests.where((r) => r.url.host.contains('googleapis')).toList();
      expect(g, hasLength(2));
      expect(g.first.headers['x-goog-api-key'], 'test-key');
      expect(g.first.url.toString(), isNot(contains('test-key')));
      expect(g.first.url.path, contains('gemini-2.5-flash:generateContent'));
      final osmReqs = requests.where((r) => !r.url.host.contains('googleapis'));
      expect(osmReqs.every((r) => r.headers['User-Agent']!.startsWith('Carta/')), isTrue);

      // Places, tastes and past ratings reach the planning prompt.
      final prompt = jsonDecode(g.last.body)['contents'][0]['parts'][0]['text'] as String;
      expect(prompt, contains('Elliots Beach Park'));
      expect(prompt, contains('Seafood'));
      expect(prompt, contains('Marina Cafe'));
      expect(prompt, contains('Loud Bar'));
    });

    test('small talk gets a reply without a plan or place lookup', () async {
      final api = planner((req, n) => gemini({'wants_plan': false, 'reply': 'Hi! Where to tonight?'}));
      final res = await api.sendChat(message: 'hello');
      expect(res.itinerary, isNull);
      expect(res.reply, 'Hi! Where to tonight?');
      expect(requests, hasLength(1));
    });

    test('follow-ups keep the previous request context', () async {
      final api = planner((req, n) => n < 0
          ? osm(req)
          : gemini(n == 0 ? {'wants_plan': true, 'budget': 800} : plan));
      final res = await api.sendChat(
        message: 'make it cheaper',
        previousItinerary: {
          ..._itinerary.toJson(),
          'request_context': {'city': 'Chennai', 'area': 'Adyar', 'mood': 'romantic', 'budget': 3000},
        },
      );
      expect(res.itinerary!.requestContext!['area'], 'Adyar');
      expect(res.itinerary!.requestContext!['mood'], 'romantic');
      expect(res.itinerary!.requestContext!['budget'], 800);
      final prompt = jsonDecode(requests.last.body)['contents'][0]['parts'][0]['text'] as String;
      expect(prompt, contains('Current plan to modify'));
      expect(prompt, contains('Murugan Idli Shop'));
    });

    test('regenerate asks for a different plan', () async {
      final api = planner((req, n) => n < 0 ? osm(req) : gemini(n == 0 ? intent : plan));
      await api.sendChat(message: 'again', previousItinerary: _itinerary.toJson(), regenerate: true);
      final body = jsonDecode(requests.last.body);
      expect(body['contents'][0]['parts'][0]['text'], contains('clearly DIFFERENT'));
      expect(body['generationConfig']['temperature'], 1.0);
    });

    test('still plans when OpenStreetMap is unreachable', () async {
      final api = planner((req, n) =>
          n < 0 ? http.Response('busy', 504) : gemini(n == 0 ? intent : plan));
      final res = await api.sendChat(message: 'plan');
      expect(res.itinerary!.stops, hasLength(2));
      expect(res.itinerary!.stops.first.lat, isNull);
    });

    test('no API key: explains how to add one, without any request', () async {
      final api = planner((req, n) => gemini(intent), key: '');
      await expectLater(
        api.sendChat(message: 'plan'),
        throwsA(isA<CartaApiException>()
            .having((e) => e.kind, 'kind', CartaApiErrorKind.auth)
            .having((e) => e.message, 'message', contains('Settings'))),
      );
      expect(requests, isEmpty);
    });

    test('a rejected key is an auth error', () async {
      final api = planner((req, n) => http.Response(
          jsonEncode({
            'error': {
              'status': 'INVALID_ARGUMENT',
              'details': [{'reason': 'API_KEY_INVALID'}]
            }
          }),
          400));
      await expectLater(
        api.sendChat(message: 'plan'),
        throwsA(isA<CartaApiException>().having((e) => e.message, 'message', CartaApiService.badKeyMessage)),
      );
      expect(requests, hasLength(1)); // no pointless retry on the fallback model
    });

    test('a busy model falls back to the next one; quota errors are friendly', () async {
      final api = planner((req, n) => n < 0
          ? osm(req)
          : n == 0
              ? http.Response('{}', 503)
              : gemini(n == 1 ? {'wants_plan': false, 'reply': 'ok'} : plan));
      final res = await api.sendChat(message: 'hey');
      expect(res.reply, 'ok');
      expect(requests[1].url.path, contains('gemini-2.5-flash-lite'));

      final limited = planner((req, n) => http.Response('{}', 429));
      await expectLater(
        limited.sendChat(message: 'plan'),
        throwsA(isA<CartaApiException>().having((e) => e.message, 'message', CartaApiService.quotaMessage)),
      );
    });

    test('network failure becomes a friendly offline error', () async {
      final api = CartaApiService(
        client: MockClient((_) async => throw http.ClientException('Failed host lookup')),
        apiKey: () => 'k',
        profile: () => null,
        ratings: () => const [],
      );
      await expectLater(
        api.sendChat(message: 'x'),
        throwsA(isA<CartaApiException>()
            .having((e) => e.kind, 'kind', CartaApiErrorKind.network)
            .having((e) => e.message, 'message', CartaApiService.offlineMessage)),
      );
    });

    test('an unusable plan is reported, not shown', () {
      expect(() => CartaApiService.buildResponse({'reply': 'x'}, const {}, const []),
          throwsA(isA<CartaApiException>()));
      expect(
          () => CartaApiService.buildResponse(
              {'itinerary': {'stops': [{'name': ''}]}}, const {}, const []),
          throwsA(isA<CartaApiException>()));
    });

    test('parseOverpass skips unnamed places and mixes kinds', () {
      final many = {
        'elements': [
          for (var i = 0; i < 10; i++)
            {'lat': 1.0, 'lon': 2.0, 'tags': {'name': 'R$i', 'amenity': 'restaurant'}},
          {'lat': 1.0, 'lon': 2.0, 'tags': {'name': 'Cinema', 'amenity': 'cinema'}},
          {'lat': 1.0, 'lon': 2.0, 'tags': {'amenity': 'bar'}},
        ]
      };
      final places = CartaApiService.parseOverpass(many, limit: 3);
      expect(places.map((p) => p.name), ['R0', 'Cinema', 'R1']);
    });
  });

  testWidgets('ItineraryCard paints without errors', (tester) async {
    await tester.pumpWidget(const MaterialApp(
      home: Scaffold(
        body: Center(
          child: ItineraryCard(
            item: ItineraryItem(emoji: '🍽️', title: 'Idli', time: '09:00', location: 'T Nagar'),
          ),
        ),
      ),
    ));
    expect(tester.takeException(), isNull);
  });
}
