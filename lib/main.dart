import 'dart:async';

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import 'account.dart';
import 'alerts.dart';
import 'report.dart';

const native = MethodChannel('com.falconeye/native');

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final preferences = await SharedPreferences.getInstance();
  runApp(FalconEyeApp(preferences: preferences));
}

class FalconEyeApp extends StatefulWidget {
  const FalconEyeApp({super.key, required this.preferences, this.api});

  final SharedPreferences preferences;
  final AlertApi? api;

  @override
  State<FalconEyeApp> createState() => _FalconEyeAppState();
}

class _FalconEyeAppState extends State<FalconEyeApp> {
  late bool arabic = widget.preferences.getString('language') != 'en';
  final accountClient = http.Client();
  late final accountApi = AccountApi(
    accountClient,
    Uri.parse(
      const String.fromEnvironment(
        'FALCON_ACCOUNT_ORIGIN',
        defaultValue: 'https://cyber-alert-global.onrender.com',
      ),
    ),
  );

  @override
  void dispose() {
    accountClient.close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Falcon Eye',
    debugShowCheckedModeBanner: false,
    locale: Locale(arabic ? 'ar' : 'en'),
    supportedLocales: const [Locale('ar'), Locale('en')],
    localizationsDelegates: GlobalMaterialLocalizations.delegates,
    theme: ThemeData(
      brightness: Brightness.dark,
      scaffoldBackgroundColor: const Color(0xff071321),
      cardTheme: const CardThemeData(color: Color(0xff101f30)),
      colorScheme: ColorScheme.fromSeed(
        seedColor: const Color(0xff39cfe9),
        primary: const Color(0xff39cfe9),
        secondary: const Color(0xffedc17e),
        brightness: Brightness.dark,
      ),
    ),
    home: HomePage(
      preferences: widget.preferences,
      api: widget.api,
      accountApi: accountApi,
      arabic: arabic,
      switchLanguage: () {
        setState(() => arabic = !arabic);
        unawaited(
          widget.preferences.setString('language', arabic ? 'ar' : 'en'),
        );
      },
    ),
  );
}

class HomePage extends StatefulWidget {
  const HomePage({
    super.key,
    required this.preferences,
    required this.arabic,
    required this.switchLanguage,
    required this.accountApi,
    this.api,
  });

  final SharedPreferences preferences;
  final bool arabic;
  final VoidCallback switchLanguage;
  final AccountApi accountApi;
  final AlertApi? api;

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> with WidgetsBindingObserver {
  final filters = AlertFilters();
  final search = TextEditingController();
  late final http.Client? client = widget.api == null ? http.Client() : null;
  late final AlertApi api = widget.api ?? AlertApi(client!);
  Timer? polling;
  Timer? rollover;
  AlertSnapshot? snapshot;
  Set<Object>? seen;
  bool loading = false;
  bool failed = false;
  bool foreground = true;
  bool configuringPush = false;
  String? pushStatus;
  int tab = 0;
  bool priority = true;

  SharedPreferences get prefs => widget.preferences;
  bool get sound => prefs.getBool('sound') ?? false;
  bool get push => prefs.getBool('push') ?? false;
  String t(String ar, String en) => widget.arabic ? ar : en;
  List<Alert> get recent =>
      recentAlerts(snapshot?.alerts ?? [], DateTime.now());

  @override
  void initState() {
    super.initState();
    filters.vendors = prefs.getStringList('vendors')?.toSet();
    filters.products = prefs.getStringList('products')?.toSet();
    WidgetsBinding.instance.addObserver(this);
    native.setMethodCallHandler((call) async {
      if (call.method == 'refreshAlerts' && mounted) {
        setState(() => tab = 0);
        unawaited(refresh(playAudible: false));
      }
    });
    if (defaultTargetPlatform == TargetPlatform.iOS && push) {
      unawaited(configurePush(true));
    }
    unawaited(refresh());
    scheduleRollover();
    polling = Timer.periodic(const Duration(minutes: 3), (_) {
      if (foreground) unawaited(refresh());
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    foreground = state == AppLifecycleState.resumed;
    if (foreground) {
      scheduleRollover();
      setState(() {});
      unawaited(refresh());
    }
  }

  void scheduleRollover() {
    rollover?.cancel();
    final now = DateTime.now().toUtc();
    final midnight = DateTime.utc(now.year, now.month, now.day + 1);
    rollover = Timer(midnight.difference(now), () {
      setState(() {});
      scheduleRollover();
    });
  }

  @override
  void dispose() {
    polling?.cancel();
    rollover?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    native.setMethodCallHandler(null);
    client?.close();
    search.dispose();
    super.dispose();
  }

  Future<void> refresh({bool playAudible = true}) async {
    if (loading) return;
    setState(() => loading = true);
    try {
      final result = await api.fetch();
      if (!mounted) return;
      setState(() {
        snapshot = result;
        failed = false;
      });
      if (result.meta['last_success'] != null) {
        final rows = recent;
        final previous = seen;
        seen = rows.map((a) => a.soundKey).toSet();
        if (playAudible &&
            foreground &&
            sound &&
            previous != null &&
            rows.any(
              (a) =>
                  !previous.contains(a.soundKey) &&
                  (a.critical || a.exploited) &&
                  a.pairs.any(filters.matchesPair),
            )) {
          unawaited(playSound());
        }
      }
    } on Exception {
      if (mounted) setState(() => failed = true);
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  Future<void> playSound() async {
    try {
      await native.invokeMethod<void>('playSound');
    } on PlatformException {
      message(t('تعذر تشغيل الصوت', 'Unable to play alert sound'));
    } on MissingPluginException {
      message(t('الصوت متاح على آيفون', 'Alert sound is available on iPhone'));
    }
  }

  Future<void> configurePush(bool enabled) async {
    setState(() => configuringPush = true);
    try {
      final status = await native.invokeMethod<String>(
        'configurePush',
        enabled,
      );
      await prefs.setBool('push', status == 'registered');
      if (mounted) setState(() => pushStatus = status);
    } on PlatformException {
      if (mounted) setState(() => pushStatus = 'error');
    } on MissingPluginException {
      if (mounted) setState(() => pushStatus = 'error');
    } finally {
      if (mounted) setState(() => configuringPush = false);
    }
  }

  void message(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> openLink(String raw) async {
    final uri = Uri.tryParse(raw);
    if (uri == null || uri.scheme != 'https' || uri.host.isEmpty) return;
    try {
      if (await launchUrl(uri, mode: LaunchMode.externalApplication)) return;
    } on PlatformException {
      // The platform can reject URLs for which no application is available.
    }
    message(t('تعذر فتح الرابط', 'Unable to open link'));
  }

  Future<void> persistSelection(String key, Set<String>? values) async {
    if (values == null) {
      await prefs.remove(key);
    } else {
      await prefs.setStringList(key, values.toList());
    }
  }

  Future<void> chooseProducts({required bool vendors}) async {
    final pairs = recent.expand((a) => a.pairs);
    final options = vendors
        ? {...?snapshot?.vendors, ...pairs.map((p) => p.vendor)}
        : {
            for (final p in pairs)
              if (filters.vendors?.contains(p.vendor) ?? true) p.product,
          };
    final selected = vendors ? filters.vendors : filters.products;
    await showModalBottomSheet<void>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      builder: (context) => _SelectionSheet(
        arabic: widget.arabic,
        options: options.where((value) => value.isNotEmpty).toList()..sort(),
        initial: selected,
        save: (values) {
          setState(() {
            if (vendors) {
              filters.vendors = values;
            } else {
              filters.products = values;
            }
          });
          unawaited(persistSelection(vendors ? 'vendors' : 'products', values));
        },
      ),
    );
  }

  void resetFilters() {
    setState(() {
      search.clear();
      filters.query = '';
      filters.kind = AlertKind.all;
      filters.event = AlertEvent.all;
      filters.vendors = null;
      filters.products = null;
    });
    unawaited(persistSelection('vendors', null));
    unawaited(persistSelection('products', null));
  }

  String kindLabel(AlertKind kind) => switch (kind) {
    AlertKind.all => t('جميع التصنيفات', 'All classifications'),
    AlertKind.critical => t('حرجة', 'Critical'),
    AlertKind.exploited => t('استغلال جديد', 'New exploitation'),
    AlertKind.nca => 'Saudi CERT / NCA',
    AlertKind.pending => t('بانتظار التصنيف', 'Pending classification'),
  };

  String eventLabel(AlertEvent event) => switch (event) {
    AlertEvent.all => t('كل أنواع المستجدات', 'All event types'),
    AlertEvent.newAlert => t('جديدة', 'New'),
    AlertEvent.updated => t('محدثة', 'Updated'),
    AlertEvent.newExploitation => t('استغلال جديد', 'New exploitation'),
  };

  String selectionLabel(Set<String>? values, String all, String selected) =>
      values == null ? all : '${values.length} $selected';

  String get vendorLabel => selectionLabel(
    filters.vendors,
    t('جميع الشركات', 'All vendors'),
    t('شركات مختارة', 'vendors selected'),
  );
  String get productLabel => selectionLabel(
    filters.products,
    t('جميع المنتجات', 'All products'),
    t('منتجات مختارة', 'products selected'),
  );
  String get period => t('آخر ٣ أيام', 'Last 3 days');

  Widget buttonFilters() => Wrap(
    spacing: 8,
    runSpacing: 6,
    children: [
      OutlinedButton(
        onPressed: () => chooseProducts(vendors: true),
        child: Text(vendorLabel),
      ),
      OutlinedButton(
        onPressed: () => chooseProducts(vendors: false),
        child: Text(productLabel),
      ),
    ],
  );

  Widget menu<T>(
    T value,
    List<T> options,
    String Function(T) label,
    ValueChanged<T> change,
  ) => DropdownButton<T>(
    value: value,
    isExpanded: true,
    items: [
      for (final option in options)
        DropdownMenuItem(value: option, child: Text(label(option))),
    ],
    onChanged: (next) {
      if (next != null) setState(() => change(next));
    },
  );

  Widget metric(String label, int value, {VoidCallback? action}) => ActionChip(
    label: Text('$label · $value'),
    onPressed: action,
    disabledColor: const Color(0xff101f30),
    labelStyle: TextStyle(color: Theme.of(context).colorScheme.primary),
  );

  Widget alertsPage(List<Alert> rows, List<Alert> inWindow) {
    final base = filters.apply(inWindow, ignoreKind: true);
    final important = priorityAlerts(rows);
    final displayed = priority ? important : rows;
    return RefreshIndicator(
      onRefresh: refresh,
      child: CustomScrollView(
        key: const PageStorageKey('alerts'),
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          SliverPadding(
            padding: const EdgeInsets.all(16),
            sliver: SliverList.list(
              children: [
                Text(
                  t('الإنذارات الأمنية', 'Security alerts'),
                  style: Theme.of(context).textTheme.headlineSmall,
                ),
                Text(period),
                if (snapshot != null)
                  Wrap(
                    spacing: 8,
                    children: [
                      ChoiceChip(
                        selected: priority,
                        label: Text(
                          '${t('الأهم', 'Priority')} · ${important.length}',
                        ),
                        onSelected: (_) => setState(() => priority = true),
                      ),
                      ChoiceChip(
                        selected: !priority,
                        label: Text(
                          '${t('كل النتائج', 'All results')} · ${rows.length}',
                        ),
                        onSelected: (_) => setState(() => priority = false),
                      ),
                    ],
                  ),
                const SizedBox(height: 12),
                if (snapshot != null)
                  Wrap(
                    spacing: 8,
                    children: [
                      metric(
                        t('مجموعات المنتج واليوم', 'Product/day groups'),
                        filters.productGroups(base),
                        action: () => setState(() {
                          priority = false;
                          filters.kind = AlertKind.all;
                        }),
                      ),
                      metric(
                        kindLabel(AlertKind.critical),
                        base.where((a) => a.critical).length,
                        action: () => setState(() {
                          priority = false;
                          filters.kind = AlertKind.critical;
                        }),
                      ),
                      metric(
                        kindLabel(AlertKind.exploited),
                        base.where((a) => a.newlyExploited).length,
                        action: () => setState(() {
                          priority = false;
                          filters.kind = AlertKind.exploited;
                        }),
                      ),
                      metric(
                        eventLabel(AlertEvent.updated),
                        base
                            .where((a) => a.value('event_type') == 'updated')
                            .length,
                        action: () => setState(() {
                          priority = false;
                          filters.event = AlertEvent.updated;
                        }),
                      ),
                    ],
                  ),
                const SizedBox(height: 12),
                TextField(
                  controller: search,
                  decoration: InputDecoration(
                    border: const OutlineInputBorder(),
                    prefixIcon: const Icon(Icons.search),
                    labelText: t(
                      'البحث عن شركة أو منتج أو ثغرة',
                      'Search vendor, product or CVE',
                    ),
                  ),
                  onChanged: (text) => setState(() {
                    priority = false;
                    filters.query = text;
                  }),
                ),
                buttonFilters(),
                menu(filters.kind, AlertKind.values, kindLabel, (kind) {
                  priority = false;
                  filters.kind = kind;
                }),
                menu(filters.event, AlertEvent.values, eventLabel, (event) {
                  priority = false;
                  filters.event = event;
                }),
                menu(
                  filters.order,
                  AlertOrder.values,
                  (order) => order == AlertOrder.date
                      ? t('الأحدث أولاً', 'Newest first')
                      : t('الأعلى خطورة أولاً', 'Highest CVSS first'),
                  (order) {
                    priority = false;
                    filters.order = order;
                  },
                ),
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: TextButton(
                    onPressed: resetFilters,
                    child: Text(t('مسح الفلاتر', 'Clear filters')),
                  ),
                ),
                if (snapshot != null)
                  Text(
                    t(
                      '${displayed.length} سجل ثغرة / نشرة',
                      '${displayed.length} vulnerability/advisory records',
                    ),
                  ),
                if (snapshot != null && displayed.isEmpty)
                  Text(
                    t(
                      'لا توجد نتائج مطابقة ضمن الفترة والفلاتر الحالية.',
                      'No records match the current period and filters.',
                    ),
                  ),
              ],
            ),
          ),
          SliverPadding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            sliver: SliverList.builder(
              itemCount: displayed.length,
              itemBuilder: (_, index) {
                final a = displayed[index];
                return Card(
                  child: ListTile(
                    title: Text(
                      [
                        a.vendor,
                        a.product,
                      ].where((v) => v.isNotEmpty).join(' · '),
                    ),
                    subtitle: Text(
                      '${a.id} · ${a.date}\n${a.value('title')}',
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                    ),
                    trailing: a.critical
                        ? const Icon(
                            Icons.warning_amber_rounded,
                            color: Color(0xffff737c),
                          )
                        : null,
                    onTap: () => showDetails(a),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Future<void> showDetails(Alert alert) async {
    final expiry = DateTime.parse(
      '${alert.date}T00:00:00Z',
    ).add(const Duration(days: 3));
    final remaining = expiry.difference(DateTime.now());
    if (remaining <= Duration.zero) return;
    ModalRoute<void>? detailRoute;
    final expiryTimer = Timer(remaining, () {
      final route = detailRoute;
      if (route != null && route.isActive) route.navigator?.removeRoute(route);
    });
    try {
      await showDialog<void>(
        context: context,
        builder: (context) {
          detailRoute = ModalRoute.of<void>(context);
          return _AlertDetails(
            alert: alert,
            arabic: widget.arabic,
            openLink: openLink,
          );
        },
      );
    } finally {
      expiryTimer.cancel();
    }
  }

  String get reportScope => [
    period,
    kindLabel(filters.kind),
    eventLabel(filters.event),
    filters.vendors?.join(', ') ?? vendorLabel,
    filters.products?.join(', ') ?? productLabel,
    if (filters.query.isNotEmpty) filters.query,
  ].join(' · ');

  Future<void> export({required bool print}) async {
    final rows = filters.apply(recent);
    final data = snapshot;
    if (data == null) return;
    final report = SecurityReport(
      rows,
      data.meta,
      arabic: widget.arabic,
      scope: reportScope,
    );
    try {
      await native.invokeMethod<void>(print ? 'printReport' : 'shareReport', {
        'contents': print ? report.html() : report.csv(),
        'name':
            'falcon-eye-${DateTime.now().toUtc().toIso8601String().split('T').first}.csv',
      });
    } on Exception {
      message(t('تعذر فتح التقرير', 'Unable to open report'));
    }
  }

  Widget reportsPage(List<Alert> rows) {
    final totals = filters.vendorTotals(rows);
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Text(
          t('التقرير التنفيذي', 'Executive report'),
          style: Theme.of(context).textTheme.headlineSmall,
        ),
        Text(reportScope),
        if (snapshot != null) ...[
          Wrap(
            spacing: 8,
            children: [
              metric(t('إجمالي السجلات', 'Total records'), rows.length),
              metric(
                kindLabel(AlertKind.critical),
                rows.where((a) => a.critical).length,
              ),
              metric(
                t('استغلال مؤكد', 'Confirmed exploitation'),
                rows.where((a) => a.exploited).length,
              ),
            ],
          ),
          const SizedBox(height: 16),
          Text(
            t(
              'أعلى ١٠ موردين حسب عدد السجلات',
              'Top 10 vendors by record count',
            ),
          ),
          for (final vendor in totals.take(10))
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 5),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('${vendor.key} · ${vendor.value}'),
                  LinearProgressIndicator(
                    value: vendor.value / totals.first.value,
                  ),
                ],
              ),
            ),
          if (rows.isEmpty)
            Text(t('لا توجد نتائج مطابقة', 'No matching results')),
          const SizedBox(height: 16),
          OutlinedButton(
            onPressed: () => export(print: false),
            child: Text(t('تصدير Excel (CSV)', 'Export Excel (CSV)')),
          ),
          OutlinedButton(
            onPressed: () => export(print: true),
            child: Text(t('طباعة / حفظ PDF', 'Print / Save PDF')),
          ),
          Text(
            t(
              'تشمل التقارير جميع نتائج الفلاتر الحالية. الأعداد حسب السجلات المتاحة وقد تتداخل الحرجة والمستغلة.',
              'Reports include all matching records. Critical and exploited records may overlap.',
            ),
          ),
        ],
      ],
    );
  }

  Widget sourcesPage() {
    final sources = snapshot?.meta['sources'] as Map<String, dynamic>? ?? {};
    final health =
        snapshot?.meta['source_health'] as Map<String, dynamic>? ?? {};
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Text(
          t('حالة المصادر', 'Source status'),
          style: Theme.of(context).textTheme.headlineSmall,
        ),
        if (health.isNotEmpty)
          Text(
            '${t('المصادر المحدثة', 'Fresh sources')} · ${health.values.where((s) => s is Map && s['fresh'] == true).length} / ${health.length}',
          ),
        if (snapshot != null && snapshot!.meta['last_success'] == null)
          Text(t('لا يوجد جلب ناجح مؤكد', 'No successful fetch recorded')),
        for (final entry in sources.entries)
          if (entry.value case final Map status)
            Card(
              child: ListTile(
                title: Text('${status['name'] ?? entry.key}'),
                subtitle: Text(
                  [
                    switch (status['state']) {
                      'queued' => t('بانتظار الجلب', 'Queued'),
                      'running' => t('جارٍ الجلب', 'Fetching'),
                      'cached' => t('بيانات محفوظة', 'Cached'),
                      'ok' => t('متصل', 'Connected'),
                      'error' => t('خطأ', 'Error'),
                      _ => '${status['status'] ?? '—'}',
                    },
                    if (status['last_success'] != null)
                      '${t('آخر جلب ناجح', 'Last successful fetch')} · ${status['last_success']}',
                    if (status['next_fetch'] != null)
                      '${t('الجلب التالي', 'Next fetch')} · ${status['next_fetch']}',
                  ].join('\n'),
                ),
              ),
            ),
      ],
    );
  }

  Widget preferencesPage() => ListView(
    padding: const EdgeInsets.all(16),
    children: [
      Text(
        t('التفضيلات', 'Preferences'),
        style: Theme.of(context).textTheme.headlineSmall,
      ),
      buttonFilters(),
      SwitchListTile(
        value: sound,
        title: Text(t('صوت التنبيهات أثناء فتح التطبيق', 'In-app alert sound')),
        subtitle: Text(
          t(
            'تنبيه للنتائج الجديدة الحرجة أو المستغلة حسب تفضيلاتك.',
            'Sounds for newly observed critical or exploited records that match your selections.',
          ),
        ),
        onChanged: (enabled) async {
          await prefs.setBool('sound', enabled);
          if (mounted) setState(() {});
          if (enabled) await playSound();
        },
      ),
      OutlinedButton(
        onPressed: playSound,
        child: Text(t('اختبار الصوت', 'Test sound')),
      ),
      if (defaultTargetPlatform == TargetPlatform.iOS)
        SwitchListTile(
          value: push,
          title: Text(
            t('تسجيل الجهاز لإشعارات آيفون', 'Register device for iPhone push'),
          ),
          subtitle: Text(
            t(
              'يتطلب تسليم الإشعارات ربط الخادم بخدمة Apple Push Notification.',
              'Delivery requires a server integration with Apple Push Notification service.',
            ),
          ),
          onChanged: configuringPush ? null : configurePush,
        ),
      if (pushStatus != null)
        Text(switch (pushStatus) {
          'registered' => t(
            'الجهاز مسجل لدى Apple. تسليم الخادم غير متاح حاليًا.',
            'Device registered with Apple. Server delivery is currently unavailable.',
          ),
          'denied' => t(
            'يمكنك السماح بالإشعارات من إعدادات آيفون.',
            'Allow notifications in iPhone Settings.',
          ),
          'disabled' => t(
            'تم تعطيل تسجيل الجهاز.',
            'Device registration is disabled.',
          ),
          _ => t('تعذر تسجيل الجهاز للإشعارات.', 'Device registration failed.'),
        }),
      const SizedBox(height: 16),
      OutlinedButton(
        onPressed: () => openLink(website.toString()),
        child: Text(t('موقع عين الصقر', 'Falcon Eye website')),
      ),
      Text('Falcon Eye · V$release'),
      const Text('© 2026 Tahseen M. Yaseen'),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final inWindow = recent;
    final rows = filters.apply(inWindow);
    return Scaffold(
      appBar: AppBar(
        title: Row(
          children: [
            Image.asset('assets/falcon-eye.png', width: 34, height: 34),
            const SizedBox(width: 8),
            Flexible(
              child: Text(
                t('عين الصقر', 'FALCON EYE'),
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
        actions: [
          IconButton(
            tooltip: t('الحساب', 'Account'),
            icon: const Icon(Icons.account_circle_outlined),
            onPressed: () => Navigator.of(context).push<void>(
              MaterialPageRoute(
                builder: (_) =>
                    AccountPage(api: widget.accountApi, arabic: widget.arabic),
              ),
            ),
          ),
          TextButton(
            onPressed: widget.switchLanguage,
            child: Text(widget.arabic ? 'English' : 'العربية'),
          ),
          IconButton(
            tooltip: t('تحديث', 'Refresh'),
            onPressed: loading ? null : refresh,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            if (loading) const LinearProgressIndicator(),
            if (failed)
              ListTile(
                leading: const Icon(Icons.cloud_off),
                title: Text(
                  t('تعذر تحديث التنبيهات', 'Unable to refresh alerts'),
                ),
                subtitle: snapshot == null
                    ? null
                    : Text(
                        t(
                          'عرض آخر جلب متاح',
                          'Showing the last available snapshot',
                        ),
                      ),
                trailing: TextButton(
                  onPressed: loading ? null : refresh,
                  child: Text(t('إعادة المحاولة', 'Retry')),
                ),
              ),
            if (snapshot?.meta['error'] != null)
              ListTile(
                title: Text(
                  t(
                    'أبلغ الخادم عن تعذر آخر جلب',
                    'The server reported a source refresh failure',
                  ),
                ),
              ),
            Expanded(
              child: switch (tab) {
                0 => alertsPage(rows, inWindow),
                1 => reportsPage(rows),
                2 => sourcesPage(),
                _ => preferencesPage(),
              },
            ),
          ],
        ),
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: tab,
        onDestinationSelected: (index) => setState(() => tab = index),
        destinations: [
          NavigationDestination(
            icon: const Icon(Icons.shield_outlined),
            label: t('التنبيهات', 'Alerts'),
          ),
          NavigationDestination(
            icon: const Icon(Icons.summarize_outlined),
            label: t('التقارير', 'Reports'),
          ),
          NavigationDestination(
            icon: const Icon(Icons.hub_outlined),
            label: t('المصادر', 'Sources'),
          ),
          NavigationDestination(
            icon: const Icon(Icons.tune),
            label: t('التفضيلات', 'Preferences'),
          ),
        ],
      ),
    );
  }
}

class _SelectionSheet extends StatefulWidget {
  const _SelectionSheet({
    required this.arabic,
    required this.options,
    required this.initial,
    required this.save,
  });
  final bool arabic;
  final List<String> options;
  final Set<String>? initial;
  final ValueChanged<Set<String>?> save;

  @override
  State<_SelectionSheet> createState() => _SelectionSheetState();
}

class _SelectionSheetState extends State<_SelectionSheet> {
  late Set<String>? selected = widget.initial?.toSet();
  String query = '';

  String t(String ar, String en) => widget.arabic ? ar : en;

  @override
  Widget build(BuildContext context) {
    final options = widget.options
        .where((v) => v.toLowerCase().contains(query.toLowerCase()))
        .toList();
    return Padding(
      padding: EdgeInsets.fromLTRB(
        16,
        16,
        16,
        MediaQuery.viewInsetsOf(context).bottom,
      ),
      child: SizedBox(
        height: MediaQuery.sizeOf(context).height * .48,
        child: Column(
          children: [
            TextField(
              decoration: InputDecoration(labelText: t('بحث', 'Search')),
              onChanged: (value) => setState(() => query = value),
            ),
            Wrap(
              spacing: 8,
              children: [
                TextButton(
                  onPressed: () => setState(() => selected = null),
                  child: Text(t('اختيار الكل', 'Select all')),
                ),
                TextButton(
                  onPressed: () => setState(() => selected = <String>{}),
                  child: Text(t('إلغاء الكل', 'Select none')),
                ),
                FilledButton(
                  onPressed: () {
                    widget.save(selected);
                    Navigator.pop(context);
                  },
                  child: Text(t('حفظ', 'Save')),
                ),
              ],
            ),
            Expanded(
              child: ListView.builder(
                itemCount: options.length,
                itemBuilder: (_, index) {
                  final item = options[index];
                  return CheckboxListTile(
                    title: Text(item),
                    value: selected?.contains(item) ?? true,
                    onChanged: (checked) => setState(() {
                      selected ??= widget.options.toSet();
                      if (checked == true) {
                        selected!.add(item);
                      } else {
                        selected!.remove(item);
                      }
                    }),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _AlertDetails extends StatelessWidget {
  const _AlertDetails({
    required this.alert,
    required this.arabic,
    required this.openLink,
  });
  final Alert alert;
  final bool arabic;
  final ValueChanged<String> openLink;

  String t(String ar, String en) => arabic ? ar : en;

  @override
  Widget build(BuildContext context) {
    final a = alert;
    final details = {
      t('تاريخ الحدث المؤهل', 'Qualifying event date'): a.date,
      'CVSS': a.value('cvss'),
      t('تصنيف المصدر', 'Source severity'): a.value('severity'),
      t('الإصدارات المتأثرة', 'Affected versions'): a.value('versions'),
      t('المصدر', 'Source'): a.value('source'),
      t('نوع الحدث', 'Event type'): a.value('event_type'),
      t('الاستغلال الفعلي', 'Active exploitation'): a.exploited
          ? t('مؤكد', 'Confirmed')
          : t(
              'غير مؤكد من المصادر المتاحة',
              'Not confirmed by available sources',
            ),
      t('تاريخ النشر', 'Original publication'): a.value('published'),
      t('آخر تعديل', 'Last modified'): a.value('modified'),
      t('تاريخ الإدراج في KEV', 'KEV listing date'): a.value('kev_added'),
      t('أقدم رصد محفوظ', 'Earliest retained observation'): a.value(
        'first_seen',
      ),
      t('تاريخ النشرة الأولية', 'Initial advisory date'): a.value(
        'advisory_published',
      ),
      t('تاريخ مراجعة النشرة', 'Advisory revision'): a.value('revision_date'),
      t('المكونات', 'Named components'): a.strings('components').join(', '),
    };
    final links = [
      (t('النشرة الأصلية', 'Original advisory'), a.value('url')),
      (
        t('دليل الاستغلال', 'Exploitation evidence'),
        a.value('exploitation_reference'),
      ),
      (
        t('التوصيات الرسمية', 'Official recommendations'),
        a.value('recommendation_url'),
      ),
      for (final url in a.references)
        (t('مرجع إضافي', 'Additional reference'), url),
      for (final evidence in a.objects('source_evidence'))
        (
          '${evidence['source'] ?? t('المصدر', 'Source')}',
          '${evidence['url'] ?? ''}',
        ),
    ];
    return AlertDialog(
      title: Text(a.id),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('${a.vendor} · ${a.product}'),
            const SizedBox(height: 8),
            Text(a.value('title')),
            const SizedBox(height: 8),
            for (final entry in details.entries)
              if (entry.value.isNotEmpty) Text('${entry.key} · ${entry.value}'),
            const SizedBox(height: 8),
            Text(
              t(
                'بيانات من المصدر. لم يتم التحقق المستقل من النشرة.',
                'Source-reported evidence. The advisory has not been independently verified.',
              ),
            ),
            for (final (label, url) in links)
              if (Uri.tryParse(url) case final Uri uri
                  when uri.scheme == 'https' && uri.host.isNotEmpty)
                TextButton(onPressed: () => openLink(url), child: Text(label)),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(t('إغلاق', 'Close')),
        ),
      ],
    );
  }
}
