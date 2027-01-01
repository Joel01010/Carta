import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mosaic/screens/onboarding_screen.dart';
import 'package:mosaic/main.dart';
import 'package:mosaic/screens/settings_screen.dart';
import 'package:mosaic/services/local_store.dart';
import 'package:mosaic/widgets/report_dialog.dart';

/// Records reports instead of storing them / opening email.
class _Reports {
  _Reports({this.fail = false});
  final bool fail;
  final List<Map<String, String?>> sent = [];

  Future<void> send({required String reason, String? messageText, String? itineraryTitle}) async {
    if (fail) throw Exception('boom');
    sent.add({'reason': reason, 'message_text': messageText, 'itinerary_title': itineraryTitle});
  }
}

/// A typical small Android phone: 360 x 640 dp.
void _usePhoneSize(WidgetTester tester) {
  tester.view.physicalSize = const Size(1080, 1920);
  tester.view.devicePixelRatio = 3.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Future<void> _pumpButtonOpening(WidgetTester tester, Widget Function(BuildContext) dialog) {
  return tester.pumpWidget(MaterialApp(
    home: Scaffold(
      body: Builder(
        builder: (context) => TextButton(
          onPressed: () => showDialog<Object?>(context: context, builder: dialog),
          child: const Text('open'),
        ),
      ),
    ),
  ));
}

void main() {
  testWidgets('first launch shows onboarding; a saved profile opens the app',
      (tester) async {
    _usePhoneSize(tester);
    final store = LocalStore(file: MemoryStoreFile());
    await store.load();
    LocalStore.instance = store;
    await tester.pumpWidget(const CartaApp());
    await tester.pump(Duration.zero);
    expect(find.byType(OnboardingScreen), findsOneWidget);
    expect(tester.takeException(), isNull);

    await store.saveProfile({'user_id': localUserId, 'city': 'Chennai'});
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byType(OnboardingScreen), findsNothing);
    expect(find.text('My Plan'), findsOneWidget);
    expect(tester.takeException(), isNull);

    // Erasing all data returns to onboarding.
    await store.deleteAll();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byType(OnboardingScreen), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 3));
  });

  group('ReportDialog', () {
    testWidgets('submits the chosen reason with the reported text', (tester) async {
      final api = _Reports();
      await _pumpButtonOpening(
          tester, (_) => ReportDialog(messageText: 'An AI reply', sender: api.send));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      // Submit stays disabled until a reason is picked.
      await tester.tap(find.text('Submit'));
      await tester.pumpAndSettle();
      expect(api.sent, isEmpty);

      await tester.tap(find.text(ReportReason.offensive.label));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Submit'));
      await tester.pumpAndSettle();

      expect(api.sent, hasLength(1));
      expect(api.sent.single['reason'], contains(ReportReason.offensive.code));
      expect(api.sent.single['message_text'], 'An AI reply');
      expect(find.byType(ReportDialog), findsNothing);
    });

    testWidgets('shows an error and stays open when sending fails', (tester) async {
      final api = _Reports(fail: true);
      await _pumpButtonOpening(
          tester, (_) => ReportDialog(itineraryTitle: 'Saturday plan', sender: api.send));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      await tester.tap(find.text(ReportReason.unsafe.label));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Submit'));
      await tester.pumpAndSettle();

      expect(find.byType(ReportDialog), findsOneWidget);
      expect(find.textContaining("Couldn't send your report"), findsOneWidget);
    });
  });

  group('DeleteAccountDialog', () {
    testWidgets('explains what is deleted and returns true on confirm', (tester) async {
      bool? result;
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                result = await showDialog<bool>(
                    context: context, builder: (_) => const DeleteAccountDialog());
              },
              child: const Text('open'),
            ),
          ),
        ),
      ));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      expect(find.text('Delete all your data?'), findsOneWidget);
      expect(find.textContaining("can't be undone"), findsOneWidget);

      await tester.tap(find.text('Delete permanently'));
      await tester.pumpAndSettle();
      expect(result, isTrue);
    });

    testWidgets('cancel returns false', (tester) async {
      bool? result;
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                result = await showDialog<bool>(
                    context: context,
                    builder: (_) => const DeleteAccountDialog());
              },
              child: const Text('open'),
            ),
          ),
        ),
      ));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(result, isFalse);
    });
  });
}
