import 'package:flutter/material.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ORCHID/core/app_keys.dart';
import 'package:ORCHID/core/router/app_router.dart';
import 'package:ORCHID/core/router/app_routes.dart';
import 'package:ORCHID/features/auth/recovery_flow_state.dart';
import 'package:ORCHID/features/auth/recovery_link_handler.dart';
import 'package:ORCHID/features/auth/utils/web_recovery_link.dart';
import 'package:ORCHID/features/auth/view/screens/forgot_password_screen.dart';
import 'package:ORCHID/features/auth/view/screens/web_startup_gate.dart';
import 'package:ORCHID/features/auth/view/widgets/reset_password_dialog.dart';

import 'helpers/test_harness.dart';

/// Verifies the Web-only password-recovery handoff: the email link returns to
/// the browser app, the dedicated route survives a refresh, and the app never
/// falls back to the native custom scheme (which belongs to orchid_mobile).
void main() {
  setUpAll(() async {
    await TestHarness.boot();
  });

  setUp(() {
    RecoveryFlowState.instance.reset();
  });

  tearDown(() {
    RecoveryFlowState.instance.reset();
    TestHarness.tearDown();
  });

  test('Web recovery redirect uses the Web app, never the native scheme', () {
    expect(
      webPasswordRecoveryRedirect,
      'https://orchid-web-beta.vercel.app/#/reset-password',
    );
    expect(
      webPasswordRecoveryRedirect,
      isNot(contains('com.example.orchid://')),
    );
    expect(
      WebRecoveryLink.isRecoveryRoute(Uri.parse(webPasswordRecoveryRedirect)),
      isTrue,
    );
  });

  test(
    'recovery callback is recognised with and without the one-time code',
    () {
      expect(
        WebRecoveryLink.isRecoveryRoute(
          Uri.parse(
            'https://orchid-web-beta.vercel.app/'
            '?code=one-time-code#/reset-password',
          ),
        ),
        isTrue,
      );
      expect(
        WebRecoveryLink.isRecoveryRoute(
          Uri.parse('https://orchid-web-beta.vercel.app/#/reset-password'),
        ),
        isTrue,
      );
      expect(
        WebRecoveryLink.isRecoveryRoute(
          Uri.parse('https://orchid-web-beta.vercel.app/?code=one-time-code'),
        ),
        isFalse,
      );
    },
  );

  testWidgets('opening the recovery route shows the recovery screen', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(1280, 900);
    addTearDown(() {
      tester.view.resetDevicePixelRatio();
      tester.view.resetPhysicalSize();
    });

    await tester.pumpWidget(
      ScreenUtilInit(
        designSize: const Size(375, 812),
        minTextAdapt: true,
        splitScreenMode: true,
        builder: (context, child) => MaterialApp(
          initialRoute: AppRoutes.resetPassword,
          onGenerateRoute: AppRouter.generateRoute,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(ForgotPasswordScreen), findsOneWidget);
    final screen = tester.widget<ForgotPasswordScreen>(
      find.byType(ForgotPasswordScreen),
    );
    expect(screen.recoveryMode, isTrue);
    expect(find.byType(ResetPasswordDialog), findsOneWidget);
    expect(RecoveryFlowState.instance.isActive, isTrue);
    expect(RecoveryFlowState.instance.isScreenVisible, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('browser refresh keeps the recovery route as the initial screen', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(1280, 900);
    addTearDown(() {
      tester.view.resetDevicePixelRatio();
      tester.view.resetPhysicalSize();
    });

    // After the Supabase code is exchanged it is stripped from the address bar,
    // leaving the plain hash route. A refresh derives this same initialRoute
    // from the URL, so recovery mode must not depend on launch arguments.
    await tester.pumpWidget(
      ScreenUtilInit(
        designSize: const Size(375, 812),
        minTextAdapt: true,
        splitScreenMode: true,
        builder: (context, child) => MaterialApp(
          initialRoute: AppRoutes.resetPassword,
          onGenerateRoute: AppRouter.generateRoute,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(ForgotPasswordScreen), findsOneWidget);
    expect(find.byType(ResetPasswordDialog), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  test('an older owner cannot clear a newer recovery flow', () {
    final older = RecoveryFlowState.instance.claimScreen();
    final newer = RecoveryFlowState.instance.claimScreen();

    RecoveryFlowState.instance.exit(older);

    expect(RecoveryFlowState.instance.isActive, isTrue);
    expect(RecoveryFlowState.instance.isScreenVisible, isTrue);
    expect(RecoveryFlowState.instance.generation, newer);
  });

  test('sign-out clears the active recovery flow', () {
    RecoveryFlowState.instance.claimScreen();

    RecoveryLinkHandler.instance.debugHandleSignedOut();

    expect(RecoveryFlowState.instance.isActive, isFalse);
    expect(RecoveryFlowState.instance.isScreenVisible, isFalse);
  });

  test('successful completion by the active owner clears the flow', () {
    final owner = RecoveryFlowState.instance.claimScreen();

    RecoveryFlowState.instance.exit(owner);

    expect(RecoveryFlowState.instance.isActive, isFalse);
    expect(RecoveryFlowState.instance.isScreenVisible, isFalse);
  });

  test('invalidating an old flow does not invalidate a newer flow', () {
    final older = RecoveryFlowState.instance.begin();
    RecoveryFlowState.instance.exit(older);
    final newer = RecoveryFlowState.instance.begin();

    RecoveryFlowState.instance.exit(older);

    expect(RecoveryFlowState.instance.isActive, isTrue);
    expect(RecoveryFlowState.instance.generation, newer);
  });

  testWidgets(
    'disposing an old recovery screen leaves the newer flow visible',
    (tester) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(1280, 900);
      addTearDown(() {
        tester.view.resetDevicePixelRatio();
        tester.view.resetPhysicalSize();
      });

      await tester.pumpWidget(
        ScreenUtilInit(
          designSize: const Size(375, 812),
          minTextAdapt: true,
          splitScreenMode: true,
          builder: (context, child) => MaterialApp(
            navigatorKey: navigatorKey,
            initialRoute: AppRoutes.resetPassword,
            onGenerateRoute: AppRouter.generateRoute,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(ForgotPasswordScreen), findsOneWidget);
      final firstOwner = RecoveryFlowState.instance.generation;

      navigatorKey.currentState!.pushNamedAndRemoveUntil(
        AppRoutes.resetPassword,
        (route) => false,
      );
      await tester.pumpAndSettle();

      expect(find.byType(ForgotPasswordScreen), findsOneWidget);
      expect(find.byType(ResetPasswordDialog), findsOneWidget);
      expect(RecoveryFlowState.instance.isActive, isTrue);
      expect(RecoveryFlowState.instance.isScreenVisible, isTrue);
      expect(RecoveryFlowState.instance.generation, isNot(firstOwner));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'successful password reset completion clears the recovery flow',
    (tester) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(1280, 900);
      addTearDown(() {
        tester.view.resetDevicePixelRatio();
        tester.view.resetPhysicalSize();
      });

      await tester.pumpWidget(
        ScreenUtilInit(
          designSize: const Size(375, 812),
          minTextAdapt: true,
          splitScreenMode: true,
          builder: (context, child) => MaterialApp(
            home: const ForgotPasswordScreen(
              recoveryMode: true,
              onUpdatePassword: _noopUpdatePassword,
              onFinishPasswordReset: _noopFinishPasswordReset,
            ),
            onGenerateRoute: (settings) {
              return MaterialPageRoute(
                settings: settings,
                builder: (_) => Scaffold(body: Text(settings.name ?? '')),
              );
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(RecoveryFlowState.instance.isActive, isTrue);

      final fields = find.byType(TextField);
      await tester.enterText(fields.at(0), 'newpass1');
      await tester.enterText(fields.at(1), 'newpass1');
      await tester.tap(
        find.descendant(
          of: find.byType(ResetPasswordDialog),
          matching: find.text('Reset Password'),
        ),
      );
      await tester.pumpAndSettle();

      expect(RecoveryFlowState.instance.isActive, isFalse);
      expect(RecoveryFlowState.instance.isScreenVisible, isFalse);
      expect(find.text(AppRoutes.login), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'repeated recovery callbacks do not create duplicate recovery routes',
    (tester) async {
      var recoveryPushes = 0;

      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: navigatorKey,
          home: const Scaffold(body: Text('start')),
          onGenerateRoute: (settings) {
            if (settings.name == AppRoutes.resetPassword) {
              recoveryPushes++;
            }
            return MaterialPageRoute(
              settings: settings,
              builder: (_) => const Scaffold(body: Text('recovery')),
            );
          },
        ),
      );
      await tester.pump();

      RecoveryLinkHandler.instance.debugHandlePasswordRecovery();
      await tester.pumpAndSettle();
      RecoveryLinkHandler.instance.debugHandlePasswordRecovery();
      await tester.pumpAndSettle();

      expect(recoveryPushes, 1);
      expect(find.text('recovery'), findsOneWidget);
      expect(RecoveryFlowState.instance.isActive, isTrue);
    },
  );

  testWidgets(
    'production splash startup opens and preserves an active recovery flow',
    (tester) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(1280, 900);
      addTearDown(() {
        tester.view.resetDevicePixelRatio();
        tester.view.resetPhysicalSize();
      });

      RecoveryFlowState.instance.begin();

      await tester.pumpWidget(
        ScreenUtilInit(
          designSize: const Size(375, 812),
          minTextAdapt: true,
          splitScreenMode: true,
          builder: (context, child) => MaterialApp(
            initialRoute: AppRoutes.splash,
            onGenerateRoute: AppRouter.generateRoute,
          ),
        ),
      );

      expect(find.byType(WebStartupGate), findsOneWidget);

      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();

      expect(find.byType(ForgotPasswordScreen), findsOneWidget);
      expect(find.byType(ResetPasswordDialog), findsOneWidget);
      expect(RecoveryFlowState.instance.isActive, isTrue);
      expect(RecoveryFlowState.instance.isScreenVisible, isTrue);
      expect(tester.takeException(), isNull);
    },
  );
}

Future<void> _noopUpdatePassword(String newPassword) async {}

Future<void> _noopFinishPasswordReset() async {}
