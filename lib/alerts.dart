import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

final website = Uri.https('cyber-alert-global.onrender.com');
const release = '4.9.19';

/// Only user-readable HTTPS links belong in the mobile interface.
Uri? readableAdvisoryUri(String raw) {
  final uri = Uri.tryParse(raw);
  if (uri == null ||
      uri.scheme != 'https' ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty) {
    return null;
  }
  try {
    final path = Uri.decodeComponent(
      uri.path,
    ).toLowerCase().replaceFirst(RegExp(r'/+$'), '');
    if (RegExp(r'\.(?:json|xml|csv|rss|atom)(?:\.gz)?$').hasMatch(path) ||
        path.endsWith('/json') ||
        path.contains('/.well-known/csaf/') ||
        uri.host == 'raw.githubusercontent.com') {
      return null;
    }
    return uri;
  } on FormatException {
    return null;
  } on ArgumentError {
    return null;
  }
}

Uri? advisoryUri(Alert alert) {
  final readable = readableAdvisoryUri(alert.value('url'));
  if (readable != null) return readable;
  final id = alert.id.trim().toUpperCase();
  if (!RegExp(r'^CVE-\d{4}-\d{4,}$').hasMatch(id)) return null;
  return Uri.https('www.cve.org', '/CVERecord', {'id': id});
}

typedef AffectedProduct = ({String vendor, String product});

class Alert {
  Alert(this.fields);

  final Map<String, dynamic> fields;
  String value(String key) => fields[key]?.toString() ?? '';
  String get id => value('id');
  String get vendor => value('vendor');
  String get product => value('product');
  String get date => value('date');
  double? get cvss => double.tryParse(value('cvss'));
  bool get critical => (cvss ?? -1) >= 9 && (cvss ?? -1) <= 10;
  bool get exploited => fields['exploited'] == true;
  bool get newlyExploited => fields['new_exploitation'] == true;
  bool get pending => value('cvss').isEmpty && value('severity').isEmpty;
  bool get nca => value('source').split(' + ').contains('NCA');
  List<String> get references => strings('references');
  List<String> strings(String key) =>
      (fields[key] as List? ?? []).whereType<String>().toList();
  List<Map<String, dynamic>> objects(String key) =>
      (fields[key] as List? ?? []).whereType<Map<String, dynamic>>().toList();

  List<AffectedProduct> get pairs {
    final affected = objects('affected_pairs');
    return affected.isEmpty
        ? [(vendor: vendor, product: product)]
        : [
            for (final pair in affected)
              (
                vendor: pair['vendor']?.toString() ?? '',
                product: pair['product']?.toString() ?? '',
              ),
          ];
  }

  (String, String, String) get identity => (vendor, product, id);
  Object get soundKey => (
    identity,
    exploited,
    value('cvss'),
    value('severity'),
    value('kev_added'),
  );
}

class AlertSnapshot {
  AlertSnapshot(this.alerts, this.meta, this.vendors);

  final List<Alert> alerts;
  final Map<String, dynamic> meta;
  final List<String> vendors;

  static AlertSnapshot decode(String response) {
    final json = jsonDecode(response) as Map<String, dynamic>;
    final meta = json['meta'] as Map<String, dynamic>;
    if (meta['scope_version'] != release) {
      throw const FormatException('Server release mismatch');
    }
    final alerts = (json['alerts'] as List)
        .cast<Map<String, dynamic>>()
        .map(Alert.new)
        .toList();
    return AlertSnapshot(
      alerts,
      meta,
      (json['vendors'] as List? ?? []).whereType<String>().toList(),
    );
  }
}

class AlertApi {
  AlertApi(this.client);
  final http.Client client;

  Future<AlertSnapshot> fetch() async {
    final response = await client
        .get(
          website.resolve('/api/alerts'),
          headers: {'Accept': 'application/json', 'Cache-Control': 'no-cache'},
        )
        .timeout(const Duration(seconds: 45));
    if (response.statusCode != 200) {
      throw http.ClientException('HTTP ${response.statusCode}', website);
    }
    try {
      return await compute(
        AlertSnapshot.decode,
        utf8.decode(response.bodyBytes),
      );
    } on TypeError {
      throw const FormatException('Invalid alerts response');
    }
  }
}

enum AlertKind { all, critical, exploited, nca, pending }

enum AlertEvent { all, newAlert, updated, newExploitation }

enum AlertOrder { date, severity }

List<Alert> recentAlerts(Iterable<Alert> alerts, DateTime now) {
  final utc = now.toUtc();
  final today = DateTime.utc(utc.year, utc.month, utc.day);
  final first = today.subtract(const Duration(days: 2));
  final end = today.add(const Duration(days: 1));
  final unique = <(String, String, String), Alert>{};
  for (final alert in alerts) {
    final date = DateTime.tryParse('${alert.date}T00:00:00Z');
    if (date == null ||
        date.toIso8601String().split('T').first != alert.date ||
        date.isBefore(first) ||
        !date.isBefore(end)) {
      continue;
    }
    unique[alert.identity] = alert;
  }
  return unique.values.toList();
}

class AlertFilters {
  String query = '';
  Set<String>? vendors;
  Set<String>? products;
  AlertKind kind = AlertKind.all;
  AlertEvent event = AlertEvent.all;
  AlertOrder order = AlertOrder.date;

  bool matchesPair(AffectedProduct pair) =>
      (vendors?.contains(pair.vendor) ?? true) &&
      (products?.contains(pair.product) ?? true);

  List<Alert> apply(Iterable<Alert> alerts, {bool ignoreKind = false}) {
    final search = query.toLowerCase();
    return alerts.where((a) {
      final eventMatches = switch (event) {
        AlertEvent.all => true,
        AlertEvent.newAlert => a.value('event_type') == 'new',
        AlertEvent.updated => a.value('event_type') == 'updated',
        AlertEvent.newExploitation => a.newlyExploited,
      };
      final kindMatches = switch (kind) {
        AlertKind.all => true,
        AlertKind.critical => a.critical,
        AlertKind.exploited => a.newlyExploited,
        AlertKind.nca => a.nca,
        AlertKind.pending => a.pending,
      };
      return eventMatches &&
          (ignoreKind || kindMatches) &&
          a.pairs.any(matchesPair) &&
          [
            a.vendor,
            a.product,
            a.value('title'),
            a.id,
          ].join(' ').toLowerCase().contains(search);
    }).toList()..sort((a, b) {
      if (order == AlertOrder.severity) {
        final byScore = (b.cvss ?? -1).compareTo(a.cvss ?? -1);
        if (byScore != 0) return byScore;
      }
      return b.date.compareTo(a.date);
    });
  }

  int productGroups(Iterable<Alert> alerts) {
    final suffix = RegExp(
      r'\s+(?:Remote Code Execution|Elevation of Privilege|Information Disclosure|Denial of Service|Security Feature Bypass|Spoofing|Tampering|Cross.Site Scripting|Privilege Escalation)(?: Vulnerability)?$',
      caseSensitive: false,
    );
    return {
      for (final alert in alerts)
        for (final pair in alert.pairs.where(matchesPair))
          (
            pair.vendor,
            pair.product.trim().replaceFirst(suffix, '').trim().toLowerCase(),
            alert.date,
          ),
    }.length;
  }

  List<MapEntry<String, int>> vendorTotals(Iterable<Alert> alerts) {
    final totals = <String, int>{};
    for (final alert in alerts) {
      for (final vendor
          in alert.pairs.where(matchesPair).map((p) => p.vendor).toSet()) {
        totals.update(vendor, (count) => count + 1, ifAbsent: () => 1);
      }
    }
    return totals.entries.toList()..sort((a, b) {
      final countOrder = b.value.compareTo(a.value);
      return countOrder == 0 ? a.key.compareTo(b.key) : countOrder;
    });
  }
}

List<Alert> priorityAlerts(Iterable<Alert> rows) =>
    rows.where((a) => a.exploited || a.critical).toList()..sort((a, b) {
      if (a.exploited != b.exploited) return a.exploited ? -1 : 1;
      final score = (b.cvss ?? -1).compareTo(a.cvss ?? -1);
      return score == 0 ? b.date.compareTo(a.date) : score;
    });
