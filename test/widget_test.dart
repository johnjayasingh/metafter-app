import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:metafter/core/proximity/simulated_proximity_engine.dart';
import 'package:metafter/core/routes/app_router.dart';
import 'package:metafter/core/widgets/peer_avatar.dart';
import 'package:metafter/features/signup/data/signup_draft.dart';
import 'package:metafter/main.dart';

import 'shell/shell_fakes.dart';
import 'services/fakes.dart';

/// App-shell smoke tests: the real MetafterApp (router, theme, HomeShell)
/// against a fully faked AppServices graph — no sqflite, no BLE, no network.
void main() {
  setUp(() {
    // Route splash straight to Home instead of onboarding.
    SignupDraft.instance.isOnboarded = true;
  });

  Future<void> pumpToHome(WidgetTester tester) async {
    // The shell is laid out to a 393 × 852 phone frame (Figma). On the test
    // default of 800 × 600 the card's lower rows fall outside the viewport,
    // and opening a dropdown there trips a layout assert inside Flutter's
    // own dropdown route — an artefact of the surface, not of the app.
    tester.view.physicalSize = const Size(393 * 3, 852 * 3);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const MetafterApp());
    // AppRouter.router is a process-wide singleton, so force the location
    // instead of relying on the splash timer state of earlier tests.
    AppRouter.router.go(AppRouter.home);
    // Let the splash beat's 1800 ms timer fire so it never leaks.
    await tester.pump(const Duration(milliseconds: 1900));
    await tester.pumpAndSettle();
  }

  testWidgets('Home renders the idle discovery card', (tester) async {
    installShellTestServices();
    await pumpToHome(tester);

    // Passive presence: the shell fake advertises by default, so the idle
    // card states that others can already see you.
    expect(find.text('You are discoverable'), findsOneWidget);
    expect(find.text('Let’s Go!'), findsOneWidget);
    expect(find.text('Discoverable for the next'), findsOneWidget);
    expect(find.text('Set Distance'), findsOneWidget);
  });

  testWidgets('duration row opens the picker and persists the choice',
      (tester) async {
    final services = installShellTestServices();
    await pumpToHome(tester);

    // Default 4 hrs from settings.
    expect(find.text('4 hrs'), findsOneWidget);

    await tester.tap(find.text('4 hrs'));
    await tester.pumpAndSettle();

    // Spec options are all on offer (DESIGN_SPEC §4.1).
    expect(find.text('30 min'), findsOneWidget);
    expect(find.text('8 hrs'), findsOneWidget);

    await tester.tap(find.text('8 hrs').last);
    await tester.pumpAndSettle();

    expect(services.settings.discoverableDuration.value,
        const Duration(hours: 8));
    expect(find.text('8 hrs'), findsOneWidget);
  });

  testWidgets('starting a session shows the Meet radar with simulated peers',
      (tester) async {
    final engine = SimulatedProximityEngine(timeScale: 0.01);
    final session = FakeSessionService(engine: engine);
    final services = installShellTestServices(engine: engine, session: session);
    // Disable the looping radar animations so pumpAndSettle can settle.
    (services.settings as FakeSettingsRepository).reduceMotion.value = true;

    await pumpToHome(tester);
    await tester.tap(find.text('Let’s Go!'));
    await tester.pump();

    // Meet state is on.
    expect(find.text('You are discoverable'), findsOneWidget);
    expect(find.textContaining('Time Remaining:'), findsOneWidget);

    // Simulated personas pop into range over the (scaled) first seconds.
    for (var i = 0;
        i < 60 && find.byType(PeerAvatar).evaluate().isEmpty;
        i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(find.byType(PeerAvatar), findsWidgets);

    // End the session (confirm dialog) — back to Home, engine stopped.
    await tester.tap(find.text('End Session'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('End'));
    await tester.pumpAndSettle();

    // Idle again — and still passively discoverable.
    expect(find.text('You are discoverable'), findsOneWidget);
    expect(engine.isRunning, isFalse);
    await engine.dispose();
  });

  testWidgets('radar rings span the card when nobody is nearby',
      (tester) async {
    // Regression: the radar Stack is handed loose constraints, so without a
    // peer bubble (an Align, which fills) it shrink-wrapped to the centre
    // avatar and painted the rings and pulse inside that ~108-wide box —
    // invisible behind the avatar. Standing alone is the first thing every
    // user sees, so this is the case that must be asserted, not the one with
    // simulated peers in it.
    installShellTestServices(session: FakeSessionService());
    await pumpToHome(tester);
    await tester.tap(find.text('Let’s Go!'));
    await tester.pump();

    final rings = find.byWidgetPredicate((w) =>
        w is CustomPaint && w.painter.runtimeType.toString() == '_RingsPainter');
    expect(rings, findsOneWidget);
    expect(tester.getSize(rings).width, greaterThan(300));
    expect(tester.getSize(rings).height, greaterThan(300));
  });
}
