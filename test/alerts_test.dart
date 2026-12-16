import 'dart:convert';
import 'dart:io';

import 'package:falcon_eye_mobile/alerts.dart';
import 'package:falcon_eye_mobile/report.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

Alert alert(String id, String date, [Map<String, dynamic> extra = const {}]) =>
    Alert({
      'vendor': 'Example',
      'product': 'Router',
      'id': id,
      'date': date,
      ...extra,
    });

void main() {
  test('mobile links prefer readable advisories, never raw feeds', () {
    const id = 'CVE-2026-53914';
    const raw =
        'https://www.oracle.com/docs/tech/security-alerts/cspudec2026csaf.json';
    const human = 'https://www.oracle.com/security-alerts/cspudec2026.html';
    expect(
      advisoryUri(alert(id, '2026-12-15', {'url': human})).toString(),
      human,
    );
    expect(
      advisoryUri(alert(id, '2026-12-15', {'url': raw})).toString(),
      'https://www.cve.org/CVERecord?id=$id',
    );
    expect(advisoryUri(alert('NCA 123', '2026-12-15', {'url': raw})), isNull);
    for (final value in [
      raw,
      '$raw?download=1',
      'https://www.cisco.com/.well-known/csaf/example.JSON',
      'https://example.com/feed%2Ejson',
      'https://raw.githubusercontent.com/example/feed',
      'https://example.com/json',
      'http://example.com/advisory',
      'https://user:pass@example.com/advisory',
    ]) {
      expect(readableAdvisoryUri(value), isNull, reason: value);
    }
    expect(readableAdvisoryUri(human).toString(), human);
  });

  test('keeps today and the two preceding UTC dates only', () {
    final rows = recentAlerts([
      alert('old', '2026-12-07'),
      alert('first', '2026-12-08'),
      alert('today', '2026-12-10'),
      alert('future', '2026-12-11'),
      alert('invalid', '2026-11-40'),
      alert('first', '2026-12-08', {'title': 'Latest duplicate'}),
      alert('first', '2026-12-08', {'product': 'Switch'}),
    ], DateTime.parse('2026-12-11T00:05:00+03:00'));
    expect(rows.map((row) => row.id), ['first', 'today', 'first']);
    expect(rows.first.value('title'), 'Latest duplicate');
  });

  test('keeps critical, pending, confirmed and new exploitation distinct', () {
    final critical = alert('critical', '2026-12-10', {'cvss': '9.0'});
    final reported = alert('reported', '2026-12-10', {
      'severity': 'Critical',
      'exploited': true,
    });
    final pending = alert('pending', '2026-12-10', {
      'cvss': '',
      'new_exploitation': true,
    });
    final nca = alert('nca', '2026-12-10', {'cvss': 9, 'source': 'NVD + NCA'});
    final invalid = alert('invalid', '2026-12-10', {
      'cvss': 10.1,
      'source': 'NCA-like',
    });
    final rows = [critical, reported, pending, nca, invalid];
    final filters = AlertFilters();
    expect((filters..kind = AlertKind.critical).apply(rows), [critical, nca]);
    expect((filters..kind = AlertKind.exploited).apply(rows), [pending]);
    expect((filters..kind = AlertKind.nca).apply(rows), [nca]);
    expect((filters..kind = AlertKind.pending).apply(rows), [pending]);
    expect(priorityAlerts(rows), [reported, critical, nca]);
  });

  test('vendor and product filters match the same affected pair', () {
    final row = alert('CVE-test', '2026-12-10', {
      'title': 'Arabic بحث',
      'affected_pairs': [
        {'vendor': 'A', 'product': 'One'},
        {'vendor': 'A', 'product': 'One Remote Code Execution Vulnerability'},
        {'vendor': 'B', 'product': 'Two'},
      ],
      'event_type': 'updated',
    });
    final filters = AlertFilters()
      ..vendors = {'A'}
      ..products = {'Two'};
    expect(filters.apply([row]), isEmpty);
    filters
      ..products = null
      ..event = AlertEvent.updated
      ..query = 'بحث';
    expect(filters.apply([row]), [row]);
    expect(filters.productGroups([row]), 1);
    expect(filters.vendorTotals([row]).single.value, 1);
  });

  test(
    'validates the live release shape and never treats archive as alerts',
    () async {
      final client = MockClient((request) async {
        expect(request.method, 'GET');
        expect(request.url, website.resolve('/api/alerts'));
        return http.Response(
          jsonEncode({
            'alerts': [
              alert('CVE-test', '2026-12-10', {'title': 'ثغرة'}).fields,
            ],
            'archive': [alert('archived', '2026-11-01').fields],
            'meta': {'scope_version': release},
          }),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      });
      addTearDown(client.close);
      final snapshot = await AlertApi(client).fetch();
      expect(snapshot.alerts.single.value('title'), 'ثغرة');
      expect(
        () => AlertSnapshot.decode(
          '{"alerts": [], "meta": {"scope_version": "4.9.17"}}',
        ),
        throwsFormatException,
      );
    },
  );

  test('invalid API shape and HTTP failures surface as errors', () async {
    for (final status in [200, 503]) {
      final client = MockClient(
        (_) async => http.Response(
          '{"alerts": {}, "meta": {"scope_version": "$release"}}',
          status,
        ),
      );
      addTearDown(client.close);
      await expectLater(
        AlertApi(client).fetch(),
        status == 200
            ? throwsFormatException
            : throwsA(isA<http.ClientException>()),
      );
    }
  });

  test(
    'CSV and print report escape untrusted data and preserve release columns',
    () {
      final row = alert('CVE-test', '2026-12-10', {
        'title': '  =1+"2" <img>',
        'exploited': true,
      });
      final report = SecurityReport(
        [row],
        {'scope_version': release},
        arabic: true,
        scope: '<script>',
      );
      expect(report.headers.length, 21);
      expect(report.values(row).length, 21);
      expect(report.csv(), startsWith('\uFEFF'));
      expect(report.csv(), contains("'  =1+\"\"2\"\" <img>"));
      expect(report.csv(), contains('نعم'));
      expect(report.html(), contains('dir="rtl"'));
      expect(report.html(), contains('&lt;script&gt;'));
      expect(report.html(), isNot(contains('<img>')));
    },
  );

  final liveFile = Platform.environment['FALCON_LIVE_SNAPSHOT'];
  if (liveFile != null) {
    test('parses the downloaded production snapshot', () {
      final raw = File(liveFile).readAsStringSync();
      final snapshot = AlertSnapshot.decode(raw);
      final generated = DateTime.parse(snapshot.meta['generated_at'] as String);
      final rows = recentAlerts(snapshot.alerts, generated);
      final filters = AlertFilters();
      expect(rows.length, lessThanOrEqualTo(snapshot.alerts.length));
      expect(rows.map((row) => row.date).toSet().length, lessThanOrEqualTo(3));
      expect(filters.apply(rows), hasLength(rows.length));
      expect(
        SecurityReport(
          rows,
          snapshot.meta,
          arabic: false,
          scope: 'Last 3 days',
        ).csv(),
        contains(release),
      );
    });
  }
}
