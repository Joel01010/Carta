// Generates the Google Play phone screenshots from the real app screens with
// sample data (no backend, no Supabase). Run from the `mosaic` folder:
//
//   flutter test tool/store_screenshots
//
// The PNGs (1080 x 1920, 9:16) are written to tool/store_screenshots/out/;
// copy the ones you want to docs/store/screenshots/ (saved there without alpha).
// They show the app's own UI; only the data (plans, bookings, account) is
// sample data. Real-phone screenshots from the Play build are still better
// for the listing if you have them.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:mosaic/main.dart';
import 'package:mosaic/models/chat_response.dart';
import 'package:mosaic/screens/home_screen.dart';
import 'package:mosaic/screens/login_screen.dart';
import 'package:mosaic/screens/onboarding_screen.dart';
import 'package:mosaic/screens/plan_screen.dart';
import 'package:mosaic/screens/settings_screen.dart';
import 'package:mosaic/screens/wallet_screen.dart';
import 'package:mosaic/services/account_service.dart';
import 'package:mosaic/services/carta_api_service.dart';
import 'package:mosaic/theme/app_theme.dart';
import 'package:mosaic/widgets/itinerary_bottom_sheet.dart';

const _phonePixels = Size(1080, 1920);
const _dpr = 2.625; // 411 x 731 logical, like a Pixel phone.

const _itinerary = ItineraryModel(
  title: 'Chill Saturday in Indiranagar',
  date: '2026-12-19',
  totalCostEstimate: 1450,
  summary:
      'Filter coffee, a gallery walk, live music and dinner, all within 3 km.',
  stops: [
    StopModel(
        time: '4:30 PM',
        stopType: 'meal',
        name: 'Third Wave Coffee',
        address: '12th Main, Indiranagar',
        lat: 12.9719,
        lng: 77.6412,
        costEstimate: 250,
        durationMins: 45),
    StopModel(
        time: '5:30 PM',
        stopType: 'event',
        name: 'Gallery walk on 100 Feet Road',
        address: '100 Feet Road, Indiranagar',
        lat: 12.9784,
        lng: 77.6408,
        costEstimate: 0,
        durationMins: 60),
    StopModel(
        time: '7:00 PM',
        stopType: 'event',
        name: 'Acoustic night',
        address: 'CMH Road, Indiranagar',
        lat: 12.9781,
        lng: 77.6390,
        costEstimate: 500,
        durationMins: 90),
    StopModel(
        time: '9:00 PM',
        stopType: 'meal',
        name: 'South Indian dinner',
        address: 'Double Road, Indiranagar',
        lat: 12.9698,
        lng: 77.6369,
        costEstimate: 700,
        durationMins: 60),
  ],
);

class _SampleApi extends CartaApiService {
  _SampleApi() : super(accessToken: () => 'token');

  @override
  Future<ChatResponse> sendChat({
    required String message,
    Map<String, dynamic>? previousItinerary,
    bool regenerate = false,
  }) async =>
      const ChatResponse(
          reply:
              'Here is a relaxed evening under your budget, all close to Indiranagar.',
          itinerary: _itinerary);
}

class _SampleAccount extends AccountService {
  _SampleAccount() : super(api: _SampleApi());
  @override
  String? get email => 'priya@example.com';
  @override
  Future<void> signOut() async {}
  @override
  Future<void> deleteAccount() async {}
}

class _NoAuth implements LoginAuth {
  @override
  Future<void> signIn(String email, String password) async {}
  @override
  Future<SignUpOutcome> signUp(String email, String password) async =>
      SignUpOutcome.signedIn;
  @override
  Future<void> signInAnonymously() async {}
}

String _day(int offset) {
  final d = DateTime.now().add(Duration(days: offset));
  return '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
}

class _SamplePlans extends PlanRepository {
  @override
  Stream<List<SavedPlan>> watchPlans(String userId) {
    final itin = {
      'id': 'p1',
      'user_id': 'u',
      'date': _day(2),
      'title': _itinerary.title,
      'total_cost_estimate': _itinerary.totalCostEstimate,
      'created_at': '',
    };
    final stops = [
      for (var i = 0; i < _itinerary.stops.length; i++)
        {
          'id': 's$i',
          'itinerary_id': 'p1',
          'sequence_order': i + 1,
          'time': _itinerary.stops[i].time,
          'stop_type': _itinerary.stops[i].stopType,
          'name': _itinerary.stops[i].name,
          'address': _itinerary.stops[i].address,
          'cost_estimate': _itinerary.stops[i].costEstimate,
        },
    ];
    return Stream.value(groupPlans([itin], stops));
  }

  @override
  Future<bool> rateStop(String stopId, String rating) async => true;
  @override
  Future<bool> deletePlan(SavedPlan plan) async => true;
}

class _SampleBookings extends BookingRepository {
  @override
  Stream<List<Booking>> watchBookings(String userId) => Stream.value([
        Booking.fromRow({
          'id': 'b1',
          'itinerary_stop_id': 's2',
          'status': 'confirmed',
          'external_booking_url': 'https://example.com/tickets',
          'stop_name': 'Acoustic night',
          'stop_time': '7:00 PM',
          'plan_title': _itinerary.title,
          'plan_date': _day(2),
        }),
        Booking.fromRow({
          'id': 'b2',
          'itinerary_stop_id': 's3',
          'status': 'pending',
          'external_booking_url': 'https://example.com/table',
          'stop_name': 'South Indian dinner',
          'stop_time': '9:00 PM',
          'plan_title': _itinerary.title,
          'plan_date': _day(2),
        }),
        Booking.fromRow({
          'id': 'b3',
          'itinerary_stop_id': 'x1',
          'status': 'cancelled',
          'external_booking_url': 'https://example.com/comedy',
          'stop_name': 'Stand-up comedy',
          'stop_time': '8:00 PM',
          'plan_title': 'Friday with friends',
          'plan_date': _day(-5),
        }),
      ]);

  @override
  Future<bool> updateStatus(String bookingId, String status) async => true;
}

Future<void> _loadFonts() async {
  final flutterRoot = Platform.environment['FLUTTER_ROOT'] ??
      File(Platform.resolvedExecutable)
          .parent
          .parent
          .parent
          .parent
          .parent
          .parent
          .path;
  final fonts = '$flutterRoot/bin/cache/artifacts/material_fonts';
  Future<void> load(String family, List<String> files) async {
    final loader = FontLoader(family);
    for (final f in files) {
      final bytes = File(f).readAsBytesSync();
      loader.addFont(Future.value(ByteData.view(bytes.buffer)));
    }
    await loader.load();
  }

  await load('MaterialIcons', ['$fonts/MaterialIcons-Regular.otf']);
  await load('Roboto', [
    '$fonts/Roboto-Regular.ttf',
    '$fonts/Roboto-Medium.ttf',
    '$fonts/Roboto-Bold.ttf',
  ]);
  // Same families google_fonts registers for the bundled Outfit files; these
  // copies add the rupee sign (see make_test_fonts.py).
  const outfit = {
    'regular': 'Regular',
    '500': 'Medium',
    '600': 'SemiBold',
    '700': 'Bold',
    '800': 'ExtraBold',
  };
  for (final e in outfit.entries) {
    await load('Outfit_${e.key}',
        ['tool/store_screenshots/fonts/Outfit-${e.value}.ttf']);
  }
  // google_fonts lists plain 'Outfit' as the fallback family. The test renderer
  // has no system fallback, so put the emoji the app uses there (a phone draws
  // them with its own Noto Color Emoji).
  await load(
      'Outfit', ['tool/store_screenshots/fonts/NotoColorEmoji-subset.ttf']);
}

Future<void> _shoot(WidgetTester tester, Widget home, String name,
    {Future<void> Function(WidgetTester)? interact}) async {
  tester.view.physicalSize = _phonePixels;
  tester.view.devicePixelRatio = _dpr;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  await tester.pumpWidget(RepaintBoundary(
      key: const ValueKey('shot'),
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: AppTheme.dark,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: true),
          child: child!,
        ),
        home: home,
      )));
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 500));
  }
  if (interact != null) await interact(tester);
  await tester.runAsync(() => GoogleFonts.pendingFonts());
  for (var i = 0; i < 4; i++) {
    await tester.pump(const Duration(milliseconds: 500));
  }
  final boundary = tester
      .renderObject<RenderRepaintBoundary>(find.byKey(const ValueKey('shot')));
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: _dpr);
    final png = await image.toByteData(format: ui.ImageByteFormat.png);
    final out = File('tool/store_screenshots/out/$name.png')
      ..parent.createSync(recursive: true);
    out.writeAsBytesSync(png!.buffer.asUint8List());
  });
}

void main() {
  setUpAll(() async {
    GoogleFonts.config.allowRuntimeFetching = false;
    await _loadFonts();
  });

  testWidgets('1 login', (tester) async {
    await _shoot(
        tester, LoginScreen(onLoginSuccess: () {}, auth: _NoAuth()), '1_login');
  });

  testWidgets('2 chat with plan', (tester) async {
    await _shoot(
      tester,
      MainShell(screens: [
        HomeScreen(
          api: _SampleApi(),
          userId: () => 'u',
          saveItinerary: (_, __) async => 'p1',
          onSessionExpired: () async {},
        ),
        const SizedBox(),
        const SizedBox(),
      ]),
      '2_chat_plan',
      interact: (tester) async {
        await tester.enterText(find.byType(TextField),
            'Chill Saturday evening near Indiranagar under ₹1500');
        await tester.tap(find.byTooltip('Send'));
        for (var i = 0; i < 6; i++) {
          await tester.pump(const Duration(milliseconds: 500));
        }
      },
    );
  });

  testWidgets('7 chat conversation', (tester) async {
    await _shoot(
      tester,
      MainShell(screens: [
        HomeScreen(
          api: _SampleApi(),
          userId: () => 'u',
          saveItinerary: (_, __) async => 'p1',
          onSessionExpired: () async {},
        ),
        const SizedBox(),
        const SizedBox(),
      ]),
      '7_chat_conversation',
      interact: (tester) async {
        await tester.enterText(find.byType(TextField),
            'Chill Saturday evening near Indiranagar under ₹1500');
        await tester.tap(find.byTooltip('Send'));
        for (var i = 0; i < 6; i++) {
          await tester.pump(const Duration(milliseconds: 500));
        }
        // Close the plan sheet to show the conversation behind it.
        Navigator.of(tester.element(find.byType(ItineraryBottomSheet))).pop();
        for (var i = 0; i < 4; i++) {
          await tester.pump(const Duration(milliseconds: 500));
        }
      },
    );
  });

  testWidgets('3 my plan', (tester) async {
    await _shoot(
      tester,
      MainShell(initialTab: 1, screens: [
        const SizedBox(),
        PlanScreen(repository: _SamplePlans(), userId: 'u'),
        const SizedBox(),
      ]),
      '3_my_plan',
    );
  });

  testWidgets('4 wallet', (tester) async {
    await _shoot(
      tester,
      MainShell(initialTab: 2, screens: [
        const SizedBox(),
        const SizedBox(),
        WalletScreen(repository: _SampleBookings(), userId: 'u'),
      ]),
      '4_wallet',
    );
  });

  testWidgets('5 settings', (tester) async {
    await _shoot(
        tester, SettingsScreen(account: _SampleAccount()), '5_settings');
  });

  testWidgets('6 onboarding', (tester) async {
    await _shoot(
      tester,
      OnboardingScreen(
          onComplete: () {}, saveProfile: (_) async {}, userId: () => 'u'),
      '6_onboarding',
      interact: (tester) async {
        await tester.enterText(find.byType(TextField), 'Bengaluru');
        for (final chip in [
          'South Indian',
          'Street Food',
          'Concerts',
          'Stand-up'
        ]) {
          await tester.tap(find.text(chip));
          await tester.pump();
        }
        FocusManager.instance.primaryFocus?.unfocus();
      },
    );
  });
}
