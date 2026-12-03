import 'dart:async';

import 'package:ORCHID/core/app_keys.dart';
import 'package:ORCHID/core/router/app_router.dart';
import 'package:ORCHID/features/payment/cubit/paymob_payment_cubit.dart';
import 'package:ORCHID/features/payment/cubit/paymob_payment_state.dart';
import 'package:ORCHID/features/payment/data/kashier_payment_repository.dart';
import 'package:ORCHID/features/payment/data/paymob_payment_repository.dart';
import 'package:ORCHID/features/payment/models/paymob_payment.dart';
import 'package:ORCHID/features/payment/view/screens/payment_pending_screen.dart';
import 'package:ORCHID/features/payment/view/widgets/payment_pending/payment_pending_args.dart';
import 'package:ORCHID/features/order/cubit/orders_cubit.dart';
import 'package:ORCHID/features/order/cubit/orders_state.dart';
import 'package:flutter/material.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/test_harness.dart';

const _orderA = '11111111-1111-4111-8111-111111111111';
const _orderB = '22222222-2222-4222-8222-222222222222';

PaymentSnapshot _paid(String orderId) => PaymentSnapshot(
  orderId: orderId,
  orderCode: 'ORDER-${orderId.substring(0, 3)}',
  orderStatus: 'PENDING',
  orderPaymentStatus: 'paid',
  latestAttemptStatus: 'succeeded',
);

class _BlockingRepository extends PaymobPaymentRepository {
  final Completer<PaymentSnapshot> result = Completer<PaymentSnapshot>();
  int statusCalls = 0;

  @override
  Future<PaymentSnapshot> fetchStatus(String orderId) {
    statusCalls++;
    return result.future;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async => TestHarness.boot());
  tearDown(TestHarness.tearDown);

  test('a switched owner cannot receive an in-flight status result', () async {
    var ownerAActive = true;
    final repository = _BlockingRepository();
    final cubit = PaymobPaymentCubit(
      repository: repository,
      ownerId: 'A',
      scopedOrderId: _orderA,
      ownerActive: () => ownerAActive,
    );
    final pending = cubit.refresh(_orderA);
    expect(repository.statusCalls, 1);
    ownerAActive = false;
    repository.result.complete(_paid(_orderA));
    await pending;
    expect(cubit.state.snapshot, isNull);
    expect(cubit.state.phase, PaymobPaymentPhase.idle);
    await cubit.close();
  });

  test(
    'disposing one same-order payment consumer leaves the other active',
    () async {
      final first = PaymobPaymentCubit(
        ownerId: 'A',
        scopedOrderId: _orderA,
        ownerActive: () => true,
      );
      final second = PaymobPaymentCubit(
        ownerId: 'A',
        scopedOrderId: _orderA,
        ownerActive: () => true,
      );
      expect(first, isNot(same(second)));
      final secondUpdates = <PaymobPaymentState>[];
      final firstSubscription = first.stream.listen((_) {});
      final secondSubscription = second.stream.listen(secondUpdates.add);
      await firstSubscription.cancel();
      await first.close();
      second.attachExistingCheckout(
        const PaymentCheckout(
          attemptId: 'attempt-same-order',
          orderId: _orderA,
          checkoutUrl: 'https://pay.example/a',
          amountCents: 1000,
          currency: 'EGP',
          reused: true,
        ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(second.isClosed, isFalse);
      expect(secondUpdates.last.checkout?.orderId, _orderA);
      await secondSubscription.cancel();
      await second.close();
    },
  );

  testWidgets('pending screen cannot navigate or affect B after A switches', (
    tester,
  ) async {
    TestHarness.useDesignSize(tester);
    var ownerAActive = true;
    final repository = _BlockingRepository();
    final ownerACubit = PaymobPaymentCubit(
      repository: repository,
      kashierRepository: _NoopKashierRepository(),
      ownerId: 'A',
      scopedOrderId: _orderA,
      ownerActive: () => ownerAActive,
    );
    final ownerBCubit = PaymobPaymentCubit();
    OrdersCubit.instance.seed(const OrdersLoaded([]));
    ownerBCubit.attachExistingCheckout(
      const PaymentCheckout(
        attemptId: 'b-attempt',
        orderId: _orderB,
        checkoutUrl: 'https://pay.example/b',
        amountCents: 5000,
        currency: 'EGP',
        reused: true,
      ),
    );

    final ownerActive = ValueNotifier<bool>(true);
    Widget app() => ScreenUtilInit(
      designSize: const Size(375, 812),
      builder: (context, child) => MaterialApp(
        navigatorKey: navigatorKey,
        onGenerateRoute: AppRouter.generateRoute,
        home: child,
      ),
      child: ValueListenableBuilder<bool>(
        valueListenable: ownerActive,
        builder: (_, active, _) => PaymentPendingScreen(
          args: const PaymentPendingArgs(
            orderId: _orderA,
            orderCode: 'ORDER-A',
            paymentMethod: 'card',
            autoStart: false,
            ownerId: 'A',
          ),
          cubit: ownerACubit,
          ownerIsActive: () => active,
        ),
      ),
    );
    await tester.pumpWidget(app());
    await tester.pump();
    expect(repository.statusCalls, 1);
    ownerAActive = false;
    ownerActive.value = false;
    await tester.pump();
    expect(find.text('ORDER-A'), findsNothing);
    expect(
      find.text('Account changed. Sign in again to continue.'),
      findsOneWidget,
    );
    repository.result.complete(_paid(_orderA));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.byType(PaymentPendingScreen), findsOneWidget);
    expect(ownerBCubit.state.checkout?.orderId, _orderB);
    expect(ownerBCubit.state.phase, PaymobPaymentPhase.awaiting);
    expect(OrdersCubit.instance.state, isA<OrdersLoaded>());
    await tester.pumpWidget(const SizedBox());
    expect(ownerBCubit.state.checkout?.orderId, _orderB);
    expect(OrdersCubit.instance.state, isA<OrdersLoaded>());
    await ownerACubit.close();
    await ownerBCubit.close();
  });
}

class _NoopKashierRepository extends KashierPaymentRepository {}
