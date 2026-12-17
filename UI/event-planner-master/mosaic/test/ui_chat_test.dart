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
  _FakeApi({this.error}) : super(accessToken: () => 'token');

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

/// Lets futures, the bottom-sheet animation and SyncService's 2 s timer finish.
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

    testWidgets('401 asks the user to sign in again and signs them out', (tester) async {
      var expired = 0;
      final api = _FakeApi(
          error: const CartaApiException(CartaApiService.sessionExpiredMessage,
              statusCode: 401));
      await _pumpHome(tester, api, onSessionExpired: () async => expired++);
      await _send(tester, 'Plan my Saturday');
      await _settle(tester);
      expect(expired, 1);
      expect(find.textContaining('sign in again'), findsWidgets);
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

  group('CartaApiService.sendChat', () {
    Map<String, dynamic>? lastBody;

    CartaApiService serviceReturning(http.Response Function(http.Request) handler,
        {Future<String?> Function()? refresh}) {
      return CartaApiService(
        client: MockClient((req) async {
          lastBody = jsonDecode(req.body) as Map<String, dynamic>?;
          return handler(req);
        }),
        baseUrl: () => 'https://api.test',
        configError: () => null,
        accessToken: () => 'token',
        refreshAccessToken: refresh ?? () async => null,
      );
    }

    final ok = http.Response(
        jsonEncode({'reply': 'hi', 'itinerary': _itinerary.toJson()}), 200,
        headers: {'content-type': 'application/json'});

    test('only sends regenerate when true', () async {
      final api = serviceReturning((_) => ok);
      await api.sendChat(message: 'plan', previousItinerary: {'title': 't'});
      expect(lastBody, {'message': 'plan', 'previous_itinerary': {'title': 't'}});

      final api2 = serviceReturning((_) => ok);
      await api2.sendChat(message: 'again', regenerate: true);
      expect(lastBody, {'message': 'again', 'regenerate': true});
    });

    test('network failure becomes a friendly offline error', () async {
      final api = CartaApiService(
        client: MockClient((_) async => throw http.ClientException('Failed host lookup')),
        baseUrl: () => 'https://api.test',
        configError: () => null,
        accessToken: () => 'token',
      );
      await expectLater(
        api.sendChat(message: 'x'),
        throwsA(isA<CartaApiException>()
            .having((e) => e.kind, 'kind', CartaApiErrorKind.network)
            .having((e) => e.message, 'message', CartaApiService.offlineMessage)),
      );
    });

    test('401 that survives a refresh is an auth error', () async {
      final api = serviceReturning((_) => http.Response('{"error":"unauthorized"}', 401));
      await expectLater(
        api.sendChat(message: 'x'),
        throwsA(isA<CartaApiException>().having((e) => e.isAuthError, 'isAuthError', true)),
      );
    });

    test('backend error codes are not shown raw', () async {
      final api = serviceReturning((_) => http.Response('{"error":"report_failed"}', 500));
      await expectLater(
        api.sendChat(message: 'x'),
        throwsA(isA<CartaApiException>()
            .having((e) => e.message, 'message', isNot(contains('report_failed')))
            .having((e) => e.statusCode, 'statusCode', 500)),
      );
      final limited = serviceReturning((_) => http.Response('{"error":"rate_limited"}', 429));
      await expectLater(
        limited.sendChat(message: 'x'),
        throwsA(isA<CartaApiException>()
            .having((e) => e.message, 'message', contains('wait a moment'))),
      );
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
