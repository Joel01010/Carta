import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mosaic/models/chat_response.dart';
import 'package:mosaic/screens/home_screen.dart';
import 'package:mosaic/screens/map_screen.dart';
import 'package:mosaic/screens/onboarding_screen.dart';
import 'package:mosaic/screens/settings_screen.dart';
import 'package:mosaic/services/local_store.dart';
import 'package:mosaic/services/carta_api_service.dart';
import 'package:mosaic/widgets/itinerary_bottom_sheet.dart';
import 'package:mosaic/widgets/report_dialog.dart';

const _itinerary = ItineraryModel(
  title: 'A long Saturday plan across Chennai with food, art and the beach',
  date: '2026-12-19',
  totalCostEstimate: 12500,
  summary: 'Breakfast, a gallery, lunch by the sea and an evening concert.',
  stops: [
    StopModel(
        time: '09:00 AM', stopType: 'meal', name: 'Murugan Idli Shop, T Nagar branch',
        address: 'G N Chetty Road, T Nagar', lat: 13.04, lng: 80.23, costEstimate: 300),
    StopModel(
        time: '11:30 AM', stopType: 'event', name: 'DakshinaChitra Heritage Museum',
        address: 'East Coast Road', lat: 12.82, lng: 80.24, costEstimate: 2500),
    StopModel(
        time: '07:00 PM', stopType: 'drinks', name: 'Rooftop bar',
        address: 'Besant Nagar', costEstimate: 9700),
  ],
);

class _FakeApi extends CartaApiService {
  _FakeApi() : super(apiKey: () => 'key');

  @override
  Future<ChatResponse> sendChat({
    required String message,
    Map<String, dynamic>? previousItinerary,
    bool regenerate = false,
  }) async =>
      const ChatResponse(
          reply: 'Here is a plan with a long reply text to check wrapping on small phones.',
          itinerary: _itinerary);
}


Future<void> _pumpScaled(WidgetTester tester, Widget home, double scale) async {
  // A small Android phone: 360 x 640 dp.
  tester.view.physicalSize = const Size(1080, 1920);
  tester.view.devicePixelRatio = 3.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(MaterialApp(
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(context).copyWith(
        textScaler: TextScaler.linear(scale),
        disableAnimations: true,
      ),
      child: child!,
    ),
    home: home,
  ));
  await tester.pump(const Duration(milliseconds: 300));
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 500));
  }
}

void main() {
  for (final scale in [1.5, 2.0]) {
    group('text scale $scale', () {
      testWidgets('onboarding', (tester) async {
        await _pumpScaled(
            tester,
            OnboardingScreen(onComplete: () {}, userId: () => 'u', saveProfile: (_) async {}),
            scale);
        expect(tester.takeException(), isNull);
      });

      testWidgets('settings', (tester) async {
        final store = LocalStore(file: MemoryStoreFile());
        await store.load();
        await store.setGeminiApiKey('k');
        await _pumpScaled(tester, SettingsScreen(store: store), scale);
        expect(tester.takeException(), isNull);
      });

      testWidgets('home chat, events hub and itinerary sheet', (tester) async {
        await _pumpScaled(
            tester,
            HomeScreen(
              api: _FakeApi(),
              userId: () => 'u',
              saveItinerary: (_, __) async => 'id',
              onSessionExpired: () async {},
            ),
            scale);
        expect(tester.takeException(), isNull);

        await tester.enterText(find.byType(TextField), 'Plan my Saturday');
        await tester.tap(find.byTooltip('Send'));
        await _settle(tester);
        expect(find.byType(ItineraryBottomSheet), findsOneWidget);
        expect(tester.takeException(), isNull);

        // Save → Daily Plan timeline renders too.
        await tester.tap(find.text('Save Plan'));
        await _settle(tester);
        await tester.scrollUntilVisible(find.text('Daily Plan'), 200,
            scrollable: find.byType(Scrollable).first);
        await tester.pump();
        expect(tester.takeException(), isNull);
      });

      testWidgets('report dialog', (tester) async {
        await _pumpScaled(
          tester,
          Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => showDialog<void>(
                    context: context,
                    builder: (_) => ReportDialog(
                        messageText: 'x',
                        sender: ({required reason, messageText, itineraryTitle}) async {})),
                child: const Text('open'),
              ),
            ),
          ),
          scale,
        );
        await tester.tap(find.text('open'));
        await tester.pump(const Duration(milliseconds: 500));
        expect(tester.takeException(), isNull);
      });
    });
  }

  group('SettingsScreen', () {
    testWidgets('saves the Gemini key', (tester) async {
      final store = LocalStore(file: MemoryStoreFile());
      await store.load();
      await _pumpScaled(tester, SettingsScreen(store: store), 1.0);
      await tester.enterText(find.byKey(const ValueKey('gemini-key')), ' new-key ');
      await tester.tap(find.byKey(const ValueKey('save-key')));
      await tester.pumpAndSettle();
      expect(store.geminiApiKey, 'new-key');
      expect(find.text('API key saved.'), findsOneWidget);
    });

    testWidgets('delete all data needs confirmation, then erases everything',
        (tester) async {
      final file = MemoryStoreFile();
      final store = LocalStore(file: file);
      await store.load();
      await store.saveProfile({'city': 'Chennai'});
      await _pumpScaled(tester, SettingsScreen(store: store), 1.0);
      await tester.tap(find.text('Delete all my data'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(store.hasProfile, isTrue);

      await tester.tap(find.text('Delete all my data'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete permanently'));
      await tester.pumpAndSettle();
      expect(store.hasProfile, isFalse);
      expect(file.contents, isNull);
    });
  });

  group('MapScreen.validStops', () {
    test('drops missing, 0,0 and out-of-range coordinates', () {
      final stops = MapScreen.validStops([
        {'name': 'ok', 'lat': 13.0, 'lng': 80.2},
        {'name': 'zero', 'lat': 0, 'lng': 0},
        {'name': 'missing'},
        {'name': 'bad', 'lat': 200, 'lng': 80},
      ]);
      expect(stops.map((s) => s.name), ['ok']);
      expect(MapScreen.hasMappableStops(_itinerary), isTrue);
    });
  });
}
