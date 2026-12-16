import 'dart:convert';

import 'package:falcon_eye_mobile/alerts.dart';
import 'package:falcon_eye_mobile/main.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets(
    'filters live-format records and exports the same report in both languages',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final now = DateTime.now().toUtc();
      String date(DateTime day) => day.toIso8601String().split('T').first;
      final client = MockClient(
        (_) async => http.Response(
          jsonEncode({
            'alerts': [
              {
                'vendor': 'Example',
                'product': 'Router',
                'id': 'CVE-test-recent',
                'date': date(now),
                'cvss': 9,
              },
              {
                'vendor': 'Other',
                'product': 'Gateway',
                'id': 'CVE-test-other',
                'date': date(now),
                'cvss': 9.2,
              },
              {
                'vendor': 'Past',
                'product': 'Switch',
                'id': 'CVE-test-old',
                'date': date(now.subtract(const Duration(days: 3))),
                'cvss': 10,
              },
            ],
            'meta': {
              'scope_version': release,
              'last_success': now.toIso8601String(),
            },
          }),
          200,
        ),
      );
      addTearDown(client.close);
      String? csv;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(native, (
        call,
      ) async {
        if (call.method == 'shareReport') {
          csv = (call.arguments as Map)['contents'] as String;
        }
        return null;
      });
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          native,
          null,
        ),
      );
      await tester.pumpWidget(
        FalconEyeApp(preferences: prefs, api: AlertApi(client)),
      );
      expect(
        Directionality.of(tester.element(find.byType(Scaffold))),
        TextDirection.rtl,
      );
      await tester.runAsync(() async {
        // The production parser runs off the UI isolate.
        for (
          var frame = 0;
          frame < 100 &&
              find.byType(LinearProgressIndicator).evaluate().isNotEmpty;
          frame++
        ) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
          await tester.pump();
        }
      });
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'CVE-test-recent');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text('Example · Router'),
        150,
        scrollable: find
            .descendant(
              of: find.byType(CustomScrollView),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      expect(find.text('Example · Router'), findsOneWidget);
      expect(find.text('Past · Switch'), findsNothing);
      await tester.tap(find.text('English'));
      await tester.pumpAndSettle();
      expect(
        Directionality.of(tester.element(find.byType(Scaffold))),
        TextDirection.ltr,
      );
      await tester.tap(find.text('Reports'));
      await tester.pumpAndSettle();
      expect(find.text('Total records · 1'), findsOneWidget);
      await tester.ensureVisible(find.text('Export Excel (CSV)'));
      await tester.tap(find.text('Export Excel (CSV)'));
      await tester.pumpAndSettle();
      expect(csv, contains('CVE-test-recent'));
      expect(csv, isNot(contains('CVE-test-old')));
      expect(csv, isNot(contains('CVE-test-other')));
    },
  );

  testWidgets('an unavailable feed shows retry without producing zero counts', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({'language': 'en'});
    final prefs = await SharedPreferences.getInstance();
    final client = MockClient((_) async => http.Response('Unavailable', 503));
    addTearDown(client.close);
    await tester.pumpWidget(
      FalconEyeApp(preferences: prefs, api: AlertApi(client)),
    );
    await tester.pumpAndSettle();
    expect(find.text('Unable to refresh alerts'), findsOneWidget);
    expect(find.text('Retry'), findsOneWidget);
    expect(find.text('Product/day groups · 0'), findsNothing);
  });
}
