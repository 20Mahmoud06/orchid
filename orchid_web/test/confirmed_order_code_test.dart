import 'package:flutter/material.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ORCHID/core/router/app_router.dart';
import 'package:ORCHID/core/router/app_routes.dart';
import 'package:ORCHID/features/auth/view/screens/login_screen.dart';
import 'package:ORCHID/features/cart/view/screens/cart_screen.dart';
import 'package:ORCHID/features/checkout/cubit/checkout_cubit.dart';
import 'package:ORCHID/features/confirm/view/screens/confirm_screen.dart';
import 'package:ORCHID/features/order/models/customer_order.dart';
import 'package:ORCHID/features/order/view/screens/order_details_screen.dart';
import 'package:ORCHID/features/order/view/screens/order_history_screen.dart';
import 'package:ORCHID/features/payment/cubit/paymob_payment_cubit.dart';
import 'package:ORCHID/features/payment/data/paymob_checkout_launcher.dart';
import 'package:ORCHID/features/payment/data/paymob_payment_repository.dart';
import 'package:ORCHID/features/payment/models/paymob_payment.dart';
import 'package:ORCHID/features/payment/view/screens/payment_pending_screen.dart';
import 'package:ORCHID/features/payment/view/screens/web_payment_result_screen.dart';
import 'package:ORCHID/features/payment/view/widgets/payment_pending/payment_pending_args.dart';
import 'package:ORCHID/features/profile/view/screens/main_navigation_screen.dart';

import 'helpers/test_harness.dart';

class _FakePendingRepository extends PaymobPaymentRepository {
  _FakePendingRepository();

  PaymentSnapshot? statusToReturn;
  int createCheckoutCallCount = 0;
  int fetchStatusCallCount = 0;

  @override
  Future<PaymentCheckout> createCheckout(String orderId, {String? walletPhone}) async {
    createCheckoutCallCount++;
    return PaymentCheckout(
      attemptId: 'att-1',
      orderId: orderId,
      checkoutUrl: 'https://accept.paymob.com/unifiedcheckout/?test=1',
      amountCents: 10000,
      currency: 'EGP',
      reused: false,
    );
  }

  @override
  Future<PaymentSnapshot> fetchStatus(String orderId) async {
    fetchStatusCallCount++;
    return statusToReturn ??
        const PaymentSnapshot(
          orderStatus: 'PENDING',
          orderPaymentStatus: 'unpaid',
          latestAttemptStatus: null,
          orderCode: 'ORD-PENDING',
          amountCents: 10000,
          currency: 'EGP',
        );
  }
}

class _FakeResultRepository extends PaymobPaymentRepository {
  _FakeResultRepository(this.snapshot);

  final PaymentSnapshot snapshot;

  @override
  Future<PaymentSnapshot> fetchStatus(String orderId) async {
    return snapshot;
  }
}

void main() {
  setUp(() async {
    await TestHarness.boot();
  });

  tearDown(() {
    paymobCheckoutLauncherOverride = null;
    TestHarness.tearDown();
  });

  group('1. ConfirmScreen Order Code Display', () {
    testWidgets(
      'displays explicitly supplied orderCode even when CheckoutCubit.lastOrderCode is empty or stale',
      (tester) async {
        // Stale cubit state
        CheckoutCubit.instance.restoreConfirmedOrder(
          orderId: 'stale-id',
          orderCode: 'STALE-CODE',
        );

        await tester.pumpWidget(
          ScreenUtilInit(
            designSize: const Size(375, 812),
            minTextAdapt: true,
            splitScreenMode: true,
            builder: (context, child) => MaterialApp(
              home: const ConfirmScreen(orderCode: 'EXPLICIT-123'),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        // Must display the explicitly provided order code, not the stale cubit one
        expect(find.text('#EXPLICIT-123'), findsOneWidget);
        expect(find.text('#STALE-CODE'), findsNothing);
      },
    );

    testWidgets(
      'normalizes code with existing # without double hashing',
      (tester) async {
        await tester.pumpWidget(
          ScreenUtilInit(
            designSize: const Size(375, 812),
            minTextAdapt: true,
            splitScreenMode: true,
            builder: (context, child) => MaterialApp(
              home: const ConfirmScreen(orderCode: '#HASHED-456'),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        expect(find.text('#HASHED-456'), findsOneWidget);
        expect(find.text('##HASHED-456'), findsNothing);
      },
    );

    testWidgets(
      'falls back to CheckoutCubit.lastOrderCode when no explicit code is provided',
      (tester) async {
        CheckoutCubit.instance.restoreConfirmedOrder(
          orderId: 'cod-order-id',
          orderCode: 'COD-789',
        );

        await tester.pumpWidget(
          ScreenUtilInit(
            designSize: const Size(375, 812),
            minTextAdapt: true,
            splitScreenMode: true,
            builder: (context, child) => MaterialApp(
              home: const ConfirmScreen(),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        expect(find.text('#COD-789'), findsOneWidget);
      },
    );

    testWidgets(
      'displays fallback — when both explicit orderCode and CheckoutCubit.lastOrderCode are absent',
      (tester) async {
        CheckoutCubit.instance.restoreConfirmedOrder(
          orderId: '',
          orderCode: '',
        );

        await tester.pumpWidget(
          ScreenUtilInit(
            designSize: const Size(375, 812),
            minTextAdapt: true,
            splitScreenMode: true,
            builder: (context, child) => MaterialApp(
              home: const ConfirmScreen(),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        expect(find.text('—'), findsOneWidget);
      },
    );
  });

  group('2. AppRouter Confirm Route Arguments', () {
    testWidgets('routes with String order-code argument', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          onGenerateRoute: AppRouter.generateRoute,
          home: const Scaffold(body: Text('INITIAL_SCREEN')),
        ),
      );
      final context = tester.element(find.text('INITIAL_SCREEN'));
      final route = AppRouter.generateRoute(
        const RouteSettings(
          name: AppRoutes.confirm,
          arguments: 'ARG-CODE-101',
        ),
      );

      expect(route, isA<MaterialPageRoute>());
      final materialRoute = route as MaterialPageRoute;
      final screen = materialRoute.builder(context) as ConfirmScreen;
      expect(screen.orderCode, 'ARG-CODE-101');
    });

    testWidgets('routes with Map order-code argument', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          onGenerateRoute: AppRouter.generateRoute,
          home: const Scaffold(body: Text('INITIAL_SCREEN')),
        ),
      );
      final context = tester.element(find.text('INITIAL_SCREEN'));
      final route = AppRouter.generateRoute(
        const RouteSettings(
          name: AppRoutes.confirm,
          arguments: {'orderCode': 'MAP-CODE-202'},
        ),
      );

      expect(route, isA<MaterialPageRoute>());
      final materialRoute = route as MaterialPageRoute;
      final screen = materialRoute.builder(context) as ConfirmScreen;
      expect(screen.orderCode, 'MAP-CODE-202');
    });

    testWidgets('routes with query parameter in URI', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          onGenerateRoute: AppRouter.generateRoute,
          home: const Scaffold(body: Text('INITIAL_SCREEN')),
        ),
      );
      final context = tester.element(find.text('INITIAL_SCREEN'));
      final route = AppRouter.generateRoute(
        const RouteSettings(
          name: '/confirm?order_code=QUERY-CODE-303',
        ),
      );

      expect(route, isA<MaterialPageRoute>());
      final materialRoute = route as MaterialPageRoute;
      final screen = materialRoute.builder(context) as ConfirmScreen;
      expect(screen.orderCode, 'QUERY-CODE-303');
    });

    testWidgets('routes without arguments falls back to null orderCode', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          onGenerateRoute: AppRouter.generateRoute,
          home: const Scaffold(body: Text('INITIAL_SCREEN')),
        ),
      );
      final context = tester.element(find.text('INITIAL_SCREEN'));
      final route = AppRouter.generateRoute(
        const RouteSettings(
          name: AppRoutes.confirm,
        ),
      );

      expect(route, isA<MaterialPageRoute>());
      final materialRoute = route as MaterialPageRoute;
      final screen = materialRoute.builder(context) as ConfirmScreen;
      expect(screen.orderCode, isNull);
    });

    testWidgets('routes hash-based confirm route with query parameter', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          onGenerateRoute: AppRouter.generateRoute,
          home: const Scaffold(body: Text('INITIAL_SCREEN')),
        ),
      );
      final context = tester.element(find.text('INITIAL_SCREEN'));
      final route = AppRouter.generateRoute(
        const RouteSettings(
          name: '/#/confirm?order_code=HASH-CODE-999',
        ),
      );

      expect(route, isA<MaterialPageRoute>());
      final materialRoute = route as MaterialPageRoute;
      final screen = materialRoute.builder(context) as ConfirmScreen;
      expect(screen.orderCode, 'HASH-CODE-999');
    });

    testWidgets('routes confirm with camelCase orderCode query param', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          onGenerateRoute: AppRouter.generateRoute,
          home: const Scaffold(body: Text('INITIAL_SCREEN')),
        ),
      );
      final context = tester.element(find.text('INITIAL_SCREEN'));
      final route = AppRouter.generateRoute(
        const RouteSettings(
          name: '/confirm?orderCode=CAMEL-CODE-555',
        ),
      );

      expect(route, isA<MaterialPageRoute>());
      final materialRoute = route as MaterialPageRoute;
      final screen = materialRoute.builder(context) as ConfirmScreen;
      expect(screen.orderCode, 'CAMEL-CODE-555');
    });

    testWidgets('routes ordinary routes without regression', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          onGenerateRoute: AppRouter.generateRoute,
          home: const Scaffold(body: Text('INITIAL_SCREEN')),
        ),
      );
      final context = tester.element(find.text('INITIAL_SCREEN'));

      final loginRoute = AppRouter.generateRoute(
        const RouteSettings(name: AppRoutes.login),
      ) as MaterialPageRoute;
      expect(loginRoute.builder(context), isA<LoginScreen>());

      final cartRoute = AppRouter.generateRoute(
        const RouteSettings(name: AppRoutes.cart),
      ) as MaterialPageRoute;
      expect(cartRoute.builder(context), isA<CartScreen>());

      final historyRoute = AppRouter.generateRoute(
        const RouteSettings(name: AppRoutes.orderHistory),
      ) as MaterialPageRoute;
      expect(historyRoute.builder(context), isA<OrderHistoryScreen>());

      final mainNavRoute = AppRouter.generateRoute(
        const RouteSettings(name: AppRoutes.mainNav),
      ) as MaterialPageRoute;
      expect(mainNavRoute.builder(context), isA<MainNavigationScreen>());
    });

    testWidgets('routes orderDetails preserving CustomerOrder argument', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          onGenerateRoute: AppRouter.generateRoute,
          home: const Scaffold(body: Text('INITIAL_SCREEN')),
        ),
      );
      final context = tester.element(find.text('INITIAL_SCREEN'));
      final order = CustomerOrder(
        id: 'order-arg-uuid',
        orderCode: 'ORD-ARG-123',
        status: 'PENDING',
        createdAt: DateTime(2026, 11, 25),
        total: 500,
        items: const [],
      );

      final route = AppRouter.generateRoute(
        RouteSettings(
          name: AppRoutes.orderDetails,
          arguments: order,
        ),
      ) as MaterialPageRoute;

      final screen = route.builder(context) as OrderDetailsScreen;
      expect(screen.order.id, 'order-arg-uuid');
      expect(screen.order.orderCode, 'ORD-ARG-123');
    });

    testWidgets('routes orderDetails without argument falls back safely', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          onGenerateRoute: AppRouter.generateRoute,
          home: const Scaffold(body: Text('INITIAL_SCREEN')),
        ),
      );
      final context = tester.element(find.text('INITIAL_SCREEN'));

      final route = AppRouter.generateRoute(
        const RouteSettings(
          name: AppRoutes.orderDetails,
        ),
      ) as MaterialPageRoute;

      expect(route.builder(context), isA<OrderHistoryScreen>());
    });

    testWidgets('routes Paymob hash redirect URL with order_id', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          onGenerateRoute: AppRouter.generateRoute,
          home: const Scaffold(body: Text('INITIAL_SCREEN')),
        ),
      );
      final context = tester.element(find.text('INITIAL_SCREEN'));

      final route = AppRouter.generateRoute(
        const RouteSettings(
          name: 'https://orchid-web-beta.vercel.app/#/payment-result?order_id=b2a657a7-53ba-44e2-a08b-df54c1f5d6f1&success=false&txn_response_code=UNKNOWN',
        ),
      ) as MaterialPageRoute;

      final screen = route.builder(context) as WebPaymentResultScreen;
      expect(screen.orderId, 'b2a657a7-53ba-44e2-a08b-df54c1f5d6f1');
    });

    testWidgets('routes Paymob full hash redirect URL with order_id and merchant_order_id', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          onGenerateRoute: AppRouter.generateRoute,
          home: const Scaffold(body: Text('INITIAL_SCREEN')),
        ),
      );
      final context = tester.element(find.text('INITIAL_SCREEN'));

      final route = AppRouter.generateRoute(
        const RouteSettings(
          name: 'http://localhost:8990/#/payment-result?order_id=b2a657a7-53ba-44e2-a08b-df54c1f5d6f1&merchant_order_id=att-uuid-777&success=true',
        ),
      ) as MaterialPageRoute;

      final screen = route.builder(context) as WebPaymentResultScreen;
      expect(screen.orderId, 'b2a657a7-53ba-44e2-a08b-df54c1f5d6f1');
      expect(screen.attemptId, 'att-uuid-777');
    });

    testWidgets('routes Paymob path-based query URL without hash', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          onGenerateRoute: AppRouter.generateRoute,
          home: const Scaffold(body: Text('INITIAL_SCREEN')),
        ),
      );
      final context = tester.element(find.text('INITIAL_SCREEN'));

      final route = AppRouter.generateRoute(
        const RouteSettings(
          name: '/payment-result?order_id=order-uuid-999&orderReference=att-ref-888',
        ),
      ) as MaterialPageRoute;

      final screen = route.builder(context) as WebPaymentResultScreen;
      expect(screen.orderId, 'order-uuid-999');
      expect(screen.attemptId, 'att-ref-888');
    });
  });

  group('3. WebPaymentResultScreen Navigates with Order Code', () {
    testWidgets(
      'passes validated snapshot orderCode as route argument to AppRoutes.confirm',
      (tester) async {
        String? receivedArgument;

        final repo = _FakeResultRepository(
          const PaymentSnapshot(
            orderId: '00000000-0000-0000-0000-000000000001',
            orderCode: 'WEB-RESULT-CODE-888',
            orderStatus: 'PROCESSING',
            orderPaymentStatus: 'paid',
            latestAttemptStatus: 'succeeded',
          ),
        );

        await tester.pumpWidget(
          ScreenUtilInit(
            designSize: const Size(375, 812),
            minTextAdapt: true,
            splitScreenMode: true,
            builder: (context, child) => MaterialApp(
              onGenerateRoute: (settings) {
                if (settings.name == AppRoutes.confirm) {
                  receivedArgument = settings.arguments as String?;
                  return MaterialPageRoute(
                    settings: settings,
                    builder: (_) => const Scaffold(body: Text('CONFIRMED_VIEW')),
                  );
                }
                return null;
              },
              home: WebPaymentResultScreen(
                orderId: '00000000-0000-0000-0000-000000000001',
                repository: repo,
              ),
            ),
          ),
        );

        await tester.pump();
        await tester.pump();
        await tester.pump(const Duration(seconds: 3, milliseconds: 100));
        await tester.pumpAndSettle();

        // Verifies the exact order code from snapshot was passed as argument
        expect(receivedArgument, 'WEB-RESULT-CODE-888');
        expect(find.text('CONFIRMED_VIEW'), findsOneWidget);
      },
    );
  });

  group('4. PaymentPendingScreen Navigates with Order Code & Handles Missing Safely', () {
    testWidgets(
      'passes confirmed snapshot orderCode as route argument to AppRoutes.confirm',
      (tester) async {
        paymobCheckoutLauncherOverride = (url) async => true;
        String? receivedArgument;

        final repo = _FakePendingRepository();
        final cubit = PaymobPaymentCubit(repository: repo);

        await tester.pumpWidget(
          ScreenUtilInit(
            designSize: const Size(375, 812),
            minTextAdapt: true,
            splitScreenMode: true,
            builder: (context, child) => MaterialApp(
              onGenerateRoute: (settings) {
                if (settings.name == AppRoutes.confirm) {
                  receivedArgument = settings.arguments as String?;
                  return MaterialPageRoute(
                    settings: settings,
                    builder: (_) => const Scaffold(body: Text('CONFIRMED_VIEW')),
                  );
                }
                return null;
              },
              home: PaymentPendingScreen(
                args: const PaymentPendingArgs(
                  orderId: '00000000-0000-0000-0000-000000000001',
                  orderCode: 'INITIAL-CODE',
                  paymentMethod: 'card',
                  autoStart: true,
                ),
                cubit: cubit,
              ),
            ),
          ),
        );

        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        // Trigger paid snapshot with authoritative orderCode
        repo.statusToReturn = const PaymentSnapshot(
          orderId: '00000000-0000-0000-0000-000000000001',
          orderCode: 'AUTHORITATIVE-ORD-999',
          orderStatus: 'PROCESSING',
          orderPaymentStatus: 'paid',
          latestAttemptStatus: 'succeeded',
        );

        // Next poll
        await tester.pump(const Duration(seconds: 3));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        expect(receivedArgument, 'AUTHORITATIVE-ORD-999');
        expect(find.text('CONFIRMED_VIEW'), findsOneWidget);
      },
    );

    testWidgets(
      'fails safely and does not navigate when confirmed snapshot orderCode is unexpectedly missing',
      (tester) async {
        paymobCheckoutLauncherOverride = (url) async => true;
        var navigatedToConfirm = false;

        final repo = _FakePendingRepository();
        final cubit = PaymobPaymentCubit(repository: repo);

        await tester.pumpWidget(
          ScreenUtilInit(
            designSize: const Size(375, 812),
            minTextAdapt: true,
            splitScreenMode: true,
            builder: (context, child) => MaterialApp(
              onGenerateRoute: (settings) {
                if (settings.name == AppRoutes.confirm) {
                  navigatedToConfirm = true;
                  return MaterialPageRoute(
                    settings: settings,
                    builder: (_) => const Scaffold(body: Text('CONFIRMED_VIEW')),
                  );
                }
                return null;
              },
              home: PaymentPendingScreen(
                args: const PaymentPendingArgs(
                  orderId: '00000000-0000-0000-0000-000000000001',
                  orderCode: '',
                  paymentMethod: 'card',
                  autoStart: true,
                ),
                cubit: cubit,
              ),
            ),
          ),
        );

        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        // Trigger paid snapshot but with MISSING/EMPTY orderCode
        repo.statusToReturn = const PaymentSnapshot(
          orderId: '00000000-0000-0000-0000-000000000001',
          orderCode: null, // missing order code!
          orderStatus: 'PROCESSING',
          orderPaymentStatus: 'paid',
          latestAttemptStatus: 'succeeded',
        );

        // Next poll
        await tester.pump(const Duration(seconds: 3));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        // Must NOT navigate to confirmation screen showing —
        expect(navigatedToConfirm, isFalse);
        expect(find.text('CONFIRMED_VIEW'), findsNothing);
        // Remains safely on PaymentPendingScreen
        expect(find.byType(PaymentPendingScreen), findsOneWidget);
      },
    );

    testWidgets(
      'renders recovery UI when confirmed snapshot orderCode is missing',
      (tester) async {
        paymobCheckoutLauncherOverride = (url) async => true;

        final repo = _FakePendingRepository();
        final cubit = PaymobPaymentCubit(repository: repo);

        await tester.pumpWidget(
          ScreenUtilInit(
            designSize: const Size(375, 812),
            minTextAdapt: true,
            splitScreenMode: true,
            builder: (context, child) => MaterialApp(
              home: PaymentPendingScreen(
                args: const PaymentPendingArgs(
                  orderId: '00000000-0000-0000-0000-000000000001',
                  orderCode: '',
                  paymentMethod: 'card',
                  autoStart: true,
                ),
                cubit: cubit,
              ),
            ),
          ),
        );

        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        // Trigger confirmed snapshot with null orderCode
        repo.statusToReturn = const PaymentSnapshot(
          orderId: '00000000-0000-0000-0000-000000000001',
          orderCode: null,
          orderStatus: 'PROCESSING',
          orderPaymentStatus: 'paid',
          latestAttemptStatus: 'succeeded',
          amountCents: 15000,
        );

        await tester.pump(const Duration(seconds: 3));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        // Recovery panel is visible
        expect(find.text('Payment Confirmed'), findsOneWidget);
        expect(
          find.textContaining('Your payment was confirmed successfully, but the order'),
          findsOneWidget,
        );
        expect(find.text('EGP 150.00'), findsOneWidget);
        expect(find.text('RETRY DETAILS'), findsOneWidget);
        expect(find.text('VIEW MY ORDERS'), findsOneWidget);
        expect(find.text('BACK TO HOME'), findsOneWidget);
      },
    );

    testWidgets(
      'tapping RETRY DETAILS re-checks status without creating new checkout and navigates when orderCode is recovered',
      (tester) async {
        paymobCheckoutLauncherOverride = (url) async => true;
        String? receivedArgument;

        final repo = _FakePendingRepository();
        final cubit = PaymobPaymentCubit(repository: repo);

        await tester.pumpWidget(
          ScreenUtilInit(
            designSize: const Size(375, 812),
            minTextAdapt: true,
            splitScreenMode: true,
            builder: (context, child) => MaterialApp(
              onGenerateRoute: (settings) {
                if (settings.name == AppRoutes.confirm) {
                  receivedArgument = settings.arguments as String?;
                  return MaterialPageRoute(
                    settings: settings,
                    builder: (_) => const Scaffold(body: Text('CONFIRMED_VIEW')),
                  );
                }
                return null;
              },
              home: PaymentPendingScreen(
                args: const PaymentPendingArgs(
                  orderId: '00000000-0000-0000-0000-000000000001',
                  orderCode: '',
                  paymentMethod: 'card',
                  autoStart: true,
                ),
                cubit: cubit,
              ),
            ),
          ),
        );

        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        // Initial confirmed snapshot with missing orderCode
        repo.statusToReturn = const PaymentSnapshot(
          orderId: '00000000-0000-0000-0000-000000000001',
          orderCode: '',
          orderStatus: 'PROCESSING',
          orderPaymentStatus: 'paid',
          latestAttemptStatus: 'succeeded',
        );

        await tester.pump(const Duration(seconds: 3));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        expect(find.text('RETRY DETAILS'), findsOneWidget);
        expect(find.text('CONFIRMED_VIEW'), findsNothing);

        final initialCheckoutCount = repo.createCheckoutCallCount;

        // Backend now returns the authoritative orderCode
        repo.statusToReturn = const PaymentSnapshot(
          orderId: '00000000-0000-0000-0000-000000000001',
          orderCode: 'RECOVERED-ORD-777',
          orderStatus: 'PROCESSING',
          orderPaymentStatus: 'paid',
          latestAttemptStatus: 'succeeded',
        );

        // Tap RETRY DETAILS
        await tester.tap(find.text('RETRY DETAILS'));
        await tester.pump();
        await tester.pumpAndSettle();

        // Navigates to confirmation screen with the recovered orderCode
        expect(receivedArgument, 'RECOVERED-ORD-777');
        expect(find.text('CONFIRMED_VIEW'), findsOneWidget);

        // Crucial safety guarantee: zero new checkout sessions or charges created
        expect(repo.createCheckoutCallCount, initialCheckoutCount);
      },
    );

    testWidgets(
      'repeated taps on RETRY DETAILS do not cause duplicate navigations',
      (tester) async {
        paymobCheckoutLauncherOverride = (url) async => true;
        var navigationCount = 0;

        final repo = _FakePendingRepository();
        final cubit = PaymobPaymentCubit(repository: repo);

        await tester.pumpWidget(
          ScreenUtilInit(
            designSize: const Size(375, 812),
            minTextAdapt: true,
            splitScreenMode: true,
            builder: (context, child) => MaterialApp(
              onGenerateRoute: (settings) {
                if (settings.name == AppRoutes.confirm) {
                  navigationCount++;
                  return MaterialPageRoute(
                    settings: settings,
                    builder: (_) => const Scaffold(body: Text('CONFIRMED_VIEW')),
                  );
                }
                return null;
              },
              home: PaymentPendingScreen(
                args: const PaymentPendingArgs(
                  orderId: '00000000-0000-0000-0000-000000000001',
                  orderCode: '',
                  paymentMethod: 'card',
                  autoStart: true,
                ),
                cubit: cubit,
              ),
            ),
          ),
        );

        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        // Initial confirmed snapshot with missing orderCode
        repo.statusToReturn = const PaymentSnapshot(
          orderId: '00000000-0000-0000-0000-000000000001',
          orderCode: '',
          orderStatus: 'PROCESSING',
          orderPaymentStatus: 'paid',
          latestAttemptStatus: 'succeeded',
        );

        await tester.pump(const Duration(seconds: 3));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        expect(find.text('RETRY DETAILS'), findsOneWidget);

        // Now orderCode is available
        repo.statusToReturn = const PaymentSnapshot(
          orderId: '00000000-0000-0000-0000-000000000001',
          orderCode: 'RECOVERED-ORD-888',
          orderStatus: 'PROCESSING',
          orderPaymentStatus: 'paid',
          latestAttemptStatus: 'succeeded',
        );

        // Tap RETRY DETAILS repeatedly
        await tester.tap(find.text('RETRY DETAILS'));
        await tester.pump();
        // Subsequent taps should be ignored while navigating or already navigated
        await tester.pumpAndSettle();

        expect(navigationCount, 1);
        expect(find.text('CONFIRMED_VIEW'), findsOneWidget);
      },
    );
  });
}
