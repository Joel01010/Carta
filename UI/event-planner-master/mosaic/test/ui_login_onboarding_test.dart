import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mosaic/main.dart';
import 'package:mosaic/screens/login_screen.dart';
import 'package:mosaic/screens/onboarding_screen.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class _FakeAuth implements LoginAuth {
  _FakeAuth({this.signUpOutcome = SignUpOutcome.signedIn, this.error});

  final SignUpOutcome signUpOutcome;
  final Object? error;
  final calls = <String>[];

  @override
  Future<void> signIn(String email, String password) async {
    calls.add('signIn:$email');
    if (error != null) throw error!;
  }

  @override
  Future<SignUpOutcome> signUp(String email, String password) async {
    calls.add('signUp:$email');
    if (error != null) throw error!;
    return signUpOutcome;
  }

  @override
  Future<void> signInAnonymously() async {
    calls.add('guest');
    if (error != null) throw error!;
  }
}

void _usePhoneSize(WidgetTester tester) {
  tester.view.physicalSize = const Size(1080, 1920);
  tester.view.devicePixelRatio = 3.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Future<void> _pumpLogin(WidgetTester tester, LoginAuth auth, VoidCallback onSuccess) async {
  _usePhoneSize(tester);
  await tester.pumpWidget(MaterialApp(home: LoginScreen(onLoginSuccess: onSuccess, auth: auth)));
}

Future<void> _fill(WidgetTester tester, String email, String password) async {
  await tester.enterText(find.byType(TextField).at(0), email);
  await tester.enterText(find.byType(TextField).at(1), password);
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
  group('LoginScreen', () {
    testWidgets('sign up with email confirmation on tells the user to check email',
        (tester) async {
      var success = 0;
      final auth = _FakeAuth(signUpOutcome: SignUpOutcome.confirmEmail);
      await _pumpLogin(tester, auth, () => success++);
      await _fill(tester, 'new@example.com', 'secret123');
      await _tap(tester, find.text('Create account'));

      expect(auth.calls, ['signUp:new@example.com']);
      expect(success, 0, reason: 'no session yet, must not enter the app');
      expect(find.textContaining('confirmation link to new@example.com'), findsOneWidget);
    });

    testWidgets('sign up that returns a session enters the app', (tester) async {
      var success = 0;
      await _pumpLogin(tester, _FakeAuth(), () => success++);
      await _fill(tester, 'new@example.com', 'secret123');
      await _tap(tester, find.text('Create account'));
      expect(success, 1);
    });

    testWidgets('already registered email is explained', (tester) async {
      await _pumpLogin(
          tester, _FakeAuth(signUpOutcome: SignUpOutcome.alreadyRegistered), () {});
      await _fill(tester, 'old@example.com', 'secret123');
      await _tap(tester, find.text('Create account'));
      expect(find.textContaining('already exists'), findsOneWidget);
    });

    testWidgets('wrong password shows friendly text, not the raw error', (tester) async {
      var success = 0;
      final auth = _FakeAuth(
          error: AuthApiException('Invalid login credentials',
              statusCode: '400', code: 'invalid_credentials'));
      await _pumpLogin(tester, auth, () => success++);
      await _fill(tester, 'me@example.com', 'nope123');
      await _tap(tester, find.text('Sign In'));
      expect(find.text('Wrong email or password.'), findsOneWidget);
      expect(find.textContaining('Invalid login credentials'), findsNothing);
      expect(success, 0);
    });

    testWidgets('validates email format before calling Supabase', (tester) async {
      final auth = _FakeAuth();
      await _pumpLogin(tester, auth, () {});
      await _fill(tester, 'not-an-email', 'secret123');
      await _tap(tester, find.text('Sign In'));
      expect(find.text('Enter a valid email address.'), findsOneWidget);
      expect(auth.calls, isEmpty);
    });

    testWidgets('guest access disabled in Supabase gives a clear message', (tester) async {
      final auth = _FakeAuth(
          error: AuthApiException('Anonymous sign-ins are disabled',
              statusCode: '422', code: 'anonymous_provider_disabled'));
      await _pumpLogin(tester, auth, () {});
      await _tap(tester, find.text('Continue as Guest'));
      expect(find.textContaining('Guest access is turned off'), findsOneWidget);
    });

    testWidgets('offline sign in says to check the connection', (tester) async {
      final auth = _FakeAuth(
          error: AuthRetryableFetchException(message: 'SocketException: Failed host lookup'));
      await _pumpLogin(tester, auth, () {});
      await _fill(tester, 'me@example.com', 'secret123');
      await _tap(tester, find.text('Sign In'));
      expect(find.textContaining('internet connection'), findsOneWidget);
    });
  });

  group('friendlyAuthError', () {
    test('maps email-not-confirmed and rate limits', () {
      expect(
          friendlyAuthError(AuthApiException('Email not confirmed', code: 'email_not_confirmed')),
          contains('confirm your email'));
      expect(
          friendlyAuthError(AuthApiException('x', code: 'over_email_send_rate_limit')),
          contains('Too many attempts'));
      expect(friendlyAuthError(StateError('boom')), isNot(contains('boom')));
    });
  });

  group('OnboardingScreen', () {
    Future<List<Map<String, dynamic>>> pumpOnboarding(
      WidgetTester tester, {
      Object? saveError,
      VoidCallback? onComplete,
    }) async {
      _usePhoneSize(tester);
      final saved = <Map<String, dynamic>>[];
      await tester.pumpWidget(MaterialApp(
        home: OnboardingScreen(
          onComplete: onComplete ?? () {},
          userId: () => 'user-123',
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

    testWidgets('saves the profile with the user_profiles column names and types',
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
  });

  group('decideAuthStep', () {
    Future<bool> yes(String _) async => true;
    Future<bool> no(String _) async => false;
    Future<bool> fail(String _) async => throw Exception('offline');

    test('no user goes to login', () async {
      expect(
          await decideAuthStep(
              userId: null, remoteHasProfile: yes, localHasProfile: yes, metadataOnboarded: true),
          AuthStep.login);
    });

    test('remote profile decides onboarding vs main', () async {
      expect(
          await decideAuthStep(
              userId: 'u', remoteHasProfile: yes, localHasProfile: no, metadataOnboarded: false),
          AuthStep.main);
      expect(
          await decideAuthStep(
              userId: 'u', remoteHasProfile: no, localHasProfile: yes, metadataOnboarded: true),
          AuthStep.onboarding);
    });

    test('offline falls back to metadata / local copy, never to login', () async {
      expect(
          await decideAuthStep(
              userId: 'u', remoteHasProfile: fail, localHasProfile: fail, metadataOnboarded: true),
          AuthStep.main);
      expect(
          await decideAuthStep(
              userId: 'u', remoteHasProfile: fail, localHasProfile: yes, metadataOnboarded: false),
          AuthStep.main);
      expect(
          await decideAuthStep(
              userId: 'u', remoteHasProfile: fail, localHasProfile: no, metadataOnboarded: false),
          AuthStep.offline);
    });
  });
}
