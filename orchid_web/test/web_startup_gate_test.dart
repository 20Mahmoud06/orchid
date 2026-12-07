import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ORCHID/core/router/app_routes.dart';
import 'package:ORCHID/features/auth/recovery_flow_state.dart';
import 'package:ORCHID/features/auth/view/screens/web_startup_gate.dart';
import 'package:ORCHID/features/payment/data/web_tab_close.dart';

/// Kashier's `merchantRedirect` is the web origin plus the order id as a plain
/// query value (no fragment). These tests pin the first routing decision the
/// app makes on that URL: a signed-in customer must reach the verification
/// screen, everyone else keeps the normal startup route.
const _orderId = '6f1a2b3c-4d5e-4f60-8a9b-0c1d2e3f4a5b';
const _origin = 'https://orchid-web-beta.vercel.app';

void main() {
  late List<String?> pushedRoutes;
  late List<String> replacedBrowserRoutes;

  setUp(() {
    replacedBrowserRoutes = <String>[];
    returnUrlReplacementOverride = replacedBrowserRoutes.add;
    RecoveryFlowState.instance.reset();
  });

  tearDown(() {
    returnUrlReplacementOverride = null;
    RecoveryFlowState.instance.reset();
  });

  Future<void> pumpGate(
    WidgetTester tester, {
    required Uri uri,
    required Future<String> Function() authState,
  }) async {
    pushedRoutes = <String?>[];

    await tester.pumpWidget(
      MaterialApp(
        key: UniqueKey(),
        home: WebStartupGate(authStateResolver: authState, returnUri: uri),
        onGenerateRoute: (settings) {
          pushedRoutes.add(settings.name);
          return MaterialPageRoute(
            settings: settings,
            builder: (_) => const Scaffold(body: SizedBox.shrink()),
          );
        },
      ),
    );

    // The gate starts an async resolve in initState; the loading view keeps a
    // spinner turning, so settle with explicit pumps instead of pumpAndSettle.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump(const Duration(seconds: 1));
  }

  testWidgets('signed-in payment return opens the payment-result screen', (
    tester,
  ) async {
    await pumpGate(
      tester,
      uri: Uri.parse('$_origin/?order_id=$_orderId'),
      authState: () async => 'home',
    );

    expect(pushedRoutes, hasLength(1));
    expect(
      pushedRoutes.single,
      '${AppRoutes.paymentResult}?order_id=$_orderId',
    );

    // The router receives the id as a query value on the named route.
    final parsed = Uri.parse(pushedRoutes.single!);
    expect(parsed.path, AppRoutes.paymentResult);
    expect(parsed.queryParameters['order_id'], _orderId);
  });

  testWidgets('the id survives the parameters Kashier appends', (tester) async {
    await pumpGate(
      tester,
      uri: Uri.parse(
        '$_origin/?order_id=$_orderId'
        '&paymentStatus=SUCCESS&signature=sig&transactionId=TX-1'
        '&merchantOrderId=$_orderId',
      ),
      authState: () async => 'home',
    );

    expect(
      pushedRoutes.single,
      '${AppRoutes.paymentResult}?order_id=$_orderId',
    );
    expect(replacedBrowserRoutes, [
      '${AppRoutes.paymentResult}?order_id=$_orderId',
    ]);
  });

  testWidgets(
    'Paymob merchant_order_id routes and strips callback parameters',
    (tester) async {
      await pumpGate(
        tester,
        uri: Uri.parse(
          '$_origin/?merchant_order_id=$_orderId&success=true'
          '&amount_cents=64000&transaction_id=TX-2&hmac=callback#/main-nav',
        ),
        authState: () async => 'home',
      );

      expect(
        pushedRoutes.single,
        '${AppRoutes.paymentResult}?order_id=$_orderId',
      );
      expect(replacedBrowserRoutes, [
        '${AppRoutes.paymentResult}?order_id=$_orderId',
      ]);
      expect(replacedBrowserRoutes.single, isNot(contains('success')));
      expect(replacedBrowserRoutes.single, isNot(contains('hmac')));
    },
  );

  testWidgets('Kashier callback routes and strips provider parameters', (
    tester,
  ) async {
    await pumpGate(
      tester,
      uri: Uri.parse(
        '$_origin/?order_id=$_orderId&paymentStatus=SUCCESS'
        '&transactionId=TX-1&signature=callback#/main-nav',
      ),
      authState: () async => 'home',
    );

    expect(
      pushedRoutes.single,
      '${AppRoutes.paymentResult}?order_id=$_orderId',
    );
    expect(replacedBrowserRoutes, [
      '${AppRoutes.paymentResult}?order_id=$_orderId',
    ]);
    expect(replacedBrowserRoutes.single, isNot(contains('paymentStatus')));
    expect(replacedBrowserRoutes.single, isNot(contains('signature')));
  });

  testWidgets('an ordinary signed-in visit still opens main navigation', (
    tester,
  ) async {
    await pumpGate(
      tester,
      uri: Uri.parse('$_origin/'),
      authState: () async => 'home',
    );

    expect(pushedRoutes, [AppRoutes.mainNav]);
    expect(replacedBrowserRoutes, isEmpty);
  });

  testWidgets('a signed-out payment return keeps the login route', (
    tester,
  ) async {
    await pumpGate(
      tester,
      uri: Uri.parse('$_origin/?order_id=$_orderId'),
      authState: () async => 'login',
    );

    expect(pushedRoutes, [AppRoutes.login]);
  });

  testWidgets('profile completion is never skipped for a payment return', (
    tester,
  ) async {
    await pumpGate(
      tester,
      uri: Uri.parse('$_origin/?order_id=$_orderId'),
      authState: () async => 'completeProfile',
    );

    expect(pushedRoutes, [AppRoutes.completeProfile]);
  });

  testWidgets('a failed auth lookup falls back to login, not payment result', (
    tester,
  ) async {
    await pumpGate(
      tester,
      uri: Uri.parse('$_origin/?order_id=$_orderId'),
      authState: () async => throw StateError('session lookup failed'),
    );

    expect(pushedRoutes, [AppRoutes.login]);
  });

  testWidgets(
    'session restoration keeps an active recovery flow on the recovery route',
    (tester) async {
      RecoveryFlowState.instance.begin();

      await pumpGate(
        tester,
        uri: Uri.parse('$_origin/'),
        authState: () async => 'home',
      );

      expect(pushedRoutes, [AppRoutes.resetPassword]);
      expect(replacedBrowserRoutes, isEmpty);
    },
  );

  testWidgets('startup leaves an already-open recovery screen untouched', (
    tester,
  ) async {
    RecoveryFlowState.instance.screenShown();

    await pumpGate(
      tester,
      uri: Uri.parse('$_origin/'),
      authState: () async => 'home',
    );

    expect(pushedRoutes, isEmpty);
  });

  testWidgets('a recovery callback URL wins over the resolved login route', (
    tester,
  ) async {
    await pumpGate(
      tester,
      uri: Uri.parse('$_origin/?code=one-time-code#/reset-password'),
      authState: () async => 'login',
    );

    expect(pushedRoutes, [AppRoutes.resetPassword]);
  });

  testWidgets('an ordinary signed-out visit still opens login', (tester) async {
    await pumpGate(
      tester,
      uri: Uri.parse('$_origin/'),
      authState: () async => 'login',
    );

    expect(pushedRoutes, [AppRoutes.login]);
  });

  testWidgets(
    'after recovery is cleared, login home and payment routing stay unchanged',
    (tester) async {
      RecoveryFlowState.instance.claimScreen();
      RecoveryFlowState.instance.exit();

      await pumpGate(
        tester,
        uri: Uri.parse('$_origin/'),
        authState: () async => 'login',
      );
      expect(pushedRoutes, [AppRoutes.login]);

      await pumpGate(
        tester,
        uri: Uri.parse('$_origin/'),
        authState: () async => 'home',
      );
      expect(pushedRoutes, [AppRoutes.mainNav]);
      expect(replacedBrowserRoutes, isEmpty);

      await pumpGate(
        tester,
        uri: Uri.parse('$_origin/?order_id=$_orderId'),
        authState: () async => 'home',
      );
      expect(
        pushedRoutes.single,
        '${AppRoutes.paymentResult}?order_id=$_orderId',
      );
    },
  );
}
