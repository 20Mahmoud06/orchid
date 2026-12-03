import 'dart:async';

import 'package:ORCHID/core/app_keys.dart';
import 'package:ORCHID/core/router/app_router.dart';
import 'package:ORCHID/core/router/app_routes.dart';
import 'package:ORCHID/features/checkout/cubit/checkout_cubit.dart';
import 'package:ORCHID/features/confirm/view/screens/confirm_screen.dart';
import 'package:ORCHID/features/my_wallet/view/screens/my_wallet_screen.dart';
import 'package:ORCHID/features/order/cubit/orders_cubit.dart';
import 'package:ORCHID/features/order/cubit/orders_state.dart';
import 'package:ORCHID/features/order/models/customer_order.dart';
import 'package:ORCHID/features/order/view/screens/order_history_screen.dart';
import 'package:ORCHID/features/payment/cubit/paymob_payment_cubit.dart';
import 'package:ORCHID/features/payment/cubit/paymob_payment_state.dart';
import 'package:ORCHID/features/payment/data/kashier_payment_repository.dart';
import 'package:ORCHID/features/payment/data/paymob_checkout_launcher.dart';
import 'package:ORCHID/features/payment/data/paymob_payment_repository.dart';
import 'package:ORCHID/features/payment/data/wallet_payment_tab.dart';
import 'package:ORCHID/features/payment/models/existing_order_payment_args.dart';
import 'package:ORCHID/features/payment/models/paymob_payment.dart';
import 'package:ORCHID/features/payment/view/screens/payment_pending_screen.dart';
import 'package:ORCHID/features/payment/view/screens/payment_screen.dart';
import 'package:ORCHID/features/payment/view/widgets/payment_pending/payment_pending_args.dart';
import 'package:flutter/material.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/test_harness.dart';

class _FakePaymentRepository extends PaymobPaymentRepository {
  _FakePaymentRepository({this.snapshot});

  PaymentSnapshot? snapshot;
  String? errorOnMethodChange;
  final List<({String orderId, String paymentMethod})> methodChanges = [];
  int createCheckoutCalls = 0;
  Completer<void>? methodChangeCompleter;

  @override
  Future<PaymentSnapshot> fetchStatus(String orderId) async {
    return snapshot ??
        const PaymentSnapshot(
          orderId: '00000000-0000-0000-0000-000000000001',
          orderCode: 'ORD-EXIST-1',
          orderStatus: 'PENDING',
          orderPaymentStatus: 'unpaid',
          latestAttemptStatus: null,
        );
  }

  @override
  Future<void> changeOrderPaymentMethod({
    required String orderId,
    required String paymentMethod,
  }) async {
    if (errorOnMethodChange != null) {
      throw PaymentException(errorOnMethodChange!);
    }
    methodChanges.add((orderId: orderId, paymentMethod: paymentMethod));
    await methodChangeCompleter?.future;
  }

  @override
  Future<PaymentCheckout> createCheckout(
    String orderId, {
    String? walletPhone,
  }) async {
    createCheckoutCalls++;
    return PaymentCheckout(
      attemptId: 'att-new',
      orderId: orderId,
      checkoutUrl: 'https://accept.paymob.com/unifiedcheckout/?t=1',
      amountCents: 25000,
      currency: 'EGP',
      reused: false,
    );
  }
}

class _RecordedWalletPaymentTab implements WalletPaymentTab {
  final navigatedUrls = <String>[];
  int closeCalls = 0;

  @override
  bool navigateTo(String checkoutUrl) {
    navigatedUrls.add(checkoutUrl);
    return true;
  }

  @override
  void close() => closeCalls++;
}

class _FakeKashierRepository extends KashierPaymentRepository {
  _FakeKashierRepository();

  int createCheckoutCalls = 0;

  @override
  Future<PaymentCheckout> createCheckout(String orderId) async {
    createCheckoutCalls++;
    return PaymentCheckout(
      attemptId: 'kash-att-1',
      orderId: orderId,
      checkoutUrl: 'https://checkout.kashier.io/?session=1',
      amountCents: 25000,
      currency: 'EGP',
      reused: false,
    );
  }
}

CustomerOrder _makeOrder({
  String id = '00000000-0000-0000-0000-000000000001',
  String orderCode = 'ORD-EXIST-1',
  String paymentMethod = 'card',
  String paymentStatus = 'failed',
}) {
  return CustomerOrder(
    id: id,
    orderCode: orderCode,
    status: 'PENDING',
    createdAt: DateTime(2026, 11, 26),
    total: 250,
    items: const [
      CustomerOrderItem(name: 'Rose Bouquet', quantity: 1, unitPrice: 210),
    ],
    paymentMethod: paymentMethod,
    paymentStatus: paymentStatus,
  );
}

void main() {
  setUp(() async {
    await TestHarness.boot();
  });

  tearDown(() {
    paymobCheckoutLauncherOverride = null;
    walletPaymentTabOpenerOverride = null;
    TestHarness.tearDown();
  });

  group('Order History -> Pay Now Routing', () {
    Future<List<RouteSettings>> pumpOrderHistoryAndTapPayNow(
      WidgetTester tester, {
      required CustomerOrder order,
      required PaymentSnapshot snapshot,
    }) async {
      final pushedRoutes = <RouteSettings>[];
      final repo = _FakePaymentRepository(snapshot: snapshot);

      await tester.pumpWidget(
        ScreenUtilInit(
          designSize: const Size(375, 812),
          minTextAdapt: true,
          splitScreenMode: true,
          builder: (_, _) => MaterialApp(
            scaffoldMessengerKey: scaffoldMessengerKey,
            onGenerateRoute: (settings) {
              pushedRoutes.add(settings);
              return MaterialPageRoute(
                settings: settings,
                builder: (_) => Scaffold(body: Text('ROUTE:${settings.name}')),
              );
            },
            home: OrderHistoryScreen(paymentRepository: repo),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      OrdersCubit.instance.seed(OrdersLoaded([order]));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      await tester.tap(find.text('PAY NOW'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      return pushedRoutes;
    }

    testWidgets(
      '1. existing unpaid order with no attempt opens payment method selection',
      (tester) async {
        final routes = await pumpOrderHistoryAndTapPayNow(
          tester,
          order: _makeOrder(paymentMethod: 'card', paymentStatus: 'unpaid'),
          snapshot: const PaymentSnapshot(
            orderId: '00000000-0000-0000-0000-000000000001',
            orderCode: 'ORD-EXIST-1',
            orderStatus: 'PENDING',
            orderPaymentStatus: 'unpaid',
            latestAttemptStatus: null,
          ),
        );

        expect(routes.last.name, AppRoutes.payment);
        final args = routes.last.arguments as ExistingOrderPaymentArgs;
        expect(args.orderId, '00000000-0000-0000-0000-000000000001');
        expect(args.orderCode, 'ORD-EXIST-1');
        expect(args.totalAmount, 250);
      },
    );

    testWidgets(
      '2. existing order with terminal failed Card attempt opens method selection',
      (tester) async {
        final routes = await pumpOrderHistoryAndTapPayNow(
          tester,
          order: _makeOrder(paymentMethod: 'card', paymentStatus: 'failed'),
          snapshot: const PaymentSnapshot(
            orderId: '00000000-0000-0000-0000-000000000001',
            orderCode: 'ORD-EXIST-1',
            orderStatus: 'PENDING',
            orderPaymentStatus: 'failed',
            latestAttemptStatus: 'failed',
            latestAttemptProvider: 'paymob',
          ),
        );

        expect(routes.last.name, AppRoutes.payment);
        expect(routes.last.arguments, isA<ExistingOrderPaymentArgs>());
      },
    );

    testWidgets(
      '3. existing order with terminal failed Wallet attempt opens method selection',
      (tester) async {
        final routes = await pumpOrderHistoryAndTapPayNow(
          tester,
          order: _makeOrder(paymentMethod: 'wallet', paymentStatus: 'failed'),
          snapshot: const PaymentSnapshot(
            orderId: '00000000-0000-0000-0000-000000000001',
            orderCode: 'ORD-EXIST-1',
            orderStatus: 'PENDING',
            orderPaymentStatus: 'failed',
            latestAttemptStatus: 'failed',
            latestAttemptProvider: 'kashier',
          ),
        );

        expect(routes.last.name, AppRoutes.payment);
        expect(routes.last.arguments, isA<ExistingOrderPaymentArgs>());
      },
    );

    testWidgets(
      '7. active pending attempt resumes PaymentPending safely without method selection',
      (tester) async {
        final routes = await pumpOrderHistoryAndTapPayNow(
          tester,
          order: _makeOrder(paymentMethod: 'wallet', paymentStatus: 'pending'),
          snapshot: const PaymentSnapshot(
            orderId: '00000000-0000-0000-0000-000000000001',
            orderCode: 'ORD-EXIST-1',
            orderStatus: 'PENDING',
            orderPaymentStatus: 'pending',
            latestAttemptStatus: 'pending',
            latestAttemptProvider: 'kashier',
          ),
        );

        expect(routes.last.name, AppRoutes.paymentPending);
        final args = routes.last.arguments as PaymentPendingArgs;
        expect(args.autoStart, isFalse);
      },
    );

    testWidgets(
      '8. unknown/quarantined/needs-review attempt blocks method switching',
      (tester) async {
        final routes = await pumpOrderHistoryAndTapPayNow(
          tester,
          order: _makeOrder(paymentMethod: 'card', paymentStatus: 'pending'),
          snapshot: const PaymentSnapshot(
            orderId: '00000000-0000-0000-0000-000000000001',
            orderCode: 'ORD-EXIST-1',
            orderStatus: 'PENDING',
            orderPaymentStatus: 'pending',
            latestAttemptStatus: 'unknown',
            hasQuarantinedAttempt: true,
          ),
        );

        expect(routes.last.name, AppRoutes.paymentPending);
        final args = routes.last.arguments as PaymentPendingArgs;
        expect(args.autoStart, isFalse);
      },
    );

    testWidgets(
      '9a. paid order routes to PaymentPending for confirmation/recovery, not method selection',
      (tester) async {
        final routes = await pumpOrderHistoryAndTapPayNow(
          tester,
          order: _makeOrder(paymentMethod: 'card', paymentStatus: 'unpaid'),
          snapshot: const PaymentSnapshot(
            orderId: '00000000-0000-0000-0000-000000000001',
            orderCode: 'ORD-EXIST-1',
            orderStatus: 'PROCESSING',
            orderPaymentStatus: 'paid',
            latestAttemptStatus: 'succeeded',
          ),
        );

        expect(routes.last.name, AppRoutes.paymentPending);
        final args = routes.last.arguments as PaymentPendingArgs;
        expect(args.autoStart, isFalse);
      },
    );
  });

  group('Existing-Order Payment Method Switching', () {
    testWidgets(
      '4. switching Card -> Wallet calls RPC with wallet and launches pending flow with existing orderId',
      (tester) async {
        final repo = _FakePaymentRepository();
        final pushedRoutes = <RouteSettings>[];
        const existing = ExistingOrderPaymentArgs(
          orderId: '00000000-0000-0000-0000-000000000001',
          orderCode: 'ORD-SWITCH-W',
          initialMethod: 'card',
          totalAmount: 250,
        );

        await tester.pumpWidget(
          ScreenUtilInit(
            designSize: const Size(375, 812),
            minTextAdapt: true,
            splitScreenMode: true,
            builder: (_, _) => MaterialApp(
              scaffoldMessengerKey: scaffoldMessengerKey,
              onGenerateRoute: (settings) {
                pushedRoutes.add(settings);
                if (settings.name == AppRoutes.myWallet) {
                  return MaterialPageRoute(
                    settings: settings,
                    builder: (_) => MyWalletScreen(
                      existingOrder:
                          settings.arguments as ExistingOrderPaymentArgs?,
                      paymentRepository: repo,
                    ),
                  );
                }
                return MaterialPageRoute(
                  settings: settings,
                  builder: (_) =>
                      Scaffold(body: Text('ROUTE:${settings.name}')),
                );
              },
              home: PaymentScreen(
                existingOrder: existing,
                paymentRepository: repo,
                ownerIsActive: () => true,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Select Mobile Wallet and confirm
        await tester.ensureVisible(find.text('wallet'));
        await tester.tap(find.text('wallet'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('CONFIRM'));
        await tester.pumpAndSettle();

        expect(find.byType(MyWalletScreen), findsOneWidget);

        // Enter Egyptian phone number and confirm wallet dialog
        await tester.enterText(find.byType(TextField).first, '01012345678');
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.text('PAY WITH WALLET'));
        await tester.tap(find.text('PAY WITH WALLET'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('CONFIRM').last);
        await tester.pumpAndSettle();

        expect(repo.methodChanges, hasLength(1));
        expect(repo.methodChanges.single.orderId, existing.orderId);
        expect(repo.methodChanges.single.paymentMethod, 'wallet');
        expect(pushedRoutes.last.name, AppRoutes.paymentPending);
        final pendingArgs = pushedRoutes.last.arguments as PaymentPendingArgs;
        expect(pendingArgs.orderId, existing.orderId);
        expect(pendingArgs.orderCode, 'ORD-SWITCH-W');
        expect(pendingArgs.paymentMethod, 'wallet');
        expect(pendingArgs.autoStart, isTrue);
      },
    );

    testWidgets(
      '5. switching Wallet -> Card calls RPC with card and launches pending flow without submitOrder',
      (tester) async {
        final repo = _FakePaymentRepository();
        final pushedRoutes = <RouteSettings>[];
        const existing = ExistingOrderPaymentArgs(
          orderId: '00000000-0000-0000-0000-000000000002',
          orderCode: 'ORD-SWITCH-C',
          initialMethod: 'wallet',
          totalAmount: 300,
        );

        await tester.pumpWidget(
          ScreenUtilInit(
            designSize: const Size(375, 812),
            minTextAdapt: true,
            splitScreenMode: true,
            builder: (_, _) => MaterialApp(
              scaffoldMessengerKey: scaffoldMessengerKey,
              onGenerateRoute: (settings) {
                pushedRoutes.add(settings);
                return MaterialPageRoute(
                  settings: settings,
                  builder: (_) =>
                      Scaffold(body: Text('ROUTE:${settings.name}')),
                );
              },
              home: PaymentScreen(
                existingOrder: existing,
                paymentRepository: repo,
                ownerIsActive: () => true,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text(r'credit \ debit card'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('CONFIRM'));
        await tester.pumpAndSettle();

        expect(repo.methodChanges, hasLength(1));
        expect(repo.methodChanges.single.orderId, existing.orderId);
        expect(repo.methodChanges.single.paymentMethod, 'card');
        expect(pushedRoutes.last.name, AppRoutes.paymentPending);
        final pendingArgs = pushedRoutes.last.arguments as PaymentPendingArgs;
        expect(pendingArgs.orderId, existing.orderId);
        expect(pendingArgs.orderCode, 'ORD-SWITCH-C');
        expect(pendingArgs.paymentMethod, 'card');
        expect(pendingArgs.autoStart, isTrue);
      },
    );

    testWidgets(
      '6 & 10 & 12. selecting COD for eligible existing order switches via RPC, never invokes submitOrder, and passes original orderCode to ConfirmScreen',
      (tester) async {
        final repo = _FakePaymentRepository();
        const existing = ExistingOrderPaymentArgs(
          orderId: '00000000-0000-0000-0000-000000000003',
          orderCode: 'ORD-COD-ORIG',
          initialMethod: 'card',
          totalAmount: 190,
        );
        // Clear any stale CheckoutCubit state to prove ConfirmScreen uses existing.orderCode
        CheckoutCubit.instance.restoreConfirmedOrder(
          orderId: '',
          orderCode: '',
        );

        await tester.pumpWidget(
          ScreenUtilInit(
            designSize: const Size(375, 812),
            minTextAdapt: true,
            splitScreenMode: true,
            builder: (_, _) => MaterialApp(
              scaffoldMessengerKey: scaffoldMessengerKey,
              onGenerateRoute: AppRouter.generateRoute,
              home: PaymentScreen(
                existingOrder: existing,
                paymentRepository: repo,
                ownerIsActive: () => true,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('cash'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('CONFIRM'));
        await tester.pumpAndSettle();

        // Confirm COD dialog
        await tester.tap(find.text('CONFIRM').last);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 2600));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        expect(repo.methodChanges, hasLength(1));
        expect(repo.methodChanges.single.orderId, existing.orderId);
        expect(repo.methodChanges.single.paymentMethod, 'cash');
        expect(find.byType(ConfirmScreen), findsOneWidget);
        expect(find.text('#ORD-COD-ORIG'), findsOneWidget);
      },
    );

    testWidgets(
      '9b. paid/blocked RPC error in PaymentScreen prevents navigation',
      (tester) async {
        final repo = _FakePaymentRepository()
          ..errorOnMethodChange =
              'order payment status does not permit switching methods';
        final pushedRoutes = <RouteSettings>[];
        const existing = ExistingOrderPaymentArgs(
          orderId: '00000000-0000-0000-0000-000000000004',
          orderCode: 'ORD-PAID-4',
          initialMethod: 'card',
        );

        await tester.pumpWidget(
          ScreenUtilInit(
            designSize: const Size(375, 812),
            minTextAdapt: true,
            splitScreenMode: true,
            builder: (_, _) => MaterialApp(
              scaffoldMessengerKey: scaffoldMessengerKey,
              onGenerateRoute: (settings) {
                pushedRoutes.add(settings);
                return MaterialPageRoute(
                  settings: settings,
                  builder: (_) => const Scaffold(body: Text('OTHER')),
                );
              },
              home: PaymentScreen(
                existingOrder: existing,
                paymentRepository: repo,
                ownerIsActive: () => true,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text(r'credit \ debit card'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('CONFIRM'));
        await tester.pumpAndSettle();

        expect(pushedRoutes, isEmpty);
        expect(find.byType(PaymentScreen), findsOneWidget);
      },
    );

    testWidgets(
      '11. PaymentPendingScreen without autoStart=true does not auto-start an old provider on isUnknown or isTerminalUnpaid',
      (tester) async {
        final repo = _FakePaymentRepository(
          snapshot: const PaymentSnapshot(
            orderId: '00000000-0000-0000-0000-000000000005',
            orderCode: 'ORD-NO-AUTO',
            orderStatus: 'PENDING',
            orderPaymentStatus: 'failed',
            latestAttemptStatus: 'failed',
          ),
        );
        final cubit = PaymobPaymentCubit(repository: repo);

        await tester.pumpWidget(
          ScreenUtilInit(
            designSize: const Size(375, 812),
            minTextAdapt: true,
            splitScreenMode: true,
            builder: (_, _) => MaterialApp(
              home: PaymentPendingScreen(
                args: const PaymentPendingArgs(
                  orderId: '00000000-0000-0000-0000-000000000005',
                  orderCode: 'ORD-NO-AUTO',
                  paymentMethod: 'card',
                  autoStart: false,
                ),
                cubit: cubit,
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        expect(repo.createCheckoutCalls, 0);
      },
    );

    testWidgets(
      'AppRouter passes ExistingOrderPaymentArgs to PaymentScreen and MyWalletScreen',
      (tester) async {
        await tester.pumpWidget(
          const MaterialApp(home: Scaffold(body: Text('ANCHOR'))),
        );
        final context = tester.element(find.text('ANCHOR'));
        const args = ExistingOrderPaymentArgs(
          orderId: 'order-x',
          orderCode: 'CODE-X',
          initialMethod: 'wallet',
          totalAmount: 120,
        );

        final paymentRoute =
            AppRouter.generateRoute(
                  const RouteSettings(name: AppRoutes.payment, arguments: args),
                )
                as MaterialPageRoute;
        final paymentScreen = paymentRoute.builder(context) as PaymentScreen;
        expect(paymentScreen.existingOrder?.orderId, 'order-x');

        final walletRoute =
            AppRouter.generateRoute(
                  const RouteSettings(
                    name: AppRoutes.myWallet,
                    arguments: args,
                  ),
                )
                as MaterialPageRoute;
        final walletScreen = walletRoute.builder(context) as MyWalletScreen;
        expect(walletScreen.existingOrder?.orderId, 'order-x');
      },
    );

    testWidgets(
      'unpaid order with failed/expired Card attempt opens PaymentScreen (not PaymentPending)',
      (tester) async {
        final routes = await () async {
          final pushedRoutes = <RouteSettings>[];
          final repo = _FakePaymentRepository(
            snapshot: const PaymentSnapshot(
              orderId: '00000000-0000-0000-0000-000000000006',
              orderCode: 'ORD-UNPAID-FAIL',
              orderStatus: 'PENDING',
              orderPaymentStatus: 'unpaid',
              latestAttemptStatus: 'expired',
              latestAttemptProvider: 'paymob',
            ),
          );
          final order = _makeOrder(
            id: '00000000-0000-0000-0000-000000000006',
            orderCode: 'ORD-UNPAID-FAIL',
            paymentMethod: 'card',
            paymentStatus: 'unpaid',
          );

          await tester.pumpWidget(
            ScreenUtilInit(
              designSize: const Size(375, 812),
              minTextAdapt: true,
              splitScreenMode: true,
              builder: (_, _) => MaterialApp(
                scaffoldMessengerKey: scaffoldMessengerKey,
                onGenerateRoute: (settings) {
                  pushedRoutes.add(settings);
                  return MaterialPageRoute(
                    settings: settings,
                    builder: (_) =>
                        Scaffold(body: Text('ROUTE:${settings.name}')),
                  );
                },
                home: OrderHistoryScreen(paymentRepository: repo),
              ),
            ),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 50));
          OrdersCubit.instance.seed(OrdersLoaded([order]));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 50));

          await tester.tap(find.text('PAY NOW'));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 300));
          return pushedRoutes;
        }();

        expect(routes.last.name, AppRoutes.payment);
        expect(routes.last.arguments, isA<ExistingOrderPaymentArgs>());
      },
    );

    testWidgets(
      'terminal failed Paymob Card attempt switched to Wallet routes through Kashier, never Paymob',
      (tester) async {
        final paymobRepo = _FakePaymentRepository(
          snapshot: const PaymentSnapshot(
            orderId: '00000000-0000-0000-0000-000000000007',
            orderCode: 'ORD-SW-KASH',
            orderStatus: 'PENDING',
            orderPaymentStatus: 'failed',
            latestAttemptStatus: 'failed',
            latestAttemptProvider: 'paymob',
          ),
        );
        final kashierRepo = _FakeKashierRepository();
        final cubit = PaymobPaymentCubit(
          repository: paymobRepo,
          kashierRepository: kashierRepo,
        );

        await cubit.refresh('00000000-0000-0000-0000-000000000007');
        final checkout = await cubit.start(
          '00000000-0000-0000-0000-000000000007',
          paymentMethod: 'wallet',
          walletPhone: '01012345678',
        );

        expect(checkout, isNotNull);
        expect(checkout!.checkoutUrl, contains('kashier.io'));
        expect(kashierRepo.createCheckoutCalls, 1);
        expect(paymobRepo.createCheckoutCalls, 0);
        expect(cubit.state.phase, PaymobPaymentPhase.awaiting);
      },
    );

    testWidgets(
      'unresolved unknown Paymob attempt still blocks switching to Kashier Wallet with needsReview',
      (tester) async {
        final paymobRepo = _FakePaymentRepository(
          snapshot: const PaymentSnapshot(
            orderId: '00000000-0000-0000-0000-000000000008',
            orderCode: 'ORD-UNK-PAYMOB',
            orderStatus: 'PENDING',
            orderPaymentStatus: 'pending',
            latestAttemptStatus: 'unknown',
            latestAttemptProvider: 'paymob',
            hasQuarantinedAttempt: true,
          ),
        );
        final kashierRepo = _FakeKashierRepository();
        final cubit = PaymobPaymentCubit(
          repository: paymobRepo,
          kashierRepository: kashierRepo,
        );

        await cubit.refresh('00000000-0000-0000-0000-000000000008');
        final checkout = await cubit.start(
          '00000000-0000-0000-0000-000000000008',
          paymentMethod: 'wallet',
          walletPhone: '01012345678',
        );

        expect(checkout, isNull);
        expect(kashierRepo.createCheckoutCalls, 0);
        expect(paymobRepo.createCheckoutCalls, 0);
        expect(cubit.state.phase, PaymobPaymentPhase.needsReview);
      },
    );

    testWidgets(
      'Back from PaymentPending in existing-order Card flow returns to PaymentScreen, not Home',
      (tester) async {
        paymobCheckoutLauncherOverride = (_) async => true;
        final repo = _FakePaymentRepository(
          snapshot: const PaymentSnapshot(
            orderId: '00000000-0000-0000-0000-000000000009',
            orderCode: 'ORD-BACK-CARD',
            orderStatus: 'PENDING',
            orderPaymentStatus: 'failed',
            latestAttemptStatus: 'failed',
          ),
        );
        const existing = ExistingOrderPaymentArgs(
          orderId: '00000000-0000-0000-0000-000000000009',
          orderCode: 'ORD-BACK-CARD',
          initialMethod: 'card',
          totalAmount: 250,
        );

        await tester.pumpWidget(
          ScreenUtilInit(
            designSize: const Size(375, 812),
            minTextAdapt: true,
            splitScreenMode: true,
            builder: (_, _) => MaterialApp(
              scaffoldMessengerKey: scaffoldMessengerKey,
              onGenerateRoute: (settings) {
                if (settings.name == AppRoutes.paymentPending) {
                  return MaterialPageRoute(
                    settings: settings,
                    builder: (_) => PaymentPendingScreen(
                      args: settings.arguments as PaymentPendingArgs,
                      cubit: PaymobPaymentCubit(repository: repo),
                      ownerIsActive: () => true,
                    ),
                  );
                }
                return MaterialPageRoute(
                  settings: settings,
                  builder: (_) =>
                      Scaffold(body: Text('OTHER:${settings.name}')),
                );
              },
              home: PaymentScreen(
                existingOrder: existing,
                paymentRepository: repo,
                ownerIsActive: () => true,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text(r'credit \ debit card'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('CONFIRM'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        expect(find.byType(PaymentPendingScreen), findsOneWidget);

        // Tap Back button on PaymentPendingScreen
        await tester.tap(find.byType(IconButton).first);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        expect(find.byType(PaymentScreen), findsOneWidget);
        expect(find.text('OTHER:/main-nav'), findsNothing);
      },
    );
  });

  testWidgets(
    'Wallet confirmation opens one tab synchronously and transfers it to pending flow',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1280, 900);
      addTearDown(() {
        tester.view.resetDevicePixelRatio();
        tester.view.resetPhysicalSize();
      });
      final methodChange = Completer<void>();
      final repository = _FakePaymentRepository()
        ..methodChangeCompleter = methodChange;
      final tab = _RecordedWalletPaymentTab();
      var openerCalls = 0;
      walletPaymentTabOpenerOverride = () {
        openerCalls++;
        return tab;
      };
      final pushedRoutes = <RouteSettings>[];

      await tester.pumpWidget(
        ScreenUtilInit(
          designSize: const Size(375, 812),
          minTextAdapt: true,
          splitScreenMode: true,
          builder: (_, _) => MaterialApp(
            onGenerateRoute: (settings) {
              pushedRoutes.add(settings);
              return MaterialPageRoute<void>(
                settings: settings,
                builder: (_) => const Scaffold(body: Text('Pending route')),
              );
            },
            home: MyWalletScreen(
              existingOrder: const ExistingOrderPaymentArgs(
                orderId: '00000000-0000-0000-0000-000000000001',
                orderCode: 'ORD-EXIST-1',
                totalAmount: 250,
              ),
              paymentRepository: repository,
            ),
          ),
        ),
      );
      await tester.pump();

      await tester.enterText(find.byType(TextField), '01012345678');
      await tester.ensureVisible(find.text('PAY WITH WALLET'));
      await tester.pump();
      await tester.tap(find.text('PAY WITH WALLET'));
      await tester.pump();
      expect(find.text('CONFIRM'), findsOneWidget);

      await tester.tap(find.text('CONFIRM'));
      // The repository is still blocked here; the popup handle was acquired
      // synchronously in the actual confirmation button callback.
      expect(openerCalls, 1);
      expect(repository.methodChanges.single.paymentMethod, 'wallet');
      expect(pushedRoutes, isEmpty, reason: 'operation remains controlled');

      methodChange.complete();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(pushedRoutes.single.name, AppRoutes.paymentPending);
      final args = pushedRoutes.single.arguments as PaymentPendingArgs;
      expect(identical(args.walletPaymentTab, tab), isTrue);
      expect(openerCalls, 1, reason: 'the pending route must not open a tab');

      await tester.pumpWidget(const SizedBox.shrink());
      tab.close();
    },
  );
}
