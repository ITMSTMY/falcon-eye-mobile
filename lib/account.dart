import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

class AccountFailure implements Exception {
  const AccountFailure(this.code);
  final String code;
}

class AccountApi {
  AccountApi(this._client, this._origin);

  final http.Client _client;
  final Uri _origin;
  String? _session;

  Future<Map<String, dynamic>> request(
    String action, [
    Map<String, String>? body,
  ]) async {
    final req = http.Request(
      body == null ? 'GET' : 'POST',
      _origin.resolve('/api/account/$action'),
    )..followRedirects = false;
    if (_session case final token?) {
      req.headers['Cookie'] = 'ca_session=$token';
    }
    if (body != null) {
      req.headers['Origin'] = _origin.origin;
      req.headers['Content-Type'] = 'application/json';
      req.body = jsonEncode(body);
    }
    final response = await _client
        .send(req)
        .then(http.Response.fromStream)
        .timeout(const Duration(seconds: 20));
    final decoded = jsonDecode(utf8.decode(response.bodyBytes));
    if (decoded is! Map<String, dynamic>) throw const FormatException();
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw AccountFailure(decoded['error']?.toString() ?? '');
    }
    if (action == 'login') {
      final cookie = response.headers['set-cookie'] ?? '';
      _session = RegExp(
        r'(?:^|,\s*)ca_session=([A-Za-z0-9_-]{43})(?:;|$)',
      ).firstMatch(cookie)?.group(1);
      if (_session == null) throw const FormatException();
    }
    if (action == 'logout' || action == 'status' && decoded['user'] == null) {
      _session = null;
    }
    return decoded;
  }
}

enum AccountMode { login, register, reset }

class AccountPage extends StatefulWidget {
  const AccountPage({super.key, required this.api, required this.arabic});
  final AccountApi api;
  final bool arabic;

  @override
  State<AccountPage> createState() => _AccountPageState();
}

class _AccountPageState extends State<AccountPage> {
  final identity = TextEditingController();
  final password = TextEditingController();
  final otp = TextEditingController();
  final form = GlobalKey<FormState>();
  AccountMode mode = AccountMode.login;
  bool codeRequested = false;
  bool busy = true;
  bool accountsAvailable = false;
  bool emailAvailable = false;
  bool emailSupported = false;
  String? user;
  String? message;

  String t(String ar, String en) => widget.arabic ? ar : en;

  @override
  void initState() {
    super.initState();
    load();
  }

  @override
  void dispose() {
    identity.dispose();
    password.dispose();
    otp.dispose();
    super.dispose();
  }

  Future<void> load() => perform(readStatus);

  Future<void> readStatus() async {
    final status = await widget.api.request('status');
    if (!mounted) return;
    setState(() {
      accountsAvailable = true;
      emailAvailable = status['email_auth'] == true;
      emailSupported = status.containsKey('email_auth');
      user = status['email'] as String? ?? status['user'] as String?;
    });
  }

  Future<void> perform(Future<void> Function() action) async {
    setState(() {
      busy = true;
      message = null;
    });
    try {
      await action();
    } on AccountFailure catch (failure) {
      if (mounted) setState(() => message = failureMessage(failure.code));
    } on Exception {
      if (mounted) {
        setState(
          () => message = t(
            'تعذر الاتصال بخدمة الحسابات.',
            'Could not connect to the account service.',
          ),
        );
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  String failureMessage(String code) => switch (code) {
    'Invalid credentials' || 'Invalid credentials or OTP' => t(
      'بيانات الدخول أو رمز المصادقة غير صحيحة.',
      'Sign-in details or authenticator code are incorrect.',
    ),
    'Invalid or expired code' => t(
      'رمز البريد غير صحيح أو انتهت صلاحيته.',
      'The email code is incorrect or expired.',
    ),
    'Too many attempts' => t(
      'محاولات كثيرة. أعد المحاولة لاحقًا.',
      'Too many attempts. Try again later.',
    ),
    'Email accounts unavailable' => t(
      'التسجيل واستعادة كلمة المرور بالبريد غير متاحين حاليًا.',
      'Email registration and password reset are currently unavailable.',
    ),
    _ => t('تعذّر إكمال الطلب.', 'Could not complete the request.'),
  };

  void switchMode(AccountMode next) {
    form.currentState?.reset();
    setState(() {
      mode = next;
      codeRequested = false;
      message = null;
      password.clear();
      otp.clear();
    });
  }

  Future<void> submit({bool resend = false}) async {
    if (!resend && !(form.currentState?.validate() ?? false)) return;
    final identifier = identity.text.trim();
    if (mode == AccountMode.login &&
        !emailSupported &&
        identifier.contains('@')) {
      setState(
        () => message = t(
          'الدخول بالبريد غير متاح على هذا الخادم بعد.',
          'Email sign-in is not available on this server yet.',
        ),
      );
      return;
    }
    await perform(() async {
      final purpose = mode == AccountMode.register ? 'register' : 'reset';
      if (mode == AccountMode.login) {
        await widget.api.request('login', {
          identifier.contains('@') ? 'email' : 'name': identifier,
          'password': password.text,
          'otp': otp.text.trim(),
        });
        if (!mounted) return;
        password.clear();
        otp.clear();
        await readStatus();
      } else if (!codeRequested || resend) {
        await widget.api.request('email-code', {
          'purpose': purpose,
          'email': identifier,
        });
        if (!mounted) return;
        setState(() {
          otp.clear();
          codeRequested = true;
          message = t(
            'إذا كان البريد مؤهلًا، سيصلك رمز صالح لمدة ١٥ دقيقة.',
            'If the address is eligible, you’ll receive a code valid for 15 minutes.',
          );
        });
      } else {
        await widget.api.request('email-confirm', {
          'purpose': purpose,
          'email': identifier,
          'code': otp.text.trim(),
          'password': password.text,
        });
        if (!mounted) return;
        final registered = mode == AccountMode.register;
        switchMode(AccountMode.login);
        identity.text = identifier;
        setState(
          () => message = registered
              ? t(
                  'تم إنشاء حسابك. سجّل الدخول.',
                  'Your account is ready. Sign in.',
                )
              : t(
                  'تم تحديث كلمة المرور. سجّل الدخول.',
                  'Your password was updated. Sign in.',
                ),
        );
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final login = mode == AccountMode.login;
    final title = switch (mode) {
      AccountMode.login => t('تسجيل الدخول', 'Sign in'),
      AccountMode.register => t('إنشاء حساب', 'Create an account'),
      AccountMode.reset => t('استعادة كلمة المرور', 'Reset password'),
    };
    return Scaffold(
      appBar: AppBar(title: Text(t('حساب عين الصقر', 'Falcon Eye account'))),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 480),
            child: ListView(
              padding: const EdgeInsets.all(24),
              children: [
                if (busy) const LinearProgressIndicator(),
                if (user case final signedIn?) ...[
                  Text(
                    t('تم تسجيل الدخول', 'Signed in'),
                    style: Theme.of(context).textTheme.headlineSmall,
                  ),
                  Text(signedIn, textDirection: TextDirection.ltr),
                  const SizedBox(height: 16),
                  OutlinedButton(
                    onPressed: busy
                        ? null
                        : () => perform(() async {
                            await widget.api.request('logout', {});
                            if (!mounted) return;
                            identity.clear();
                            password.clear();
                            otp.clear();
                            setState(() => user = null);
                          }),
                    child: Text(t('تسجيل الخروج', 'Sign out')),
                  ),
                ] else if (accountsAvailable) ...[
                  Text(title, style: Theme.of(context).textTheme.headlineSmall),
                  const SizedBox(height: 16),
                  Form(
                    key: form,
                    child: AutofillGroup(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          TextFormField(
                            controller: identity,
                            enabled: !busy && !codeRequested,
                            textDirection: TextDirection.ltr,
                            autocorrect: false,
                            keyboardType: TextInputType.emailAddress,
                            autofillHints: login
                                ? const [AutofillHints.username]
                                : const [AutofillHints.email],
                            decoration: InputDecoration(
                              labelText: login
                                  ? (emailSupported
                                        ? t(
                                            'البريد الإلكتروني أو اسم المستخدم',
                                            'Email or username',
                                          )
                                        : t('اسم المستخدم', 'Username'))
                                  : t('البريد الإلكتروني', 'Email'),
                            ),
                            validator: (value) =>
                                value == null ||
                                    value.trim().isEmpty ||
                                    !login && !value.contains('@')
                                ? t(
                                    'أدخل بيانات الحساب.',
                                    'Enter your account details.',
                                  )
                                : null,
                          ),
                          if (login || codeRequested)
                            TextFormField(
                              controller: password,
                              enabled: !busy,
                              obscureText: true,
                              autofillHints: login
                                  ? const [AutofillHints.password]
                                  : const [AutofillHints.newPassword],
                              decoration: InputDecoration(
                                labelText: login
                                    ? t('كلمة المرور', 'Password')
                                    : t('كلمة المرور الجديدة', 'New password'),
                              ),
                              validator: (value) =>
                                  value == null ||
                                      value.length < 12 ||
                                      value.length > 128
                                  ? t(
                                      'كلمة المرور من ١٢ إلى ١٢٨ حرفًا.',
                                      'Use 12 to 128 characters.',
                                    )
                                  : null,
                            ),
                          if (login || codeRequested)
                            TextFormField(
                              controller: otp,
                              enabled: !busy,
                              keyboardType: TextInputType.number,
                              textDirection: TextDirection.ltr,
                              autofillHints: login
                                  ? null
                                  : const [AutofillHints.oneTimeCode],
                              decoration: InputDecoration(
                                labelText: login
                                    ? t(
                                        'رمز المصادقة، إذا كانت مفعّلة',
                                        'Authenticator code, if enabled',
                                      )
                                    : t(
                                        'الرمز المرسل إلى بريدك',
                                        'Code sent to your email',
                                      ),
                              ),
                              validator: (value) =>
                                  !login &&
                                      !RegExp(
                                        r'^\d{8}$',
                                      ).hasMatch(value?.trim() ?? '')
                                  ? t(
                                      'أدخل الرمز المكوّن من ٨ أرقام.',
                                      'Enter the 8-digit code.',
                                    )
                                  : null,
                            ),
                          const SizedBox(height: 20),
                          FilledButton(
                            onPressed: busy ? null : submit,
                            child: Text(
                              login || codeRequested
                                  ? title
                                  : t(
                                      'إرسال رمز التحقق',
                                      'Send verification code',
                                    ),
                            ),
                          ),
                          if (codeRequested)
                            TextButton(
                              onPressed: busy
                                  ? null
                                  : () => submit(resend: true),
                              child: Text(
                                t('إعادة إرسال الرمز', 'Resend code'),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                  if (login && emailAvailable) ...[
                    TextButton(
                      onPressed: busy
                          ? null
                          : () => switchMode(AccountMode.register),
                      child: Text(t('إنشاء حساب', 'Create an account')),
                    ),
                    TextButton(
                      onPressed: busy
                          ? null
                          : () => switchMode(AccountMode.reset),
                      child: Text(t('نسيت كلمة المرور؟', 'Forgot password?')),
                    ),
                  ],
                  if (!login)
                    TextButton(
                      onPressed: busy
                          ? null
                          : () => switchMode(AccountMode.login),
                      child: Text(t('العودة لتسجيل الدخول', 'Back to sign in')),
                    ),
                ] else if (!busy)
                  OutlinedButton(
                    onPressed: load,
                    child: Text(t('إعادة المحاولة', 'Retry')),
                  ),
                if (message case final text?)
                  Padding(
                    padding: const EdgeInsets.only(top: 16),
                    child: Semantics(liveRegion: true, child: Text(text)),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
