import 'dart:convert';

import 'alerts.dart';

class SecurityReport {
  SecurityReport(
    this.rows,
    this.meta, {
    required this.arabic,
    required this.scope,
  });
  final List<Alert> rows;
  final Map<String, dynamic> meta;
  final bool arabic;
  final String scope;

  String text(String ar, String en) => arabic ? ar : en;

  List<String> get headers => arabic
      ? [
          'الشركة',
          'المنتج',
          'رقم الثغرة',
          'الوصف',
          'CVSS',
          'تصنيف المصدر',
          'الاستغلال المؤكد',
          'الإصدارات',
          'التاريخ',
          'المصدر',
          'الرابط',
          'تاريخ النشر الأصلي',
          'أقدم رصد محفوظ',
          'نوع الحدث',
          'حالة التوثيق',
          'تاريخ النشرة',
          'تاريخ مراجعة النشرة',
          'المكونات',
          'دليل تحديد المنتج',
          'إصدار الخادم',
          'وقت إنشاء البيانات',
        ]
      : [
          'Vendor',
          'Product',
          'CVE',
          'Description',
          'CVSS',
          'Source severity',
          'Confirmed exploitation',
          'Versions',
          'Date',
          'Source',
          'URL',
          'Original publication',
          'Earliest retained observation',
          'Event type',
          'Evidence status',
          'Advisory publication',
          'Advisory revision',
          'Components',
          'Product evidence',
          'Server release',
          'Snapshot generated',
        ];

  List<String> values(Alert a) => [
    a.vendor,
    a.product,
    a.id,
    a.value('title'),
    a.value('cvss'),
    a.value('severity'),
    a.exploited ? text('نعم', 'Yes') : text('غير مؤكد', 'Not confirmed'),
    for (final key in [
      'versions',
      'date',
      'source',
      'url',
      'published',
      'first_seen',
      'event_type',
      'verification_status',
      'advisory_published',
      'revision_date',
    ])
      a.value(key),
    a.strings('components').join('; '),
    a
        .objects('source_evidence')
        .map((e) => e['product_evidence'])
        .whereType<String>()
        .where((e) => e.isNotEmpty)
        .toSet()
        .join('; '),
    meta['scope_version'] as String? ?? '',
    meta['generated_at'] as String? ?? '',
  ];

  String csv() {
    String cell(String value) {
      final formula = RegExp(r'^[\s\uFEFF]*[=+\-@]|^[\t\r\n]');
      final safe = formula.hasMatch(value) ? "'$value" : value;
      return '"${safe.replaceAll('"', '""')}"';
    }

    return '\uFEFF${[headers, ...rows.map(values)].map((row) => row.map(cell).join(',')).join('\r\n')}';
  }

  String html() {
    String escape(String value) => const HtmlEscape().convert(value);
    final title = text(
      'عين الصقر للإنذار المبكر — تقرير أمني',
      'Falcon Eye Early Warning — Security Report',
    );
    final totals = text(
      'السجلات: ${rows.length}، حرجة: ${rows.where((a) => a.critical).length}، استغلال مؤكد: ${rows.where((a) => a.exploited).length}',
      'Records: ${rows.length}, critical: ${rows.where((a) => a.critical).length}, confirmed exploited: ${rows.where((a) => a.exploited).length}',
    );
    return '''
<!doctype html><html lang="${arabic ? 'ar' : 'en'}" dir="${arabic ? 'rtl' : 'ltr'}">
<head><meta charset="utf-8"><style>
body{font:11px Arial,sans-serif;color:#142433} table{border-collapse:collapse;width:100%}
td,th{border:1px solid #bbc;padding:4px;overflow-wrap:anywhere;vertical-align:top}
th{background:#e4edf3} tr{break-inside:avoid} thead{display:table-header-group}
</style></head><body><h1>$title</h1><p>${escape(scope)}</p><p>$totals</p>
<p>${text('حسب البيانات المتاحة؛ لا يمثل التقرير حصرًا شاملًا للثغرات أو تأكيدًا لتأثر الأصول.', 'Based on available data; this report does not establish asset impact or exhaustively list vulnerabilities.')}</p>
<table><thead><tr>${headers.map((h) => '<th>${escape(h)}</th>').join()}</tr></thead>
<tbody>${rows.map((a) => '<tr>${values(a).map((v) => '<td>${escape(v)}</td>').join()}</tr>').join()}</tbody>
</table></body></html>''';
  }
}
