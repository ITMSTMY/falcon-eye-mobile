import 'dart:convert';

import 'package:falcon_eye_mobile/account.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

final host = Uri.parse('https://accounts.example.com');
const email = 'person@example.com';
const password = 'example-password';
const token = 'abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQ';

void main() {
  test('uses the server session and clears it after sign out', () async {
    String? cookie;
    final client = MockClient((request) async {
      expect(request.url.origin, host.origin);
      expect(request.followRedirects, isFalse);
      cookie = request.headers['cookie'];
      if (request.url.path.endsWith('/login')) {
        expect(request.headers['origin'], host.origin);
        expect(jsonDecode(request.body), {
          'email': email,
          'password': password,
        });
        return http.Response(
          '{"user":"account"}',
          200,
          headers: {
            'set-cookie': 'ca_session=$token; Path=/; Secure; HttpOnly',
          },
        );
      }
      if (request.url.path.endsWith('/logout')) {
        return http.Response('{"ok":true}', 200);
      }
      return http.Response('{"user":null}', 200);
    });
    addTearDown(client.close);
    final api = AccountApi(client, host);
    await api.request('login', {'email': email, 'password': password});
    expect(cookie, isNull);
    await api.request('logout', {});
    expect(cookie, 'ca_session=$token');
    await api.request('status');
    expect(cookie, isNull);
  });

  testWidgets('registers only after the server accepts the email code', (
    tester,
  ) async {
    final actions = <String>[];
    final client = MockClient((request) async {
      final action = request.url.pathSegments.last;
      actions.add(action);
      if (action == 'status') {
        return http.Response('{"email_auth":true,"user":null}', 200);
      }
      if (action == 'email-code') {
        expect(jsonDecode(request.body), {
          'email': email,
          'purpose': 'register',
        });
        return http.Response('{"ok":true}', 202);
      }
      expect(action, 'email-confirm');
      expect(jsonDecode(request.body), {
        'email': email,
        'purpose': 'register',
        'code': '12345678',
        'password': password,
      });
      return http.Response('{"ok":true}', 200);
    });
    addTearDown(client.close);
    await tester.pumpWidget(
      MaterialApp(
        home: AccountPage(api: AccountApi(client, host), arabic: false),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Create an account'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField).first, email);
    await tester.tap(find.text('Send verification code'));
    await tester.pumpAndSettle();
    expect(actions, ['status', 'email-code']);
    final fields = find.byType(TextFormField);
    await tester.enterText(fields.at(1), password);
    await tester.enterText(fields.at(2), '12345678');
    await tester.tap(find.widgetWithText(FilledButton, 'Create an account'));
    await tester.pumpAndSettle();
    expect(actions, ['status', 'email-code', 'email-confirm']);
    expect(find.text('Your account is ready. Sign in.'), findsOneWidget);
  });
}
