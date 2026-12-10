import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:url_launcher/url_launcher.dart';

void main() {
  runApp(const FalconEyeApp());
}

class FalconEyeApp extends StatelessWidget {
  const FalconEyeApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Falcon Eye',
      debugShowCheckedModeBanner: false,
      locale: const Locale('ar'),
      supportedLocales: const [
        Locale('ar'),
        Locale('en'),
      ],
      localizationsDelegates:
          GlobalMaterialLocalizations.delegates,
      theme: ThemeData(
        brightness: Brightness.dark,
        scaffoldBackgroundColor:
            const Color(0xFF091522),
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF36CCE2),
          brightness: Brightness.dark,
        ),
        useMaterial3: true,
      ),
      home: const HomePage(),
    );
  }
}

class HomePage extends StatelessWidget {
  const HomePage({super.key});

  Future<void> openWebsite(
      BuildContext context) async {
    final url = Uri.parse(
      'https://cyber-alert-global.onrender.com/',
    );

    try {
      if (!await launchUrl(
        url,
        mode: LaunchMode.externalApplication,
      )) {
        throw Exception('Unable to open website');
      }
    } catch (_) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('تعذر فتح الموقع'),
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('FALCON EYE'),
        centerTitle: true,
      ),
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisAlignment:
                  MainAxisAlignment.center,
              children: [
                const Icon(
                  Icons.shield_outlined,
                  size: 100,
                  color: Color(0xFF36CCE2),
                ),
                const SizedBox(height: 24),
                const Text(
                  'عين الصقر للإنذار المبكر',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 26,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 16),
                const Text(
                  'رصد مبكر. تنبيه أسرع. قرار أوضح.',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 18,
                    color: Color(0xFFE8BD79),
                  ),
                ),
                const SizedBox(height: 32),
                FilledButton.icon(
                  onPressed: () =>
                      openWebsite(context),
                  icon: const Icon(Icons.language),
                  label: const Text('فتح منصة عين الصقر'),
                ),
                const SizedBox(height: 32),
                const Text('Mobile Beta 1.0'),
                const Text('Falcon Eye - FEWS'),
                const Text('© 2026 Tahseen M. Yaseen'),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
