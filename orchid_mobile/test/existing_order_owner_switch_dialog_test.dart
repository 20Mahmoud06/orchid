import 'dart:async';
import 'dart:convert';

import 'package:ORCHID/core/app_keys.dart';
import 'package:ORCHID/features/checkout/cubit/checkout_cubit.dart';
import 'package:ORCHID/features/my_wallet/view/screens/my_wallet_screen.dart';
import 'package:ORCHID/features/payment/data/paymob_payment_repository.dart';
import 'package:ORCHID/features/payment/models/existing_order_payment_args.dart';
import 'package:ORCHID/features/payment/models/paymob_payment.dart';
import 'package:ORCHID/features/payment/view/screens/payment_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'helpers/test_harness.dart';

const _orderId = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
const _orderArgsCard = ExistingOrderPaymentArgs(
  orderId: _orderId,
  orderCode: 'OWNER-A-ORDER',
  initialMethod: 'card',
  totalAmount: 250,
  ownerId: 'owner-a',
);
const _orderArgsCash = ExistingOrderPaymentArgs(
  orderId: _orderId,
  orderCode: 'OWNER-A-ORDER',
  initialMethod: 'cash',
  totalAmount: 250,
  ownerId: 'owner-a',
);
const _orderArgsWallet = ExistingOrderPaymentArgs(
  orderId: _orderId,
  orderCode: 'OWNER-A-ORDER',
  initialMethod: 'wallet',
  totalAmount: 250,
  ownerId: 'owner-a',
);

String _jwtFor(String userId) {
  final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
  String segment(Object value) =>
      base64Url.encode(utf8.encode(jsonEncode(value))).replaceAll('=', '');
  return '${segment({'alg': 'HS256', 'typ': 'JWT'})}.'
      '${segment({'sub': userId, 'aud': 'authenticated', 'role': 'authenticated', 'iat': now, 'exp': now + 3600})}.'
      'diagnostic-signature';
}

final _authHttpClient = MockClient((request) async {
  if (request.url.path.endsWith('/auth/v1/user')) {
    final token = request.headers['authorization']!.substring('Bearer '.length);
    final claims =
        jsonDecode(
              utf8.decode(
                base64Url.decode(base64Url.normalize(token.split('.')[1])),
              ),
            )
            as Map<String, dynamic>;
    final id = claims['sub'] as String;
    return http.Response(
      jsonEncode({
        'id': id,
        'aud': 'authenticated',
        'role': 'authenticated',
        'email': '$id@example.test',
        'app_metadata': <String, dynamic>{
          'provider': 'email',
          'providers': ['email'],
        },
        'user_metadata': <String, dynamic>{},
        'created_at': '2026-01-01T00:00:00.000Z',
        'updated_at': '2026-01-01T00:00:00.000Z',
      }),
      200,
      headers: const {'content-type': 'application/json'},
    );
  }
  return http.Response('{}', 404);
});

class _PendingChangeRepository extends PaymobPaymentRepository {
  final Completer<void> change = Completer<void>();
  int changeCalls = 0;
  String? lastMethod;

  @override
  Future<void> changeOrderPaymentMethod({
    required String orderId,
    required String paymentMethod,
  }) {
    changeCalls++;
    lastMethod = paymentMethod;
    return change.future;
  }

  @override
  Future<PaymentSnapshot> fetchStatus(String orderId) async => PaymentSnapshot(
    orderId: orderId,
    orderCode: 'OWNER-A-ORDER',
    orderStatus: 'PENDING',
    orderPaymentStatus: 'unpaid',
    latestAttemptStatus: null,
    orderTotal: 250,
  );
}

Widget _app({
  required GlobalKey<NavigatorState> navigatorKey,
  required Widget home,
}) => ScreenUtilInit(
  designSize: const Size(375, 812),
  builder: (_, child) => BlocProvider<CheckoutCubit>.value(
    value: CheckoutCubit.instance,
    child: MaterialApp(
      navigatorKey: navigatorKey,
      scaffoldMessengerKey: scaffoldMessengerKey,
      home: child,
    ),
  ),
  child: home,
);

Future<void> _switchToOwnerB() async {
  await Supabase.instance.client.auth.setSession(
    'refresh-owner-b',
    accessToken: _jwtFor('owner-b'),
  );
  expect(Supabase.instance.client.auth.currentUser?.id, 'owner-b');
}

Future<void> _completeScreenRoute(
  WidgetTester tester,
  GlobalKey<NavigatorState> navigatorKey,
  Route<void> route,
  Future<dynamic> routeResult,
) async {
  navigatorKey.currentState!.removeRoute(route);
  await tester.pump();
  await routeResult;
  await tester.pumpWidget(const SizedBox.shrink());
}

Future<void> _expectOwnedDialogThenSwitch(
  WidgetTester tester,
  _PendingChangeRepository repository,
  String expectedMethod,
  Future<void> Function() start,
) async {
  await start();
  await tester.pump();
  expect(repository.changeCalls, 1);
  expect(repository.lastMethod, expectedMethod);
  expect(find.byType(CircularProgressIndicator), findsOneWidget);
  await _switchToOwnerB();
  repository.change.complete();
  await tester.pump();
  await tester.pump();
  expect(find.byType(CircularProgressIndicator), findsNothing);
  expect(
    find.text('unrelated-owner-route', skipOffstage: false),
    findsOneWidget,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await TestHarness.loadFonts();
    await Supabase.initialize(
      url: 'https://orchid-owner-test.supabase.co',
      publishableKey: 'sb_publishable_unit_test_key',
      httpClient: _authHttpClient,
      authOptions: const FlutterAuthClientOptions(autoRefreshToken: false),
    );
  });

  setUp(() async {
    await Supabase.instance.client.auth.setSession(
      'refresh-owner-a',
      accessToken: _jwtFor('owner-a'),
    );
  });

  tearDown(() => Supabase.instance.client.auth.stopAutoRefresh());

  testWidgets(
    'Native existing-order Card dismisses only its dialog after owner switch',
    (tester) async {
      TestHarness.useDesignSize(tester);
      final repository = _PendingChangeRepository();
      final navigatorKey = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        _app(
          navigatorKey: navigatorKey,
          home: const Scaffold(body: Text('unrelated-owner-route')),
        ),
      );
      final route = PageRouteBuilder<void>(
        transitionDuration: Duration.zero,
        reverseTransitionDuration: Duration.zero,
        pageBuilder: (_, _, _) => PaymentScreen(
          existingOrder: _orderArgsCard,
          paymentRepository: repository,
        ),
      );
      final routeResult = navigatorKey.currentState!.push(route);
      await tester.pump();
      await _expectOwnedDialogThenSwitch(
        tester,
        repository,
        'card',
        () => tester.tap(find.text('CONFIRM')),
      );
      expect(find.byType(PaymentScreen, skipOffstage: false), findsOneWidget);
      expect(find.text('CONFIRM'), findsNothing);
      await _completeScreenRoute(tester, navigatorKey, route, routeResult);
    },
  );

  testWidgets(
    'Native existing-order Cash dismisses only its dialog after owner switch',
    (tester) async {
      TestHarness.useDesignSize(tester);
      final repository = _PendingChangeRepository();
      final navigatorKey = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        _app(
          navigatorKey: navigatorKey,
          home: const Scaffold(body: Text('unrelated-owner-route')),
        ),
      );
      final route = PageRouteBuilder<void>(
        transitionDuration: Duration.zero,
        reverseTransitionDuration: Duration.zero,
        pageBuilder: (_, _, _) => PaymentScreen(
          existingOrder: _orderArgsCash,
          paymentRepository: repository,
        ),
      );
      final routeResult = navigatorKey.currentState!.push(route);
      await tester.pump();
      await tester.tap(find.text('CONFIRM'));
      await tester.pump();
      expect(find.text('Confirm Cash Payment'), findsOneWidget);
      await _expectOwnedDialogThenSwitch(
        tester,
        repository,
        'cash',
        () => tester.tap(find.text('CONFIRM').last),
      );
      expect(find.byType(PaymentScreen, skipOffstage: false), findsOneWidget);
      expect(find.text('CONFIRM'), findsNothing);
      await _completeScreenRoute(tester, navigatorKey, route, routeResult);
    },
  );

  testWidgets(
    'Native existing-order Wallet dismisses only its dialog after owner switch',
    (tester) async {
      TestHarness.useDesignSize(tester);
      final repository = _PendingChangeRepository();
      final navigatorKey = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        _app(
          navigatorKey: navigatorKey,
          home: const Scaffold(body: Text('unrelated-owner-route')),
        ),
      );
      final route = PageRouteBuilder<void>(
        transitionDuration: Duration.zero,
        reverseTransitionDuration: Duration.zero,
        pageBuilder: (_, _, _) => MyWalletScreen(
          existingOrder: _orderArgsWallet,
          paymentRepository: repository,
        ),
      );
      final routeResult = navigatorKey.currentState!.push(route);
      await tester.pump();
      await tester.pump();
      await tester.enterText(find.byType(TextField), '01012345678');
      await tester.pump();
      await tester.ensureVisible(find.text('PAY WITH WALLET'));
      await tester.tap(find.text('PAY WITH WALLET'));
      await tester.pump();
      expect(find.text('Confirm Vodafone Cash Payment'), findsOneWidget);
      await _expectOwnedDialogThenSwitch(
        tester,
        repository,
        'wallet',
        () => tester.tap(find.text('CONFIRM').last),
      );
      expect(find.byType(MyWalletScreen, skipOffstage: false), findsOneWidget);
      expect(
        <String, int>{
          'old_amount': find.text('EGP 250.00').evaluate().length,
          'wallet_action': find.text('PAY WITH WALLET').evaluate().length,
        },
        <String, int>{'old_amount': 0, 'wallet_action': 0},
      );
      await _completeScreenRoute(tester, navigatorKey, route, routeResult);
    },
  );
}
