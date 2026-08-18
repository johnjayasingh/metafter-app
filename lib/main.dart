import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'core/config/environment_config.dart';
import 'core/data/mock_data.dart';
import 'core/network/api_client.dart';
import 'core/routes/app_router.dart';
import 'core/widgets/session_timeout_dialog.dart';
import 'core/services/app_services.dart';
import 'core/services/bootstrap_services.dart';
import 'core/theme/app_theme.dart';
import 'features/signup/data/signup_draft.dart';

/// Global navigator key — allows triggering navigation from outside the
/// widget tree (e.g. session timeout handlers).
final GlobalKey<NavigatorState> navigatorKey = GlobalKey<NavigatorState>();

/// Shared bootstrap for every flavor entrypoint.
///
/// Each flavor (`main.dart`, `main_dev.dart`, `main_uat.dart`,
/// `main_local.dart`) sets its [Environment] then calls [bootstrap].
Future<void> bootstrap({
  required Environment environment,
  String? appTitle,
  bool debugBanner = false,
}) async {
  WidgetsFlutterBinding.ensureInitialized();

  EnvironmentConfig.setEnvironment(environment);
  ApiClient().initialize();

  // When the Cognito session can't be refreshed, send the user back to the
  // phone entry to re-authenticate (signUpWithPhone is idempotent, so the
  // same screens serve both first-time signup and returning-user login).
  ApiClient().onSessionTimeout = () async {
    await SignupDraft.instance.signOut();
    // Wipe every local table before routing to signup so the next account on
    // a shared device never inherits the previous user's messages,
    // connections, or encounters. Guarded because the service graph may not
    // be installed yet if a timeout fires mid-bootstrap.
    if (AppServices.isReady) await wipeLocalData();
    AppRouter.router.go(AppRouter.signupBasics);
    // Tell the user why they landed back on signup — silently dumping them
    // there read as a crash.
    final ctx = navigatorKey.currentContext;
    if (ctx != null && ctx.mounted) {
      unawaited(showDialog<void>(
        context: ctx,
        builder: (_) => const SessionTimeoutDialog(),
      ));
    }
  };

  // Restore any previously-persisted signup draft (keeps the user signed
  // in across launches).
  await SignupDraft.instance.load();

  // Restore the "Demo Content" switch first: it decides whether proximity is
  // simulated or real, and the engine is built during bootstrap below.
  await MockData.loadDemoContent();

  // Build the local-first service graph (crypto keys, SQLite repositories,
  // proximity engine, relay transport) and install it as AppServices.I.
  // Proximity follows the switch — simulated peers ONLY while Demo Content is
  // on, real BLE otherwise, in every flavor.
  await initAppServices(simulated: MockData.demoContent);

  // Prefill the signup draft with mock data so we can tab through the
  // multi-step signup flow without retyping everything. Demo Content only —
  // it must never land on a real account.
  MockData.prefillSignupDraft();

  SystemChrome.setSystemUIOverlayStyle(
    const SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: Brightness.dark,
    ),
  );

  runApp(MetafterApp(
    title: appTitle ?? 'Metafter',
    debugBanner: debugBanner,
  ));
}

class MetafterApp extends StatelessWidget {
  const MetafterApp({
    super.key,
    this.title = 'Metafter',
    this.debugBanner = false,
  });

  final String title;
  final bool debugBanner;

  @override
  Widget build(BuildContext context) {
    return MaterialApp.router(
      title: title,
      debugShowCheckedModeBanner: debugBanner,
      theme: AppTheme.lightTheme,
      routerConfig: AppRouter.router,
      builder: (context, child) {
        if (child == null) return const SizedBox.shrink();
        // Accessibility "Larger Text": scale all type by 15%. Applied here so
        // every route inherits it; the switch previously changed nothing.
        if (!AppServices.isReady) return child;
        return ValueListenableBuilder<bool>(
          valueListenable: AppServices.I.settings.largerText,
          builder: (context, larger, _) => MediaQuery.withClampedTextScaling(
            minScaleFactor: larger ? 1.15 : 1.0,
            maxScaleFactor: larger ? 1.3 : 1.0,
            child: child,
          ),
        );
      },
    );
  }
}

/// Production entrypoint.
Future<void> main() async {
  await bootstrap(environment: Environment.production);
}
