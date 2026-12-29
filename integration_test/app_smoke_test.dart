// Drives the real app on a device or simulator with no server: first launch,
// onboarding, the email screen and its validation, and a clean failure when
// the code cannot be sent. Build it WITHOUT API_HOST, so no mail goes out.
//
//   flutter drive -d <device> --driver test_driver/integration_test.dart \
//     --target integration_test/app_smoke_test.dart
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:metafter/core/auth/otp_auth_service.dart';
import 'package:metafter/core/config/environment_config.dart';
import 'package:metafter/core/routes/app_router.dart';
import 'package:metafter/main.dart';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  String location() {
    final routes = AppRouter.router.routerDelegate.currentConfiguration;
    return routes.isEmpty ? AppRouter.splash : routes.last.matchedLocation;
  }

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
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
    await binding.takeScreenshot('smoke-${++shots}-$name');
  }

  testWidgets('first launch reaches the email screen and fails cleanly offline',
      (tester) async {
    expect(const String.fromEnvironment('API_HOST'), isEmpty,
        reason: 'this test must not reach a server; drop API_HOST');

    await bootstrap(environment: Environment.local, appTitle: 'Metafter Smoke');
    await OtpAuthService.instance.signOut();

    // Splash decides where to go after ~1.8 s.
    await settle(tester, () => location() != AppRouter.splash);
    expect(location(), isNot(AppRouter.splash), reason: 'stuck on splash');
    await tester.pump(const Duration(seconds: 1));

    // A device that finished signup before goes to the email screen instead.
    if (location() == AppRouter.onboarding) {
      expect(find.text('Get Started'), findsOneWidget);
      await shot(tester, 'onboarding');
      await tester.tap(find.text('Get Started'));
    }
    await settle(tester, () => find.text('Email ID').evaluate().isNotEmpty);
    expect(location(), AppRouter.signupBasics);
    expect(find.text('What should I call you?'), findsOneWidget);

    final fields = find.byType(TextField);
    final next = find.text('Next');

    // An invalid email keeps Next disabled.
    await tester.enterText(fields.at(0), 'Luna Ray');
    await tester.enterText(fields.at(1), 'not-an-email');
    await tester.pump();
    await tester.tap(next, warnIfMissed: false);
    await tester.pump(const Duration(milliseconds: 500));
    expect(location(), AppRouter.signupBasics);
    expect(find.byType(SnackBar), findsNothing,
        reason: 'Next must not submit an invalid email');
    await shot(tester, 'invalid-email');

    // A valid email submits; with no server the app says so and stays put.
    await tester.enterText(fields.at(1), 'smoke@example.com');
    await tester.pump();
    await tester.tap(next);
    await settle(tester, () => find.byType(SnackBar).evaluate().isNotEmpty);
    expect(find.byType(SnackBar), findsOneWidget,
        reason: 'a failed send must tell the user');
    expect(location(), AppRouter.signupBasics);
    expect(find.text('Next'), findsOneWidget,
        reason: 'the button must recover from "Sending code…"');
    await shot(tester, 'offline-error');

    tester.platformDispatcher.semanticsEnabledTestValue = false;
  });
}
