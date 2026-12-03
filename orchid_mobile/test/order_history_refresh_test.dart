import 'package:ORCHID/core/app_keys.dart';
import 'package:ORCHID/core/router/app_router.dart';
import 'package:ORCHID/features/checkout/cubit/checkout_cubit.dart';
import 'package:ORCHID/features/order/cubit/orders_cubit.dart';
import 'package:ORCHID/features/order/models/customer_order.dart';
import 'package:ORCHID/features/order/view/screens/order_history_screen.dart';
import 'package:ORCHID/features/payment/data/paymob_payment_repository.dart';
import 'package:ORCHID/features/payment/models/paymob_payment.dart';
import 'package:ORCHID/features/payment/view/screens/payment_pending_screen.dart';
import 'package:ORCHID/features/payment/view/screens/payment_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'helpers/test_harness.dart';

const _orderId = 'b2a657a7-53ba-44e2-a08b-df54c1f5d6f1';

CustomerOrder _order({
  String status = 'PENDING',
  String paymentStatus = 'unpaid',
  String paymentMethod = 'card',
  int total = 250,
}) => CustomerOrder(
  id: _orderId,
  orderCode: 'ORD-7',
  status: status,
  createdAt: DateTime(2026),
  total: total,
  items: const [],
  paymentMethod: paymentMethod,
  paymentStatus: paymentStatus,
);

class _FakeRepository extends PaymobPaymentRepository {
  _FakeRepository(this.snapshot);

  final PaymentSnapshot snapshot;
  int statusCalls = 0;

  @override
  Future<PaymentSnapshot> fetchStatus(String orderId) async {
    statusCalls += 1;
    return snapshot;
  }
}

Widget _app(Widget home) => ScreenUtilInit(
  designSize: const Size(375, 812),
  builder: (context, child) => BlocProvider<CheckoutCubit>.value(
    value: CheckoutCubit.instance,
    child: MaterialApp(
      navigatorKey: navigatorKey,
      scaffoldMessengerKey: scaffoldMessengerKey,
      onGenerateRoute: AppRouter.generateRoute,
      home: child,
    ),
  ),
  child: home,
);

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 5; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

/// Backgrounds the app and brings it back using the transitions Flutter
/// accepts (a direct resumed → paused jump trips the lifecycle assertions).
Future<void> _backgroundAndResume(WidgetTester tester) async {
  for (final state in const [
    AppLifecycleState.inactive,
    AppLifecycleState.hidden,
    AppLifecycleState.paused,
    AppLifecycleState.hidden,
    AppLifecycleState.inactive,
    AppLifecycleState.resumed,
  ]) {
    tester.binding.handleAppLifecycleStateChanged(state);
    await tester.pump();
  }
  // Supabase Auth starts a periodic token-refresh timer on `resumed`; the test
  // clock would otherwise finish with a pending timer.
  Supabase.instance.client.auth.stopAutoRefresh();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  var orderCreations = 0;

  setUp(() async {
    await TestHarness.boot();
    orderCreations = 0;
    CheckoutCubit.debugCreateOrder = (params) async {
      orderCreations += 1;
      return <String, dynamic>{
        'order_id': _orderId,
        'order_code': 'ORD-7',
        'total': 250,
      };
    };
  });

  tearDown(() {
    CheckoutCubit.debugCreateOrder = null;
    OrdersCubit.debugFetchOrders = null;
    TestHarness.tearDown();
  });

  group('R7/R10 — Order History refreshes after payment activity', () {
    testWidgets('resuming the app re-reads history and shows the new state',
        (tester) async {
      TestHarness.useDesignSize(tester);
      var fetchCalls = 0;
      OrdersCubit.debugFetchOrders = () async {
        fetchCalls += 1;
        return [
          _order(paymentStatus: fetchCalls == 1 ? 'unpaid' : 'paid'),
        ];
      };

      await tester.pumpWidget(
        _app(OrderHistoryScreen(onBackPressed: () {})),
      );
      await _settle(tester);

      expect(fetchCalls, 1);
      expect(OrdersCubit.instance.orders.single.paymentStatus, 'unpaid');

      await _backgroundAndResume(tester);
      await _settle(tester);

      expect(fetchCalls, 2, reason: 'one refresh per resume');
      expect(
        OrdersCubit.instance.orders.single.paymentStatus,
        'paid',
        reason: 'the changed payment state is visible after resume',
      );

      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('disposing the screen removes the lifecycle observer',
        (tester) async {
      TestHarness.useDesignSize(tester);
      var fetchCalls = 0;
      OrdersCubit.debugFetchOrders = () async {
        fetchCalls += 1;
        return [_order()];
      };

      await tester.pumpWidget(
        _app(OrderHistoryScreen(onBackPressed: () {})),
      );
      await _settle(tester);
      expect(fetchCalls, 1);

      await tester.pumpWidget(const SizedBox());
      await tester.pump();

      await _backgroundAndResume(tester);
      await _settle(tester);

      expect(
        fetchCalls,
        1,
        reason: 'a disposed screen must not keep refreshing history',
      );
      Supabase.instance.client.auth.stopAutoRefresh();
    });
  });

  group('R9 — status-only navigation cannot start a charge', () {
    testWidgets('an unresolved attempt opens the status screen with '
        'autoStart false', (tester) async {
      TestHarness.useDesignSize(tester);
      OrdersCubit.debugFetchOrders = () async => [_order()];
      final repository = _FakeRepository(
        PaymentSnapshot(
          orderId: _orderId,
          orderCode: 'ORD-7',
          orderStatus: 'PENDING',
          orderPaymentStatus: 'unpaid',
          latestAttemptStatus: 'unknown',
        ),
      );

      await tester.pumpWidget(
        _app(
          OrderHistoryScreen(
            paymentRepository: repository,
            onBackPressed: () {},
          ),
        ),
      );
      await _settle(tester);

      expect(find.text('PAY NOW'), findsOneWidget);

      await tester.tap(find.text('PAY NOW'));
      await _settle(tester);

      expect(repository.statusCalls, 1);
      expect(
        find.byType(PaymentScreen),
        findsNothing,
        reason: 'a quarantined attempt cannot reach method selection',
      );

      final pending = tester.widget<PaymentPendingScreen>(
        find.byType(PaymentPendingScreen),
      );
      expect(pending.args.orderId, _orderId);
      expect(pending.args.autoStart, isFalse);
      expect(pending.args.returnToPaymentSelection, isFalse);
      expect(orderCreations, 0);

      await tester.pumpWidget(const SizedBox());
    });
  });
}
