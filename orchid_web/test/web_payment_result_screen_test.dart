import 'package:flutter/material.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ORCHID/core/router/app_router.dart';
import 'package:ORCHID/core/router/app_routes.dart';
import 'package:ORCHID/features/payment/data/paymob_payment_repository.dart';
import 'package:ORCHID/features/payment/models/paymob_payment.dart';
import 'package:ORCHID/features/payment/view/screens/web_payment_result_screen.dart';
import 'package:ORCHID/features/payment/utils/payment_return_link.dart';

import 'helpers/test_harness.dart';

class FakePaymobPaymentRepository extends PaymobPaymentRepository {
  FakePaymobPaymentRepository({this.snapshotToReturn, this.errorToThrow});

  final PaymentSnapshot? snapshotToReturn;
  final Exception? errorToThrow;
  String? lastQueriedOrderId;
  int fetchCount = 0;

  @override
  Future<PaymentSnapshot> fetchStatus(String orderId) async {
    fetchCount++;
    lastQueriedOrderId = orderId;
    if (errorToThrow != null) {
      throw errorToThrow!;
    }
    return snapshotToReturn ??
        const PaymentSnapshot(
          orderStatus: 'PENDING',
          orderPaymentStatus: 'pending',
          latestAttemptStatus: 'pending',
          orderCode: 'ORD-TEST-001',
          amountCents: 15000,
          currency: 'EGP',
        );
  }
}

void main() {
  setUp(() async {
    await TestHarness.boot();
  });

  tearDown(TestHarness.tearDown);

  Future<void> pumpScreen(
    WidgetTester tester, {
    required PaymentSnapshot? snapshot,
    Exception? error,
    PaymobPaymentRepository? repository,
    String? orderId = 'test-order-uuid',
    String? attemptId,
    bool Function()? ownerIsActive,
    Size size = const Size(1280, 800),
  }) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = size;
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
          home: child,
          onGenerateRoute: (settings) {
            if (settings.name == AppRoutes.confirm) {
              return MaterialPageRoute(
                settings: settings,
                builder: (_) =>
                    const Scaffold(body: Text('CONFIRM DESTINATION')),
              );
            }
            return AppRouter.generateRoute(settings);
          },
        ),
        child: WebPaymentResultScreen(
          orderId: orderId,
          attemptId: attemptId,
          repository:
              repository ??
              FakePaymobPaymentRepository(
                snapshotToReturn: snapshot,
                errorToThrow: error,
              ),
          ownerIsActive: ownerIsActive,
        ),
      ),
    );
  }

  group('WebPaymentResultScreen 6 States', () {
    testWidgets('renders notFound state when no order reference is provided', (
      tester,
    ) async {
      await pumpScreen(tester, snapshot: null, orderId: null);
      await tester.pump();
      await tester.pump();
      await tester.pump();

      expect(find.text('Order Not Found'), findsOneWidget);
      expect(
        find.text(
          'No order reference was provided. Please check your order history.',
        ),
        findsOneWidget,
      );
      expect(find.text('GO TO MY ORDERS'), findsOneWidget);
    });

    testWidgets(
      'handles whitespace orderId as notFound without calling repository',
      (tester) async {
        final repo = FakePaymobPaymentRepository();
        await pumpScreen(
          tester,
          snapshot: null,
          orderId: '   ',
          repository: repo,
        );
        await tester.pump();
        await tester.pump();
        await tester.pump();

        expect(find.text('Order Not Found'), findsOneWidget);
        expect(repo.lastQueriedOrderId, isNull);
      },
    );

    testWidgets('renders confirmed state when order is paid', (tester) async {
      const snapshot = PaymentSnapshot(
        orderId: 'paid-order-12345',
        orderStatus: 'PENDING',
        orderPaymentStatus: 'paid',
        latestAttemptStatus: 'succeeded',
        orderCode: 'ORD-12345',
        amountCents: 25000,
        currency: 'EGP',
      );

      await pumpScreen(tester, snapshot: snapshot);
      await tester.pump();
      await tester.pump();

      expect(find.text('Payment Confirmed!'), findsOneWidget);
      expect(find.text('ORD-12345'), findsOneWidget);
      expect(find.text('250.00 EGP'), findsOneWidget);
      expect(find.text('VIEW ORDER IN HISTORY'), findsOneWidget);
      expect(find.text('CONFIRM DESTINATION'), findsNothing);

      await tester.pump(const Duration(milliseconds: 2999));
      expect(find.text('VIEW ORDER IN HISTORY'), findsOneWidget);
      expect(find.text('CONFIRM DESTINATION'), findsNothing);

      await tester.pump(const Duration(milliseconds: 101));
      await tester.pumpAndSettle();
      expect(find.text('CONFIRM DESTINATION'), findsOneWidget);
      expect(find.text('VIEW ORDER IN HISTORY'), findsNothing);
    });

    testWidgets('pending result never shows success or navigates', (
      tester,
    ) async {
      const snapshot = PaymentSnapshot(
        orderId: 'pending-order',
        orderStatus: 'PENDING',
        orderPaymentStatus: 'pending',
        latestAttemptStatus: 'pending',
        orderCode: 'ORD-PENDING',
      );

      await pumpScreen(tester, snapshot: snapshot);
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(seconds: 4));

      expect(find.text('Verifying Payment...'), findsOneWidget);
      expect(find.text('Payment Confirmed!'), findsNothing);
      expect(find.text('CONFIRM DESTINATION'), findsNothing);
    });

    testWidgets(
      'forged provider success parameters cannot override pending backend state',
      (tester) async {
        final route = PaymentReturnLink.routeFor(
          Uri.parse(
            'https://orchid-web-beta.vercel.app/?merchant_order_id=pending-order'
            '&success=true&paymentStatus=SUCCESS',
          ),
          signedIn: true,
        )!;
        final orderId = Uri.parse(route).queryParameters['order_id'];

        await pumpScreen(
          tester,
          orderId: orderId,
          snapshot: const PaymentSnapshot(
            orderId: 'pending-order',
            orderStatus: 'PENDING',
            orderPaymentStatus: 'pending',
            latestAttemptStatus: 'pending',
            orderCode: 'ORD-PENDING',
          ),
        );
        await tester.pump();
        await tester.pump();
        await tester.pump(const Duration(seconds: 4));

        expect(find.text('Verifying Payment...'), findsOneWidget);
        expect(find.text('Payment Confirmed!'), findsNothing);
        expect(find.text('CONFIRM DESTINATION'), findsNothing);
      },
    );

    testWidgets(
      'paid polling stops and schedules only one delayed confirmation',
      (tester) async {
        final repo = FakePaymobPaymentRepository(
          snapshotToReturn: const PaymentSnapshot(
            orderId: 'paid-order',
            orderStatus: 'PENDING',
            orderPaymentStatus: 'paid',
            latestAttemptStatus: 'succeeded',
            orderCode: 'ORD-PAID',
            amountCents: 4200,
            currency: 'EGP',
          ),
        );
        await pumpScreen(
          tester,
          snapshot: null,
          repository: repo,
          orderId: 'paid-order',
          ownerIsActive: () => true,
        );
        await tester.pump();
        await tester.pump();
        expect(find.text('Payment Confirmed!'), findsOneWidget);
        expect(repo.fetchCount, 1);

        await tester.pump(const Duration(seconds: 2));
        expect(repo.fetchCount, 1);
        expect(find.text('CONFIRM DESTINATION'), findsNothing);
        await tester.pump(const Duration(milliseconds: 1100));
        await tester.pumpAndSettle();
        expect(find.text('CONFIRM DESTINATION'), findsOneWidget);
      },
    );

    testWidgets(
      'paid snapshot without authoritative order code cannot confirm',
      (tester) async {
        const snapshot = PaymentSnapshot(
          orderId: 'paid-without-code',
          orderStatus: 'PENDING',
          orderPaymentStatus: 'paid',
          latestAttemptStatus: 'succeeded',
          orderCode: '  ',
        );
        await pumpScreen(tester, snapshot: snapshot);
        await tester.pump();
        await tester.pump();
        await tester.pump(const Duration(seconds: 4));

        expect(find.text('Payment Confirmed!'), findsNothing);
        expect(find.text('Payment Under Review'), findsOneWidget);
        expect(find.text('CONFIRM DESTINATION'), findsNothing);
      },
    );

    testWidgets('renders failed state when payment attempt failed', (
      tester,
    ) async {
      const snapshot = PaymentSnapshot(
        orderStatus: 'PENDING',
        orderPaymentStatus: 'failed',
        latestAttemptStatus: 'failed',
        orderCode: 'ORD-FAIL-01',
        amountCents: 10000,
        currency: 'EGP',
      );

      await pumpScreen(tester, snapshot: snapshot);
      await tester.pumpAndSettle();

      expect(find.text('Payment Failed'), findsOneWidget);
      expect(find.text('ORD-FAIL-01'), findsOneWidget);
      expect(find.text('TRY AGAIN'), findsOneWidget);
    });

    testWidgets('renders canceled state when order or attempt was cancelled', (
      tester,
    ) async {
      const snapshot = PaymentSnapshot(
        orderStatus: 'CANCELED',
        orderPaymentStatus: 'unpaid',
        latestAttemptStatus: 'cancelled',
        orderCode: 'ORD-CANCEL-01',
        amountCents: 12000,
        currency: 'EGP',
      );

      await pumpScreen(tester, snapshot: snapshot);
      await tester.pumpAndSettle();

      expect(find.text('Payment Canceled'), findsOneWidget);
      expect(find.text('ORD-CANCEL-01'), findsOneWidget);
      expect(find.text('RESUME PAYMENT'), findsOneWidget);
    });

    testWidgets(
      'renders review state when payment outcome is disputed or uncertain',
      (tester) async {
        const snapshot = PaymentSnapshot(
          orderStatus: 'PENDING',
          orderPaymentStatus: 'unpaid',
          latestAttemptStatus: 'disputed',
          orderCode: 'ORD-REV-01',
          amountCents: 30000,
          currency: 'EGP',
        );

        await pumpScreen(tester, snapshot: snapshot);
        await tester.pumpAndSettle();

        expect(find.text('Payment Under Review'), findsOneWidget);
        expect(find.text('ORD-REV-01'), findsOneWidget);
        expect(find.text('VIEW IN ORDER HISTORY'), findsOneWidget);
      },
    );

    testWidgets('renders pending state when payment is processing', (
      tester,
    ) async {
      const snapshot = PaymentSnapshot(
        orderStatus: 'PENDING',
        orderPaymentStatus: 'pending',
        latestAttemptStatus: 'pending',
        orderCode: 'ORD-PEND-01',
        amountCents: 18000,
        currency: 'EGP',
      );

      await pumpScreen(tester, snapshot: snapshot);
      await tester.pump();

      expect(find.text('Verifying Payment...'), findsOneWidget);
      expect(find.text('ORD-PEND-01'), findsOneWidget);
      expect(find.text('CHECK NOW'), findsOneWidget);
    });

    testWidgets('renders network error state when exception occurs', (
      tester,
    ) async {
      await pumpScreen(
        tester,
        snapshot: null,
        error: const PaymentException('Could not connect to payment server.'),
      );
      await tester.pumpAndSettle();

      expect(find.text('Connection Error'), findsOneWidget);
      expect(find.text('Could not connect to payment server.'), findsOneWidget);
      expect(find.text('RETRY NOW'), findsOneWidget);
    });

    testWidgets(
      'queries repository with provided order reference and correlates state',
      (tester) async {
        final repo = FakePaymobPaymentRepository(
          snapshotToReturn: const PaymentSnapshot(
            orderId: 'test-order-uuid-123',
            orderStatus: 'PENDING',
            orderPaymentStatus: 'paid',
            latestAttemptStatus: 'succeeded',
            orderCode: 'ORD-CORRELATE-01',
            amountCents: 15000,
            currency: 'EGP',
          ),
        );
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = const Size(1280, 800);
        addTearDown(() {
          tester.view.resetDevicePixelRatio();
          tester.view.resetPhysicalSize();
        });

        await tester.pumpWidget(
          ScreenUtilInit(
            designSize: const Size(375, 812),
            minTextAdapt: true,
            splitScreenMode: true,
            builder: (context, child) => MaterialApp(home: child),
            child: WebPaymentResultScreen(
              orderId: 'test-order-uuid-123',
              repository: repo,
            ),
          ),
        );
        await tester.pump();
        await tester.pump();

        expect(repo.lastQueriedOrderId, 'test-order-uuid-123');
        expect(find.text('Payment Confirmed!'), findsOneWidget);
        expect(find.text('ORD-CORRELATE-01'), findsOneWidget);
      },
    );
  });

  group('Realistic Kashier Redirect & Return Scenarios', () {
    testWidgets(
      '1. Kashier return URLs: extracts order_id and attemptId from full redirect URL',
      (tester) async {
        await tester.pumpWidget(const MaterialApp(home: SizedBox()));
        const returnUrl =
            '/payment-result?order_id=ord-uuid-001&merchantOrderId=att-uuid-001&orderReference=att-uuid-001&transactionId=TX-999';
        final route =
            AppRouter.generateRoute(const RouteSettings(name: returnUrl))
                as MaterialPageRoute;
        final screen =
            route.builder(tester.element(find.byType(SizedBox)))
                as WebPaymentResultScreen;

        expect(screen.orderId, 'ord-uuid-001');
        expect(screen.attemptId, 'att-uuid-001');
      },
    );

    testWidgets(
      '2. Query parameters before hash: extracts identifiers safely from query',
      (tester) async {
        await tester.pumpWidget(const MaterialApp(home: SizedBox()));
        final route =
            AppRouter.generateRoute(
                  const RouteSettings(
                    name: '/payment-result',
                    arguments: {
                      'merchantOrderId': 'att-pre-hash-002',
                      'order_id': 'ord-pre-hash-002',
                    },
                  ),
                )
                as MaterialPageRoute;
        final screen =
            route.builder(tester.element(find.byType(SizedBox)))
                as WebPaymentResultScreen;

        expect(screen.orderId, 'ord-pre-hash-002');
        expect(screen.attemptId, 'att-pre-hash-002');
      },
    );

    testWidgets(
      '3. Hash query parameters: extracts identifiers from hash fragment string',
      (tester) async {
        await tester.pumpWidget(const MaterialApp(home: SizedBox()));
        const hashUrl =
            '/#/payment-result?merchantOrderId=att-hash-003&order_id=ord-hash-003';
        final route =
            AppRouter.generateRoute(const RouteSettings(name: hashUrl))
                as MaterialPageRoute;
        final screen =
            route.builder(tester.element(find.byType(SizedBox)))
                as WebPaymentResultScreen;

        expect(screen.orderId, 'ord-hash-003');
        expect(screen.attemptId, 'att-hash-003');
      },
    );

    testWidgets(
      '4. Missing order_id (attempt UUID only): screen resolves and queries via attemptId',
      (tester) async {
        const snapshot = PaymentSnapshot(
          orderId: 'resolved-parent-order',
          orderStatus: 'PENDING',
          orderPaymentStatus: 'paid',
          latestAttemptStatus: 'succeeded',
          orderCode: 'ORD-ATT-ONLY',
          amountCents: 64000,
          currency: 'EGP',
          attemptIds: ['att-only-004'],
        );

        await pumpScreen(
          tester,
          snapshot: snapshot,
          orderId: null,
          attemptId: 'att-only-004',
        );
        await tester.pump();
        await tester.pump();

        expect(find.text('Payment Confirmed!'), findsOneWidget);
        expect(find.text('ORD-ATT-ONLY'), findsOneWidget);
      },
    );

    testWidgets(
      '5. Missing attempt UUID (order UUID only): screen displays order status without breaking',
      (tester) async {
        const snapshot = PaymentSnapshot(
          orderId: 'ord-only-005',
          orderStatus: 'PENDING',
          orderPaymentStatus: 'paid',
          latestAttemptStatus: 'succeeded',
          orderCode: 'ORD-ONLY-005',
          amountCents: 64000,
          currency: 'EGP',
          attemptIds: ['att-005'],
        );

        await pumpScreen(
          tester,
          snapshot: snapshot,
          orderId: 'ord-only-005',
          attemptId: null,
        );
        await tester.pump();
        await tester.pump();

        expect(find.text('Payment Confirmed!'), findsOneWidget);
        expect(find.text('ORD-ONLY-005'), findsOneWidget);
      },
    );

    testWidgets(
      'supplied attempt reference is accepted when snapshot matches',
      (tester) async {
        const snapshot = PaymentSnapshot(
          orderId: 'ord-match-006',
          orderStatus: 'PENDING',
          orderPaymentStatus: 'paid',
          latestAttemptStatus: 'succeeded',
          orderCode: 'ORD-MATCH-006',
          amountCents: 64000,
          currency: 'EGP',
          attemptIds: ['att-match-006'],
        );

        await pumpScreen(
          tester,
          snapshot: snapshot,
          orderId: 'ord-match-006',
          attemptId: 'att-match-006',
        );
        await tester.pump();
        await tester.pump();
        expect(find.text('Payment Confirmed!'), findsOneWidget);
        expect(find.text('CONFIRM DESTINATION'), findsNothing);
      },
    );

    testWidgets(
      '6. Conflicting order and attempt identifiers: fails safe, never confirms unrelated order',
      (tester) async {
        const snapshot = PaymentSnapshot(
          orderId: 'ord-A',
          orderStatus: 'PENDING',
          orderPaymentStatus: 'paid',
          latestAttemptStatus: 'succeeded',
          orderCode: 'ORD-A',
          amountCents: 64000,
          currency: 'EGP',
          attemptIds: ['att-A'], // Does NOT contain att-B-conflict!
        );

        await pumpScreen(
          tester,
          snapshot: snapshot,
          orderId: 'ord-A',
          attemptId: 'att-B-conflict',
        );
        await tester.pumpAndSettle();

        // Must NOT confirm or display success
        expect(find.text('Payment Confirmed!'), findsNothing);
        expect(find.text('Payment Under Review'), findsOneWidget);
        expect(
          find.text(
            'The payment reference could not be verified for this order. Please check your order history.',
          ),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'paid order with supplied attempt but empty attempt list fails closed',
      (tester) async {
        const snapshot = PaymentSnapshot(
          orderId: 'ord-paid-unverified',
          orderStatus: 'PENDING',
          orderPaymentStatus: 'paid',
          latestAttemptStatus: 'succeeded',
          orderCode: 'ORD-UNVERIFIED',
          amountCents: 64000,
          currency: 'EGP',
        );

        await pumpScreen(
          tester,
          snapshot: snapshot,
          orderId: 'ord-paid-unverified',
          attemptId: 'att-not-in-snapshot',
        );
        await tester.pump();
        await tester.pump();

        expect(find.text('Payment Confirmed!'), findsNothing);
        expect(find.text('Payment Under Review'), findsOneWidget);
        expect(find.text('ORD-UNVERIFIED'), findsOneWidget);
      },
    );

    testWidgets(
      'mounted result screen hides prior owner details after owner change',
      (tester) async {
        var ownerActive = true;
        const snapshot = PaymentSnapshot(
          orderId: 'ord-owner-A',
          orderStatus: 'PENDING',
          orderPaymentStatus: 'pending',
          latestAttemptStatus: 'pending',
          orderCode: 'ORDER-OWNER-A',
          amountCents: 64000,
          currency: 'EGP',
        );
        await pumpScreen(
          tester,
          snapshot: snapshot,
          orderId: 'ord-owner-A',
          ownerIsActive: () => ownerActive,
        );
        await tester.pump();
        await tester.pump();
        expect(find.textContaining('OWNER-A'), findsOneWidget);

        ownerActive = false;
        await pumpScreen(
          tester,
          snapshot: snapshot,
          orderId: 'ord-owner-A',
          ownerIsActive: () => ownerActive,
        );
        await tester.pump();
        expect(find.textContaining('OWNER-A'), findsNothing);
        expect(find.text('64.00 EGP'), findsNothing);
        expect(
          find.text('Account changed. Sign in again to continue.'),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      '7. Refresh after browser navigation: re-checks status cleanly',
      (tester) async {
        final repo = FakePaymobPaymentRepository(
          snapshotToReturn: const PaymentSnapshot(
            orderStatus: 'PENDING',
            orderPaymentStatus: 'pending',
            latestAttemptStatus: 'pending',
            orderCode: 'ORD-REFRESH-007',
            amountCents: 64000,
            currency: 'EGP',
          ),
        );

        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = const Size(1280, 800);
        addTearDown(() {
          tester.view.resetDevicePixelRatio();
          tester.view.resetPhysicalSize();
        });

        await tester.pumpWidget(
          ScreenUtilInit(
            designSize: const Size(375, 812),
            minTextAdapt: true,
            splitScreenMode: true,
            builder: (context, child) => MaterialApp(home: child),
            child: WebPaymentResultScreen(
              orderId: 'ord-refresh-007',
              repository: repo,
            ),
          ),
        );
        await tester.pump();

        expect(find.text('Verifying Payment...'), findsOneWidget);

        // Tap CHECK NOW to simulate user refresh/recheck
        await tester.tap(find.text('CHECK NOW'));
        await tester.pump();

        expect(repo.lastQueriedOrderId, 'ord-refresh-007');
      },
    );

    testWidgets(
      '8. Invalid UUID in query: handles gracefully without crashing',
      (tester) async {
        final repo = FakePaymobPaymentRepository(
          errorToThrow: const PaymentException(
            'This order is no longer available.',
          ),
        );

        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = const Size(1280, 800);
        addTearDown(() {
          tester.view.resetDevicePixelRatio();
          tester.view.resetPhysicalSize();
        });

        await tester.pumpWidget(
          ScreenUtilInit(
            designSize: const Size(375, 812),
            minTextAdapt: true,
            splitScreenMode: true,
            builder: (context, child) => MaterialApp(home: child),
            child: WebPaymentResultScreen(
              orderId: 'malformed_invalid_uuid_!@#',
              repository: repo,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Connection Error'), findsOneWidget);
        expect(find.text('This order is no longer available.'), findsOneWidget);
        expect(find.text('RETRY NOW'), findsOneWidget);
      },
    );
  });
}
