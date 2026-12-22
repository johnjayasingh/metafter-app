// Signs in through the real app on a device or emulator, against a real
// server, with the code the server emails. README.md has the command.
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:metafter/core/auth/otp_auth_service.dart';
import 'package:metafter/core/config/environment_config.dart';
import 'package:metafter/core/routes/app_router.dart';
import 'package:metafter/main.dart';

/// Web address of the mailpit that catches the server's mail.
const _mailpit = String.fromEnvironment('MAILPIT');

Future<String> _mailedCode(String email) async {
  final mail = Dio(BaseOptions(baseUrl: '$_mailpit/api/v1'));
  for (var i = 0; i < 100; i++) {
    final res = await mail.get<Map<String, dynamic>>('/search',
        queryParameters: {'query': 'to:"$email"'});
    final found = res.data!['messages'] as List;
    if (found.isNotEmpty) {
      final body = await mail.get<Map<String, dynamic>>(
          '/message/${(found.first as Map)['ID']}');
      return RegExp(r'\b\d{6}\b')
          .firstMatch(body.data!['Text'] as String)![0]!;
    }
    await Future<void>.delayed(const Duration(milliseconds: 200));
  }
  throw StateError('no mail for $email');
}

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  String location() {
    final routes = AppRouter.router.routerDelegate.currentConfiguration;
    // Empty until the first frame.
    return routes.isEmpty ? AppRouter.splash : routes.last.matchedLocation;
  }

  /// Pumps until [done] or [timeout]; real network calls need real time.
  Future<void> settle(WidgetTester tester, bool Function() done,
      {Duration timeout = const Duration(seconds: 20)}) async {
    final end = DateTime.now().add(timeout);
    while (!done() && DateTime.now().isBefore(end)) {
      await tester.pump(const Duration(milliseconds: 200));
    }
  }

  var shots = 0;
  Future<void> shot(WidgetTester tester, String name) async {
    if (Platform.isAndroid && shots == 0) {
      await binding.convertFlutterSurfaceToImage();
    }
    // Let the transition finish; iOS captures what is already on screen.
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
    await binding.takeScreenshot('${++shots}-$name');
  }

  testWidgets('a new user signs in with the emailed code', (tester) async {
    expect(_mailpit, isNotEmpty, reason: 'pass --dart-define=MAILPIT=...');
    expect(const String.fromEnvironment('API_HOST'), isNotEmpty,
        reason: 'pass --dart-define=API_HOST=...');

    await bootstrap(environment: Environment.local, appTitle: 'Metafter E2E');
    // A previous run may have left a session on this device.
    await OtpAuthService.instance.signOut();
    // The splash moves on by itself; going elsewhere before that is undone.
    await settle(tester, () => location() != AppRouter.splash);
    await tester.pump(const Duration(seconds: 1));
    AppRouter.router.go(AppRouter.signupBasics);
    await settle(tester, () => find.text('Email ID').evaluate().isNotEmpty);

    final email = 'e2e-${DateTime.now().millisecondsSinceEpoch}'
        '-${Platform.operatingSystem}@example.com';
    final fields = find.byType(TextField);
    await tester.enterText(fields.at(0), 'Luna Ray');
    await tester.enterText(fields.at(1), email);
    await tester.pump();
    await shot(tester, 'email');

    await tester.tap(find.text('Next'));
    await settle(tester, () => location() == AppRouter.signupOtp);
    expect(location(), AppRouter.signupOtp,
        reason: 'the server did not accept the email');
    await settle(tester,
        () => find.textContaining(email, findRichText: true).evaluate().isNotEmpty);
    await shot(tester, 'code-sent');

    // The email screen stays mounted below this one; the last field is on top.
    final codeField = find.byType(TextField).last;
    await tester.enterText(codeField, '000000');
    await tester.pump();
    await tester.tap(find.text('Continue'));
    await settle(tester,
        () => find.textContaining('isn’t right').evaluate().isNotEmpty);
    expect(find.textContaining('isn’t right'), findsOneWidget,
        reason: 'a wrong code must be refused by the server');
    await shot(tester, 'wrong-code');

    // The message covers the Continue button until it goes away.
    await settle(tester, () => find.byType(SnackBar).evaluate().isEmpty);
    final code = await _mailedCode(email);
    await tester.enterText(codeField, code);
    await tester.pump();
    await tester.tap(find.text('Continue'));
    await settle(tester, () => location() == AppRouter.signupProfile);
    expect(location(), AppRouter.signupProfile);
    expect(await OtpAuthService.instance.isSignedIn(), isTrue);
    expect(await OtpAuthService.instance.currentSub(), isNotEmpty);
    await tester.pump(const Duration(seconds: 1));
    await shot(tester, 'signed-in');

    // The iOS simulator can switch accessibility on mid-test. Flutter would
    // report the handle that it opens as leaked.
    tester.platformDispatcher.semanticsEnabledTestValue = false;
  });
}
