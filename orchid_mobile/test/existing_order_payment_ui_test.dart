import 'package:ORCHID/core/app_keys.dart';
import 'package:ORCHID/core/router/app_router.dart';
import 'package:ORCHID/features/checkout/cubit/checkout_cubit.dart';
import 'package:ORCHID/features/checkout/cubit/checkout_state.dart';
import 'package:ORCHID/features/confirm/view/screens/confirm_screen.dart';
import 'package:ORCHID/features/my_wallet/view/screens/my_wallet_screen.dart';
import 'package:ORCHID/features/order/cubit/orders_cubit.dart';
import 'package:ORCHID/features/order/models/customer_order.dart';
import 'package:ORCHID/features/payment/data/paymob_payment_repository.dart';
import 'package:ORCHID/features/payment/models/existing_order_payment_args.dart';
import 'package:ORCHID/features/payment/models/paymob_payment.dart';
import 'package:ORCHID/features/payment/view/screens/payment_pending_screen.dart';
import 'package:ORCHID/features/payment/view/screens/payment_screen.dart';
import 'package:ORCHID/shared/widgets/test_payment_guidance.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/test_harness.dart';

const _orderId = 'b2a657a7-53ba-44e2-a08b-df54c1f5d6f1';

const _cardArgs = ExistingOrderPaymentArgs(
  orderId: _orderId,
  orderCode: 'ORD-7',
  initialMethod: 'card',
  totalAmount: 250,
);

const _cashArgs = ExistingOrderPaymentArgs(
  orderId: _orderId,
  orderCode: 'ORD-7',
  initialMethod: 'cash',
  totalAmount: 250,
);

const _walletArgs = ExistingOrderPaymentArgs(
  orderId: _orderId,
  orderCode: 'ORD-7',
  initialMethod: 'wallet',
  // Deliberately stale: the backend says 250, the history row says 100.
  totalAmount: 100,
);

PaymentSnapshot _snapshot({int? orderTotal = 250, String? attemptStatus}) =>
    PaymentSnapshot(
      orderId: _orderId,
      orderCode: 'ORD-7',
      orderStatus: 'PENDING',
      orderPaymentStatus: 'unpaid',
      latestAttemptStatus: attemptStatus,
      orderTotal: orderTotal,
    );

/// Records the backend calls the screens make and never touches the network.
class _FakeRepository extends PaymobPaymentRepository {
  _FakeRepository({
    PaymentSnapshot? snapshot,
    this.failChange = false,
    this.failStatus = false,
  }) : _snapshotValue = snapshot;

  final PaymentSnapshot? _snapshotValue;
  final bool failChange;
  bool failStatus;

  int changeCalls = 0;
  int statusCalls = 0;
  String? lastOrderId;
  String? lastMethod;

  @override
  Future<void> changeOrderPaymentMethod({
    required String orderId,
    required String paymentMethod,
  }) async {
    changeCalls += 1;
    lastOrderId = orderId;
    lastMethod = paymentMethod;
    if (failChange) {
      throw const PaymentException('The order was changed on another device.');
    }
  }

  @override
  Future<PaymentSnapshot> fetchStatus(String orderId) async {
    statusCalls += 1;
    lastOrderId = orderId;
    if (failStatus) {
      throw const PaymentException('Could not check the payment status.');
    }
    return _snapshotValue ??
        PaymentSnapshot(
          orderId: orderId,
          orderCode: 'ORD-7',
          orderStatus: 'PENDING',
          orderPaymentStatus: 'unpaid',
          latestAttemptStatus: null,
        );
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
  for (var i = 0; i < 4; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  var orderCreations = 0;
  var historyFetches = 0;

  setUp(() async {
    await TestHarness.boot();
    orderCreations = 0;
    historyFetches = 0;
    OrdersCubit.debugFetchOrders = () async {
      historyFetches += 1;
      return const <CustomerOrder>[];
    };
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

  group('C3/C4 — existing-order Card', () {
    testWidgets('guidance spacing and confirmation follow selected method', (
      tester,
    ) async {
      final repository = _FakeRepository(snapshot: _snapshot());
      await tester.pumpWidget(
        _app(
          PaymentScreen(
            existingOrder: _cashArgs,
            paymentRepository: repository,
            ownerIsActive: () => true,
          ),
        ),
      );
      await tester.pump();
      expect(find.byType(TestPaymentGuidance), findsNothing);

      await tester.ensureVisible(find.text('credit \\ debit card'));
      await tester.tap(find.text('credit \\ debit card'));
      await tester.pump();
      expect(find.text('TEST CARD DETAILS'), findsOneWidget);
      expect(find.text('5123 4500 0000 0008'), findsOneWidget);
      expect(find.text('TEST WALLET NUMBER'), findsNothing);
      expect(
        tester
            .getSize(find.byKey(const ValueKey('payment-confirm-spacing')))
            .height,
        greaterThan(0),
      );
      expect(
        repository.changeCalls,
        0,
        reason: 'Selecting Card is not submission.',
      );
      expect(find.byType(PaymentPendingScreen), findsNothing);
      expect(find.byType(MyWalletScreen), findsNothing);

      await tester.ensureVisible(find.text('wallet'));
      await tester.tap(find.text('wallet'));
      await tester.pump();
      expect(find.text('TEST WALLET NUMBER'), findsOneWidget);
      expect(find.text('TEST CARD DETAILS'), findsNothing);
      expect(
        tester
            .getSize(find.byKey(const ValueKey('payment-confirm-spacing')))
            .height,
        greaterThan(0),
      );
      expect(
        repository.changeCalls,
        0,
        reason: 'Selecting Wallet is not submission.',
      );
      expect(find.byType(PaymentPendingScreen), findsNothing);
      expect(find.byType(MyWalletScreen), findsNothing);

      await tester.ensureVisible(find.text('credit \\ debit card'));
      await tester.tap(find.text('credit \\ debit card'));
      await tester.pump();
      await tester.tap(find.text('CONFIRM'));
      await _settle(tester);

      expect(repository.changeCalls, 1);
      expect(repository.lastMethod, 'card');
      expect(
        orderCreations,
        0,
        reason: 'existing-order Card does not create an order',
      );
      expect(find.byType(PaymentPendingScreen), findsOneWidget);
    });

    testWidgets('switches to card and opens the status screen with autoStart', (
      tester,
    ) async {
      TestHarness.useDesignSize(tester);
      final repository = _FakeRepository(snapshot: _snapshot());

      await tester.pumpWidget(
        _app(
          PaymentScreen(
            existingOrder: _cardArgs,
            paymentRepository: repository,
            ownerIsActive: () => true,
            onBackPressed: () {},
          ),
        ),
      );
      await tester.pump();

      await tester.tap(find.text('CONFIRM'));
      await _settle(tester);

      expect(repository.changeCalls, 1);
      expect(repository.lastOrderId, _orderId);
      expect(repository.lastMethod, 'card');
      expect(orderCreations, 0, reason: 'no new order is created');

      final pending = tester.widget<PaymentPendingScreen>(
        find.byType(PaymentPendingScreen),
      );
      expect(pending.args.orderId, _orderId);
      expect(pending.args.orderCode, 'ORD-7');
      expect(pending.args.paymentMethod, 'card');
      expect(pending.args.autoStart, isTrue);
      expect(pending.args.returnToPaymentSelection, isTrue);

      // The persisted method is refreshed in history after a successful switch.
      expect(historyFetches, greaterThanOrEqualTo(1));

      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('an RPC failure is surfaced and never opens a gateway', (
      tester,
    ) async {
      TestHarness.useDesignSize(tester);
      final repository = _FakeRepository(failChange: true);

      await tester.pumpWidget(
        _app(
          PaymentScreen(
            existingOrder: _cardArgs,
            paymentRepository: repository,
            ownerIsActive: () => true,
            onBackPressed: () {},
          ),
        ),
      );
      await tester.pump();

      await tester.tap(find.text('CONFIRM'));
      await _settle(tester);

      expect(repository.changeCalls, 1);
      expect(find.byType(PaymentPendingScreen), findsNothing);
      expect(find.textContaining('changed on another device'), findsOneWidget);
      expect(orderCreations, 0);
      expect(
        historyFetches,
        0,
        reason: 'a failed switch must not trigger a list refresh',
      );

      await tester.pumpWidget(const SizedBox());
    });
  });

  group('C3/C4 — existing-order Wallet', () {
    testWidgets('routes to the wallet screen with the order id', (
      tester,
    ) async {
      TestHarness.useDesignSize(tester);
      final repository = _FakeRepository(snapshot: _snapshot());

      await tester.pumpWidget(
        _app(
          PaymentScreen(
            existingOrder: _walletArgs,
            paymentRepository: repository,
            ownerIsActive: () => true,
            onBackPressed: () {},
          ),
        ),
      );
      await tester.pump();

      await tester.tap(find.text('CONFIRM'));
      await _settle(tester);

      final wallet = tester.widget<MyWalletScreen>(find.byType(MyWalletScreen));
      expect(wallet.existingOrder?.orderId, _orderId);
      expect(
        repository.changeCalls,
        0,
        reason: 'the switch happens on confirm',
      );
      expect(orderCreations, 0);

      await tester.pumpWidget(const SizedBox());
    });

    testWidgets(
      'shows the freshly read total, never the stale history amount',
      (tester) async {
        TestHarness.useDesignSize(tester);
        final repository = _FakeRepository(
          snapshot: _snapshot(orderTotal: 250),
        );

        await tester.pumpWidget(
          _app(
            MyWalletScreen(
              existingOrder: _walletArgs,
              paymentRepository: repository,
              onBackPressed: () {},
            ),
          ),
        );
        await _settle(tester);

        expect(repository.statusCalls, 1);
        expect(find.text('EGP 250.00'), findsOneWidget);
        expect(
          find.text('EGP 100.00'),
          findsNothing,
          reason: 'the stale history row amount is not presented as current',
        );

        await tester.pumpWidget(const SizedBox());
      },
    );

    testWidgets(
      'switches to wallet and opens the status screen with autoStart',
      (tester) async {
        TestHarness.useDesignSize(tester);
        final repository = _FakeRepository(
          snapshot: _snapshot(orderTotal: 250),
        );

        await tester.pumpWidget(
          _app(
            MyWalletScreen(
              existingOrder: _walletArgs,
              paymentRepository: repository,
              onBackPressed: () {},
            ),
          ),
        );
        await _settle(tester);

        await tester.enterText(find.byType(TextField), '01012345678');
        await tester.pump();
        await tester.ensureVisible(find.text('PAY WITH WALLET'));
        await tester.pump();
        await tester.tap(find.text('PAY WITH WALLET'));
        await tester.pump();

        expect(
          find.text('EGP 250.00'),
          findsNWidgets(2),
          reason: 'screen and confirmation dialog both show the fresh total',
        );

        await tester.tap(find.text('CONFIRM').last);
        await _settle(tester);

        expect(repository.changeCalls, 1);
        expect(repository.lastMethod, 'wallet');
        expect(orderCreations, 0);

        final pending = tester.widget<PaymentPendingScreen>(
          find.byType(PaymentPendingScreen),
        );
        expect(pending.args.orderId, _orderId);
        expect(pending.args.paymentMethod, 'wallet');
        expect(pending.args.autoStart, isTrue);
        expect(pending.args.returnToPaymentSelection, isTrue);
        expect(historyFetches, greaterThanOrEqualTo(1));

        await tester.pumpWidget(const SizedBox());
      },
    );

    testWidgets(
      'a failed wallet switch stays put and does not refresh history',
      (tester) async {
        TestHarness.useDesignSize(tester);
        final repository = _FakeRepository(
          snapshot: _snapshot(orderTotal: 250),
          failChange: true,
        );

        await tester.pumpWidget(
          _app(
            MyWalletScreen(
              existingOrder: _walletArgs,
              paymentRepository: repository,
              onBackPressed: () {},
            ),
          ),
        );
        await _settle(tester);

        await tester.enterText(find.byType(TextField), '01012345678');
        await tester.pump();
        await tester.ensureVisible(find.text('PAY WITH WALLET'));
        await tester.pump();
        await tester.tap(find.text('PAY WITH WALLET'));
        await tester.pump();
        await tester.tap(find.text('CONFIRM').last);
        await _settle(tester);

        expect(repository.changeCalls, 1);
        expect(find.byType(PaymentPendingScreen), findsNothing);
        expect(
          find.textContaining('changed on another device'),
          findsOneWidget,
        );
        expect(historyFetches, 0);

        await tester.pumpWidget(const SizedBox());
      },
    );

    testWidgets('a failed total refresh is flagged instead of silently reusing '
        'the stale amount', (tester) async {
      TestHarness.useDesignSize(tester);
      final repository = _FakeRepository(
        snapshot: _snapshot(orderTotal: 250),
        failStatus: true,
      );

      await tester.pumpWidget(
        _app(
          MyWalletScreen(
            existingOrder: _walletArgs,
            paymentRepository: repository,
            onBackPressed: () {},
          ),
        ),
      );
      await _settle(tester);

      expect(repository.statusCalls, 1);
      expect(find.text('RETRY'), findsOneWidget);
      expect(
        find.textContaining('Could not refresh the current order total'),
        findsOneWidget,
      );
      expect(find.text('EGP —'), findsOneWidget);
      expect(find.text('EGP 100.00'), findsNothing);
      await tester.enterText(find.byType(TextField), '01012345678');
      await tester.pump();
      await tester.ensureVisible(find.text('PAY WITH WALLET'));
      await tester.tap(find.text('PAY WITH WALLET'));
      await tester.pump();
      expect(find.text('Confirm Vodafone Cash Payment'), findsNothing);
      expect(repository.changeCalls, 0);

      await tester.pumpWidget(const SizedBox());
    });

    testWidgets(
      'null route amount and failed fetch never show the checkout draft '
      'or allow confirmation',
      (tester) async {
        TestHarness.useDesignSize(tester);
        CheckoutCubit.instance.beginCheckout(CheckoutSource.cart);
        final repository = _FakeRepository(failStatus: true);
        await tester.pumpWidget(
          _app(
            MyWalletScreen(
              existingOrder: const ExistingOrderPaymentArgs(
                orderId: _orderId,
                orderCode: 'ORD-7',
                initialMethod: 'wallet',
              ),
              paymentRepository: repository,
              onBackPressed: () {},
            ),
          ),
        );
        await _settle(tester);
        expect(find.text('EGP —'), findsOneWidget);
        expect(find.textContaining('EGP 40'), findsNothing);
        expect(
          find.textContaining('Could not refresh the current order total'),
          findsOneWidget,
        );
        await tester.enterText(find.byType(TextField), '01012345678');
        await tester.pump();
        await tester.ensureVisible(find.text('PAY WITH WALLET'));
        await tester.tap(find.text('PAY WITH WALLET'));
        await tester.pump();
        expect(find.text('Confirm Vodafone Cash Payment'), findsNothing);
        expect(repository.changeCalls, 0);
        await tester.pumpWidget(const SizedBox());
      },
    );

    testWidgets(
      'retry replaces stale route total and enables wallet confirmation',
      (tester) async {
        TestHarness.useDesignSize(tester);
        final repository = _FakeRepository(
          snapshot: _snapshot(orderTotal: 250),
          failStatus: true,
        );
        await tester.pumpWidget(
          _app(
            MyWalletScreen(
              existingOrder: _walletArgs,
              paymentRepository: repository,
              onBackPressed: () {},
            ),
          ),
        );
        await _settle(tester);
        expect(find.text('EGP —'), findsOneWidget);
        repository.failStatus = false;
        await tester.tap(find.text('RETRY'));
        await _settle(tester);
        expect(repository.statusCalls, 2);
        expect(find.text('EGP 250.00'), findsOneWidget);
        expect(find.text('EGP 100.00'), findsNothing);
        await tester.enterText(find.byType(TextField), '01012345678');
        await tester.pump();
        await tester.ensureVisible(find.text('PAY WITH WALLET'));
        await tester.tap(find.text('PAY WITH WALLET'));
        await tester.pump();
        expect(find.text('EGP 250.00'), findsNWidgets(2));
        await tester.pumpWidget(const SizedBox());
      },
    );
  });

  group('C3/C4 — existing-order Cash', () {
    testWidgets('persists cash, confirms the order and opens no gateway', (
      tester,
    ) async {
      TestHarness.useDesignSize(tester);
      final repository = _FakeRepository(snapshot: _snapshot());

      await tester.pumpWidget(
        _app(
          PaymentScreen(
            existingOrder: const ExistingOrderPaymentArgs(
              orderId: _orderId,
              orderCode: 'ORD-7',
              initialMethod: 'cash',
              totalAmount: 250,
            ),
            paymentRepository: repository,
            ownerIsActive: () => true,
            onBackPressed: () {},
          ),
        ),
      );
      await tester.pump();

      await tester.tap(find.text('CONFIRM'));
      await tester.pump();
      expect(find.text('Confirm Cash Payment'), findsOneWidget);

      await tester.tap(find.text('CONFIRM').last);
      await tester.pump();
      await tester.pump(const Duration(seconds: 3));
      await _settle(tester);

      expect(repository.changeCalls, 1);
      expect(repository.lastMethod, 'cash');
      expect(orderCreations, 0, reason: 'cash never creates another order');
      expect(find.byType(ConfirmScreen), findsOneWidget);
      expect(find.byType(PaymentPendingScreen), findsNothing);

      await tester.pumpWidget(const SizedBox());
    });
  });
}
