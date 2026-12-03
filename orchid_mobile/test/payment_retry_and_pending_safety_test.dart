import 'package:ORCHID/core/app_keys.dart';
import 'package:ORCHID/core/router/app_router.dart';
import 'package:ORCHID/features/checkout/cubit/checkout_cubit.dart';
import 'package:ORCHID/features/order/cubit/orders_cubit.dart';
import 'package:ORCHID/features/order/cubit/orders_state.dart';
import 'package:ORCHID/features/order/models/customer_order.dart';
import 'package:ORCHID/features/order/view/screens/order_history_screen.dart';
import 'package:ORCHID/features/payment/cubit/paymob_payment_cubit.dart';
import 'package:ORCHID/features/payment/data/kashier_payment_repository.dart';
import 'package:ORCHID/features/payment/data/paymob_payment_repository.dart';
import 'package:ORCHID/features/payment/helpers/payment_result_helper.dart';
import 'package:ORCHID/features/payment/models/paymob_payment.dart';
import 'package:ORCHID/features/payment/view/screens/payment_pending_screen.dart';
import 'package:ORCHID/features/payment/view/screens/payment_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/test_harness.dart';

PaymentSnapshot _snapshot({
  String orderStatus = 'PENDING',
  String orderPaymentStatus = 'unpaid',
  String? attemptStatus,
  bool historicalUnresolved = false,
}) => PaymentSnapshot(
  orderId: 'b2a657a7-53ba-44e2-a08b-df54c1f5d6f1',
  orderCode: 'ORD-1',
  orderStatus: orderStatus,
  orderPaymentStatus: orderPaymentStatus,
  latestAttemptStatus: attemptStatus,
  hasHistoricalUnresolvedAttempt: historicalUnresolved,
);

PaymentCheckout _checkout(String orderId) => PaymentCheckout(
  attemptId: 'attempt-1',
  orderId: orderId,
  checkoutUrl: 'https://accept.paymob.com/unifiedcheckout/?publicKey=pk',
  amountCents: 10000,
  currency: 'EGP',
  reused: false,
);

class _FakePaymobRepository extends PaymobPaymentRepository {
  _FakePaymobRepository({required this.snapshot});

  final PaymentSnapshot snapshot;
  int createCalls = 0;
  int statusCalls = 0;
  String? lastOrderId;

  @override
  Future<PaymentCheckout> createCheckout(
    String orderId, {
    String? walletPhone,
  }) async {
    createCalls += 1;
    return _checkout(orderId);
  }

  @override
  Future<PaymentSnapshot> fetchStatus(String orderId) async {
    statusCalls += 1;
    lastOrderId = orderId;
    return snapshot;
  }
}

class _FakeKashierRepository extends KashierPaymentRepository {
  int createCalls = 0;

  @override
  Future<PaymentCheckout> createCheckout(String orderId) async {
    createCalls += 1;
    return _checkout(orderId);
  }
}

CustomerOrder _failedCardOrder() => CustomerOrder(
  id: 'b2a657a7-53ba-44e2-a08b-df54c1f5d6f1',
  orderCode: 'ORD-1',
  status: 'PENDING',
  createdAt: DateTime(2026),
  total: 100,
  items: const [],
  paymentMethod: 'card',
  paymentStatus: 'failed',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    await TestHarness.boot();
  });

  tearDown(() {
    OrdersCubit.instance.seed(const OrdersLoaded(<CustomerOrder>[]));
    TestHarness.tearDown();
  });

  group('C3 — backend-equivalent switch eligibility', () {
    test('an unpaid pending order with no attempt may switch', () {
      expect(_snapshot().canSwitchPaymentMethod, isTrue);
    });

    test('a failed attempt leaves the order switchable (retry allowed)', () {
      expect(
        _snapshot(
          orderPaymentStatus: 'failed',
          attemptStatus: 'failed',
        ).canSwitchPaymentMethod,
        isTrue,
      );
      for (final status in ['expired', 'cancelled']) {
        expect(
          _snapshot(attemptStatus: status).canSwitchPaymentMethod,
          isTrue,
          reason: status,
        );
      }
    });

    test('active attempts block switching', () {
      for (final status in ['created', 'pending']) {
        expect(
          _snapshot(attemptStatus: status).canSwitchPaymentMethod,
          isFalse,
          reason: status,
        );
      }
    });

    test('unknown, disputed and succeeded attempts block switching', () {
      expect(
        _snapshot(attemptStatus: 'unknown').canSwitchPaymentMethod,
        isFalse,
      );
      expect(
        _snapshot(attemptStatus: 'disputed').canSwitchPaymentMethod,
        isFalse,
      );
      expect(
        _snapshot(attemptStatus: 'succeeded').canSwitchPaymentMethod,
        isFalse,
      );
      expect(
        _snapshot(historicalUnresolved: true).canSwitchPaymentMethod,
        isFalse,
      );
    });

    test('non-pending or settled orders cannot switch', () {
      expect(
        _snapshot(orderStatus: 'CANCELED').canSwitchPaymentMethod,
        isFalse,
      );
      expect(
        _snapshot(
          orderPaymentStatus: 'paid',
          attemptStatus: 'succeeded',
        ).canSwitchPaymentMethod,
        isFalse,
      );
      expect(
        _snapshot(orderPaymentStatus: 'pending').canSwitchPaymentMethod,
        isFalse,
      );
    });
  });

  group('C1/C2 — payment reference validation', () {
    test('accepts an order UUID and an order code', () {
      expect(
        PaymentResultHelper.isValidOrderReference(
          'b2a657a7-53ba-44e2-a08b-df54c1f5d6f1',
        ),
        isTrue,
      );
      expect(PaymentResultHelper.isValidOrderReference('ORD-20261203'), isTrue);
    });

    test('rejects empty, missing or unsafe references', () {
      expect(PaymentResultHelper.isValidOrderReference(null), isFalse);
      expect(PaymentResultHelper.isValidOrderReference('   '), isFalse);
      expect(
        PaymentResultHelper.isValidOrderReference('https://evil.example/x'),
        isFalse,
      );
      expect(PaymentResultHelper.isValidOrderReference("' or 1=1 --"), isFalse);
    });
  });

  group('C4 + isUnknown safety — payment status screen never starts a '
      'charge unless asked', () {
    Future<_FakePaymobRepository> pumpPending(
      WidgetTester tester, {
      required PaymentSnapshot snapshot,
      required bool autoStart,
    }) async {
      TestHarness.useDesignSize(tester);

      final repository = _FakePaymobRepository(snapshot: snapshot);
      final cubit = PaymobPaymentCubit(
        repository: repository,
        kashierRepository: _FakeKashierRepository(),
      );

      await tester.pumpWidget(
        ScreenUtilInit(
          designSize: const Size(375, 812),
          builder: (context, child) => MaterialApp(
            navigatorKey: navigatorKey,
            onGenerateRoute: AppRouter.generateRoute,
            home: child,
          ),
          child: PaymentPendingScreen(
            args: PaymentPendingArgs(
              orderId: 'b2a657a7-53ba-44e2-a08b-df54c1f5d6f1',
              orderCode: 'ORD-1',
              paymentMethod: 'card',
              autoStart: autoStart,
            ),
            cubit: cubit,
          ),
        ),
      );

      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      return repository;
    }

    testWidgets('an unknown state opened for status only creates no checkout', (
      tester,
    ) async {
      final repository = await pumpPending(
        tester,
        snapshot: _snapshot(),
        autoStart: false,
      );

      expect(repository.statusCalls, greaterThanOrEqualTo(1));
      expect(repository.createCalls, 0);

      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('an unknown state from an explicit start still opens a '
        'checkout', (tester) async {
      final repository = await pumpPending(
        tester,
        snapshot: _snapshot(),
        autoStart: true,
      );

      expect(repository.createCalls, 1);

      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('an unresolved in-flight attempt is never charged again', (
      tester,
    ) async {
      final repository = await pumpPending(
        tester,
        snapshot: _snapshot(attemptStatus: 'created'),
        autoStart: true,
      );

      expect(repository.createCalls, 0);

      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a quarantined outcome never starts another charge', (
      tester,
    ) async {
      final repository = await pumpPending(
        tester,
        snapshot: _snapshot(
          orderPaymentStatus: 'pending',
          attemptStatus: 'unknown',
        ),
        autoStart: true,
      );

      expect(repository.createCalls, 0);

      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a terminal unpaid order only starts when asked to', (
      tester,
    ) async {
      final blocked = await pumpPending(
        tester,
        snapshot: _snapshot(
          orderPaymentStatus: 'failed',
          attemptStatus: 'failed',
        ),
        autoStart: false,
      );
      expect(blocked.createCalls, 0);
      await tester.pumpWidget(const SizedBox());

      final started = await pumpPending(
        tester,
        snapshot: _snapshot(
          orderPaymentStatus: 'failed',
          attemptStatus: 'failed',
        ),
        autoStart: true,
      );
      expect(started.createCalls, 1);
      await tester.pumpWidget(const SizedBox());
    });
  });

  group('C4 — Pay Now on a failed order', () {
    test('a failed card or wallet order offers Pay Now', () {
      expect(_failedCardOrder().canResumePayment, isTrue);
      expect(
        CustomerOrder(
          id: 'o',
          orderCode: 'c',
          status: 'PENDING',
          createdAt: DateTime(2026),
          total: 1,
          items: const [],
          paymentMethod: 'wallet',
          paymentStatus: 'failed',
        ).canResumePayment,
        isTrue,
      );
    });

    test('failed cash or non-pending orders do not', () {
      expect(
        CustomerOrder(
          id: 'o',
          orderCode: 'c',
          status: 'PENDING',
          createdAt: DateTime(2026),
          total: 1,
          items: const [],
          paymentMethod: 'cash',
          paymentStatus: 'failed',
        ).canResumePayment,
        isFalse,
      );
      expect(
        CustomerOrder(
          id: 'o',
          orderCode: 'c',
          status: 'COMPLETED',
          createdAt: DateTime(2026),
          total: 1,
          items: const [],
          paymentMethod: 'card',
          paymentStatus: 'failed',
        ).canResumePayment,
        isFalse,
      );
    });

    testWidgets('Pay Now reads the authoritative state and opens method '
        'selection for a terminal failed attempt', (tester) async {
      TestHarness.useDesignSize(tester);

      final repository = _FakePaymobRepository(
        snapshot: _snapshot(
          orderPaymentStatus: 'failed',
          attemptStatus: 'failed',
        ),
      );

      await tester.pumpWidget(
        ScreenUtilInit(
          designSize: const Size(375, 812),
          builder: (context, child) => BlocProvider<CheckoutCubit>.value(
            value: CheckoutCubit.instance,
            child: MaterialApp(
              navigatorKey: navigatorKey,
              onGenerateRoute: AppRouter.generateRoute,
              home: OrderHistoryScreen(
                paymentRepository: repository,
                onBackPressed: () {},
              ),
            ),
          ),
        ),
      );
      // The screen's own refresh completes on the first frame (no session), so
      // seeding afterwards gives a deterministic list.
      await tester.pump();
      await tester.pump();

      OrdersCubit.instance.seed(OrdersLoaded([_failedCardOrder()]));
      await tester.pump();

      expect(find.text('PAY NOW'), findsOneWidget);

      await tester.tap(find.text('PAY NOW'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(repository.statusCalls, 1);
      expect(repository.lastOrderId, _failedCardOrder().id);
      expect(find.byType(PaymentScreen), findsOneWidget);

      await tester.pumpWidget(const SizedBox());
    });
  });
}
