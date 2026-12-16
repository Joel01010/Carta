import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mosaic/core/app_config.dart';
import 'package:mosaic/main.dart';
import 'package:mosaic/screens/settings_screen.dart';
import 'package:mosaic/services/carta_api_service.dart';
import 'package:mosaic/widgets/report_dialog.dart';

/// Records report calls instead of hitting the network.
class _FakeApi extends CartaApiService {
  _FakeApi({this.fail = false}) : super(accessToken: () => 'test-token');

  final bool fail;
  final List<Map<String, String?>> reports = [];

  @override
  Future<void> reportContent({
    required String reason,
    String? messageText,
    String? itineraryTitle,
  }) async {
    if (fail) throw const CartaApiException('boom', statusCode: 500);
    reports.add({
      'reason': reason,
      'message_text': messageText,
      'itinerary_title': itineraryTitle,
    });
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
  testWidgets('CartaApp renders without layout overflow', (tester) async {
    _usePhoneSize(tester);
    await tester.pumpWidget(const CartaApp());
    await tester.pump(Duration.zero);

    expect(find.byType(MaterialApp), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  group('AppConfig.resolveBackendUrl', () {
    test('debug builds fall back to the emulator address', () {
      final r = AppConfig.resolveBackendUrl('', isRelease: false);
      expect(r.url, AppConfig.devBackendUrl);
      expect(r.error, isNull);
    });

    test('release builds require an https URL', () {
      expect(AppConfig.resolveBackendUrl('', isRelease: true).error, isNotNull);
      expect(AppConfig.resolveBackendUrl('http://10.0.2.2:8000', isRelease: true).error,
          isNotNull);
      final ok = AppConfig.resolveBackendUrl('https://api.example.com/', isRelease: true);
      expect(ok.error, isNull);
      expect(ok.url, 'https://api.example.com');
    });
  });

  group('ReportDialog', () {
    testWidgets('submits the chosen reason with the reported text', (tester) async {
      final api = _FakeApi();
      await _pumpButtonOpening(
          tester, (_) => ReportDialog(messageText: 'An AI reply', api: api));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      // Submit stays disabled until a reason is picked.
      await tester.tap(find.text('Submit'));
      await tester.pumpAndSettle();
      expect(api.reports, isEmpty);

      await tester.tap(find.text(ReportReason.offensive.label));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Submit'));
      await tester.pumpAndSettle();

      expect(api.reports, hasLength(1));
      expect(api.reports.single['reason'], contains(ReportReason.offensive.code));
      expect(api.reports.single['message_text'], 'An AI reply');
      expect(find.byType(ReportDialog), findsNothing);
    });

    testWidgets('shows an error and stays open when sending fails', (tester) async {
      final api = _FakeApi(fail: true);
      await _pumpButtonOpening(
          tester, (_) => ReportDialog(itineraryTitle: 'Saturday plan', api: api));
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

      expect(find.text('Delete your account?'), findsOneWidget);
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
                    builder: (_) => const DeleteAccountDialog(isGuest: true));
              },
              child: const Text('open'),
            ),
          ),
        ),
      ));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      expect(find.text('Delete your data?'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(result, isFalse);
    });
  });
}
