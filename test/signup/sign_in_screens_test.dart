import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:metafter/core/auth/otp_auth_service.dart';
import 'package:metafter/core/domain/models.dart';
import 'package:metafter/core/network/api_exceptions.dart';
import 'package:metafter/core/routes/app_router.dart';
import 'package:metafter/core/services/app_services.dart';
import 'package:metafter/features/signup/data/signup_draft.dart';
import 'package:metafter/main.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../shell/shell_fakes.dart';

/// Signs in as [sub] with code 123456; anything else is wrong.
class _FakeAuth extends OtpAuthService {
  _FakeAuth(this.sub);

  final String sub;
  bool signedIn = false;

  @override
  Future<int> sendCode(String email) async => 60;

  @override
  Future<String> verifyCode(String email, String code) async {
    if (code != '123456') {
      throw UnauthorizedException()
        ..code = 'otp_invalid'
        ..details = {'attemptsLeft': 4};
    }
    signedIn = true;
    return sub;
  }

  @override
  Future<bool> isSignedIn() async => signedIn;

  @override
  Future<String?> currentSub() async => sub;

  @override
  Future<void> signOut() async => signedIn = false;
}

void main() {
  late AppServices services;

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    services = installShellTestServices();
    SignupDraft.instance
      ..reset()
      ..isOnboarded = false
      ..name = 'Luna Ray'
      ..email = 'luna@example.com';
  });

  String location() =>
      AppRouter.router.routerDelegate.currentConfiguration.last.matchedLocation;

  Future<void> pumpApp(WidgetTester tester, String at) async {
    tester.view.physicalSize = const Size(393 * 3, 852 * 3);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);
    AppRouter.router.go(at);
    await tester.pumpWidget(const MetafterApp());
    await tester.pump(const Duration(milliseconds: 1900)); // splash timer
    await tester.pump(const Duration(milliseconds: 400));
  }

  Future<void> enter(WidgetTester tester, String code) async {
    await tester.enterText(find.byType(TextField), code);
    await tester.pump();
    await tester.tap(find.text('Continue'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
  }

  void holdAccount(String sub) {
    (services.profile.profile as ValueNotifier<MyProfile?>).value =
        MyProfile(sub: sub, name: 'Luna Ray');
  }

  testWidgets('email leads to the code screen', (tester) async {
    OtpAuthService.instance = _FakeAuth('me');
    await pumpApp(tester, AppRouter.signupBasics);
    expect(find.textContaining('Phone'), findsNothing);
    await tester.tap(find.text('Next'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.textContaining('luna@example.com', findRichText: true),
        findsWidgets);
    expect(find.text('Resend in 60s'), findsOneWidget);
  });

  testWidgets('a wrong code says how many tries are left', (tester) async {
    OtpAuthService.instance = _FakeAuth('me');
    await pumpApp(tester, AppRouter.signupOtp);
    await enter(tester, '999999');
    expect(find.text('That code isn’t right. 4 tries left.'), findsOneWidget);
    expect(location(), AppRouter.signupOtp);
  });

  testWidgets('a new user goes on to set up a profile', (tester) async {
    OtpAuthService.instance = _FakeAuth('me');
    await pumpApp(tester, AppRouter.signupOtp);
    await enter(tester, '123456');
    expect(location(), AppRouter.signupProfile);
  });

  testWidgets('signing back in keeps the data and goes home', (tester) async {
    OtpAuthService.instance = _FakeAuth('me');
    holdAccount('me');
    await pumpApp(tester, AppRouter.signupOtp);
    await enter(tester, '123456');
    expect(location(), AppRouter.home);
    expect(services.profile.profile.value?.sub, 'me');
  });

  testWidgets('another account is warned, and going back keeps the data',
      (tester) async {
    final auth = OtpAuthService.instance = _FakeAuth('someone-else');
    holdAccount('me');
    await pumpApp(tester, AppRouter.signupOtp);
    await enter(tester, '123456');
    expect(find.text('Another account is on this phone'), findsOneWidget);
    expect(services.profile.profile.value?.sub, 'me');

    await tester.tap(find.text('Go back'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(location(), AppRouter.signupBasics);
    expect(services.profile.profile.value?.sub, 'me');
    expect(await auth.isSignedIn(), isFalse);
  });

  testWidgets('another account replaces the data only when told to',
      (tester) async {
    OtpAuthService.instance = _FakeAuth('someone-else');
    holdAccount('me');
    SignupDraft.instance.company = 'Old Co';
    // No documents folder here; without an answer the lookup never returns.
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        (_) async => null);
    await pumpApp(tester, AppRouter.signupOtp);
    await enter(tester, '123456');
    await tester.tap(find.text('Delete and continue'));
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(services.profile.profile.value, isNull);
    expect(SignupDraft.instance.company, isEmpty);
    expect(SignupDraft.instance.email, 'luna@example.com');
    expect(location(), AppRouter.signupProfile);
  });

  for (final (signedIn, expected) in [
    (true, AppRouter.home),
    (false, AppRouter.signupBasics),
  ]) {
    testWidgets('launch with an account, signed in: $signedIn → $expected',
        (tester) async {
      OtpAuthService.instance = _FakeAuth('me')..signedIn = signedIn;
      holdAccount('me');
      await pumpApp(tester, AppRouter.splash);
      expect(location(), expected);
    });
  }
}
