import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mosaic/screens/onboarding_screen.dart';

void _usePhoneSize(WidgetTester tester) {
  tester.view.physicalSize = const Size(1080, 1920);
  tester.view.devicePixelRatio = 3.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  // Dismiss the keyboard first so a focused field doesn't scroll back.
  FocusManager.instance.primaryFocus?.unfocus();
  await tester.pump();
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

void main() {
  group('OnboardingScreen', () {
    Future<List<Map<String, dynamic>>> pumpOnboarding(
      WidgetTester tester, {
      Object? saveError,
      VoidCallback? onComplete,
      List<String>? keys,
    }) async {
      _usePhoneSize(tester);
      final saved = <Map<String, dynamic>>[];
      await tester.pumpWidget(MaterialApp(
        home: OnboardingScreen(
          onComplete: onComplete ?? () {},
          userId: () => 'user-123',
          saveApiKey: (k) async => keys?.add(k),
          saveProfile: (p) async {
            if (saveError != null) throw saveError;
            saved.add(p);
          },
        ),
      ));
      return saved;
    }

    testWidgets('requires a city', (tester) async {
      final saved = await pumpOnboarding(tester);
      await tester.enterText(find.byKey(const ValueKey('onboarding-city')), '   ');
      await _tap(tester, find.text("Let's Go"));
      expect(saved, isEmpty);
      await tester.ensureVisible(find.text('Enter the city you want plans for.'));
      expect(find.text('Enter the city you want plans for.'), findsOneWidget);
    });

    testWidgets('saves the profile fields with the right types',
        (tester) async {
      var completed = 0;
      final saved = await pumpOnboarding(tester, onComplete: () => completed++);
      await tester.enterText(find.byKey(const ValueKey('onboarding-city')), ' Bengaluru ');
      await _tap(tester, find.text('Biryani'));
      await _tap(tester, find.text('Street Food'));
      await _tap(tester, find.text('Concerts'));
      await _tap(tester, find.text("Let's Go"));

      expect(completed, 1);
      expect(saved, hasLength(1));
      final p = saved.single;
      expect(p.keys.toSet(), {
        'user_id', 'city', 'preferred_cuisines', 'liked_event_types',
        'budget_max', 'max_distance_km',
      });
      expect(p['user_id'], 'user-123');
      expect(p['city'], 'Bengaluru');
      expect(p['preferred_cuisines'], ['Biryani', 'Street Food']);
      expect(p['liked_event_types'], ['Concerts']);
      expect(p['budget_max'], isA<int>());
      expect(p['budget_max'], 2000);
      expect(p['max_distance_km'], isA<double>());
      expect(p['max_distance_km'], 15.0);
    });

    testWidgets('typing keeps the text after other selections rebuild the screen',
        (tester) async {
      await pumpOnboarding(tester);
      await tester.enterText(find.byKey(const ValueKey('onboarding-city')), 'Pune');
      await _tap(tester, find.text('Desserts'));
      final field = tester.widget<TextField>(find.byKey(const ValueKey('onboarding-city')));
      expect(field.controller!.text, 'Pune');
    });

    testWidgets('a failed save shows a friendly error and stays on the screen',
        (tester) async {
      var completed = 0;
      await pumpOnboarding(tester,
          saveError: Exception('PostgrestException(code: 23505)'),
          onComplete: () => completed++);
      await _tap(tester, find.text("Let's Go"));
      expect(completed, 0);
      expect(find.textContaining("Couldn't save your preferences"), findsOneWidget);
      expect(find.textContaining('23505'), findsNothing);
    });

    testWidgets('saves the Gemini key only when one is entered', (tester) async {
      final keys = <String>[];
      await pumpOnboarding(tester, keys: keys);
      await _tap(tester, find.text("Let's Go"));
      expect(keys, isEmpty);

      await pumpOnboarding(tester, keys: keys);
      await tester.enterText(find.byKey(const ValueKey('gemini-key')), '  AIza-test ');
      await _tap(tester, find.text("Let's Go"));
      expect(keys, ['AIza-test']);
    });
  });
}
