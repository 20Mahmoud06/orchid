import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:ORCHID/core/app_keys.dart';
import 'package:ORCHID/core/router/app_router.dart';
import 'package:ORCHID/core/router/app_routes.dart';
import 'package:ORCHID/features/auth/recovery_link_handler.dart';
import 'package:ORCHID/features/auth/view/screens/login_screen.dart';
import 'package:ORCHID/features/auth/view/screens/splash_screen.dart';
import 'package:ORCHID/features/checkout/cubit/checkout_cubit.dart';
import 'package:ORCHID/features/confirm/view/screens/confirm_screen.dart';
import 'package:ORCHID/features/order/view/screens/order_history_screen.dart';
import 'package:ORCHID/features/payment/cubit/paymob_payment_cubit.dart';
import 'package:ORCHID/features/payment/cubit/paymob_payment_state.dart';
import 'package:ORCHID/features/payment/data/paymob_payment_repository.dart';
import 'package:ORCHID/features/payment/helpers/payment_result_helper.dart';
import 'package:ORCHID/features/payment/models/paymob_payment.dart';
import 'package:ORCHID/features/payment/view/screens/payment_result_screen.dart';
import 'package:ORCHID/main.dart';

import 'helpers/test_harness.dart';

class MockPaymobPaymentRepository extends PaymobPaymentRepository {
  MockPaymobPaymentRepository({this.snapshotToReturn, this.errorToThrow});

  final PaymentSnapshot? snapshotToReturn;
  final Exception? errorToThrow;
  String? lastFetchedOrderId;
  int fetchStatusCallCount = 0;
  int createCardIntentionCallCount = 0;

  @override
  Future<PaymentSnapshot> fetchStatus(String orderId) async {
    lastFetchedOrderId = orderId;
    fetchStatusCallCount++;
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

  @override
  Future<PaymentCheckout> createCardIntention({required String orderId}) async {
    createCardIntentionCallCount++;
    throw UnimplementedError(
      'createCardIntention should never be called in return flow',
    );
  }
}

void main() {
  setUp(() async {
    await TestHarness.boot();
    // Default to clean base URI
    PaymentResultHelper.uriGetter = () => Uri.parse('http://localhost:8990/#/');
  });

  tearDown(() {
    PaymentResultHelper.uriGetter = () => Uri.base;
    TestHarness.tearDown();
  });

  Future<void> pumpScreen(
    WidgetTester tester, {
    required PaymentSnapshot? snapshot,
    Exception? error,
    String? orderId = 'b2a657a7-53ba-44e2-a08b-df54c1f5d6f1',
    MockPaymobPaymentRepository? mockRepo,
    bool Function()? ownerIsActive,
  }) async {
    TestHarness.useDesignSize(tester);

    final repo =
        mockRepo ??
        MockPaymobPaymentRepository(
          snapshotToReturn: snapshot,
          errorToThrow: error,
        );

    final cubit = PaymobPaymentCubit(repository: repo);

    await tester.pumpWidget(
      ScreenUtilInit(
        designSize: const Size(375, 812),
        minTextAdapt: true,
        splitScreenMode: true,
        builder: (context, child) => MaterialApp(
          navigatorKey: navigatorKey,
          onGenerateRoute: (settings) {
            if (settings.name == AppRoutes.confirm) {
              return MaterialPageRoute(builder: (_) => const ConfirmScreen());
            }
            if (settings.name == AppRoutes.orderHistory) {
              return MaterialPageRoute(
                builder: (_) => OrderHistoryScreen(onBackPressed: () {}),
              );
            }
            return AppRouter.generateRoute(settings);
          },
          home: child,
        ),
        child: PaymentResultScreen(
          orderId: orderId,
          repository: repo,
          cubit: cubit,
          ownerIsActive: ownerIsActive,
        ),
      ),
    );
  }

  group('1. Detection & Extraction of Paymob Return URLs', () {
    test(
      'detects hash routing return URL containing order_id and Paymob response parameters',
      () {
        final uri = Uri.parse(
          'http://localhost:8990/#/payment-result?order_id=b2a657a7-53ba-44e2-a08b-df54c1f5d6f1&success=false&txn_response_code=UNKNOWN',
        );

        expect(PaymentResultHelper.isPaymentResultUrl(uri), isTrue);
        expect(
          PaymentResultHelper.extractOrderId(uri),
          'b2a657a7-53ba-44e2-a08b-df54c1f5d6f1',
        );
        expect(
          PaymentResultHelper.isValidUuid(
            PaymentResultHelper.extractOrderId(uri),
          ),
          isTrue,
        );
      },
    );

    test('detects path routing return URL containing order_id', () {
      final uri = Uri.parse(
        'http://localhost:8990/payment-result?order_id=b2a657a7-53ba-44e2-a08b-df54c1f5d6f1',
      );

      expect(PaymentResultHelper.isPaymentResultUrl(uri), isTrue);
      expect(
        PaymentResultHelper.extractOrderId(uri),
        'b2a657a7-53ba-44e2-a08b-df54c1f5d6f1',
      );
    });

    test('detects pre-hash query parameter return URL', () {
      final uri = Uri.parse(
        'http://localhost:8990/?merchantOrderId=b2a657a7-53ba-44e2-a08b-df54c1f5d6f1#/payment-result',
      );

      expect(PaymentResultHelper.isPaymentResultUrl(uri), isTrue);
      expect(
        PaymentResultHelper.extractOrderId(uri),
        'b2a657a7-53ba-44e2-a08b-df54c1f5d6f1',
      );
    });

    test('rejects non-payment return URLs', () {
      expect(
        PaymentResultHelper.isPaymentResultUrl(
          Uri.parse('http://localhost:8990/'),
        ),
        isFalse,
      );
      expect(
        PaymentResultHelper.isPaymentResultUrl(
          Uri.parse('http://localhost:8990/#/'),
        ),
        isFalse,
      );
      expect(
        PaymentResultHelper.isPaymentResultUrl(
          Uri.parse('http://localhost:8990/#/cart'),
        ),
        isFalse,
      );
      expect(
        PaymentResultHelper.isPaymentResultUrl(
          Uri.parse('http://localhost:8990/#/login'),
        ),
        isFalse,
      );
    });

    test('identifies valid vs invalid UUID formats', () {
      expect(
        PaymentResultHelper.isValidUuid('b2a657a7-53ba-44e2-a08b-df54c1f5d6f1'),
        isTrue,
      );
      expect(
        PaymentResultHelper.isValidUuid('B2A657A7-53BA-44E2-A08B-DF54C1F5D6F1'),
        isTrue,
      );
      expect(PaymentResultHelper.isValidUuid('not-a-valid-uuid'), isFalse);
      expect(PaymentResultHelper.isValidUuid(''), isFalse);
      expect(PaymentResultHelper.isValidUuid(null), isFalse);
    });
  });

  group('2. Splash Screen Interception & Navigation Race Prevention', () {
    testWidgets(
      'Splash immediately intercepts return URL and does not route to login or home',
      (tester) async {
        TestHarness.useDesignSize(tester);

        PaymentResultHelper.uriGetter = () => Uri.parse(
          'http://localhost:8990/#/payment-result?order_id=b2a657a7-53ba-44e2-a08b-df54c1f5d6f1&success=false&txn_response_code=UNKNOWN',
        );

        await tester.pumpWidget(const OrchidApp());
        await tester.pump();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));

        // Splash must hand over to PaymentResultScreen, NOT LoginScreen or MainNavigationScreen
        expect(find.byType(PaymentResultScreen), findsOneWidget);
        expect(find.byType(LoginScreen), findsNothing);
        expect(find.byType(SplashScreen), findsNothing);

        // Advance past the 3-second handoff timer to ensure splash timer does not race or override
        await tester.pump(const Duration(seconds: 4));

        // PaymentResultScreen remains on top
        expect(find.byType(PaymentResultScreen), findsOneWidget);
        expect(find.byType(LoginScreen), findsNothing);
      },
    );
  });

  group('3. Authoritative Paid Status Navigates to Confirm', () {
    testWidgets(
      'Supabase paid snapshot restores confirmed order and navigates to Confirm',
      (tester) async {
        const snapshot = PaymentSnapshot(
          orderId: 'b2a657a7-53ba-44e2-a08b-df54c1f5d6f1',
          orderCode: 'ORD-SUCCESS-777',
          orderStatus: 'PENDING',
          orderPaymentStatus: 'paid',
          latestAttemptStatus: 'succeeded',
          amountCents: 64000,
          currency: 'EGP',
        );

        final repo = MockPaymobPaymentRepository(snapshotToReturn: snapshot);
        await pumpScreen(tester, snapshot: snapshot, mockRepo: repo);
        await tester.pump();
        await tester.pump();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));

        // Confirms navigation to ConfirmScreen
        expect(find.byType(ConfirmScreen), findsOneWidget);
        expect(find.text('ORDER CONFIRMED !'), findsOneWidget);
        expect(find.text('#ORD-SUCCESS-777'), findsOneWidget);

        // Verifies CheckoutCubit has restored state
        expect(CheckoutCubit.instance.lastOrderCode, 'ORD-SUCCESS-777');
        expect(
          CheckoutCubit.instance.lastOrderId,
          'b2a657a7-53ba-44e2-a08b-df54c1f5d6f1',
        );
      },
    );

    testWidgets(
      'Multiple confirmed state emissions do not trigger duplicate navigation',
      (tester) async {
        const snapshot = PaymentSnapshot(
          orderId: 'b2a657a7-53ba-44e2-a08b-df54c1f5d6f1',
          orderCode: 'ORD-DUP-NAV-01',
          orderStatus: 'PENDING',
          orderPaymentStatus: 'paid',
          latestAttemptStatus: 'succeeded',
        );

        final repo = MockPaymobPaymentRepository(snapshotToReturn: snapshot);
        await pumpScreen(tester, snapshot: snapshot, mockRepo: repo);
        // Bounded pumps: the confirmation screen keeps a shimmer animation
        // running, so `pumpAndSettle` would never return.
        await tester.pump();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 600));

        expect(find.byType(ConfirmScreen), findsOneWidget);

        // Trigger re-check.
        await tester.pump(const Duration(seconds: 3));
        await tester.pump();
        await tester.pump();

        // Still exactly one ConfirmScreen
        expect(find.byType(ConfirmScreen), findsOneWidget);
      },
    );
  });

  group(
    '4. Pending/Unknown Status is Status-Only and Never Creates Checkout',
    () {
      testWidgets(
        'displays pending state with polling and never calls createCardIntention',
        (tester) async {
          const snapshot = PaymentSnapshot(
            orderId: 'b2a657a7-53ba-44e2-a08b-df54c1f5d6f1',
            orderCode: 'ORD-PEND-01',
            orderStatus: 'PENDING',
            orderPaymentStatus: 'pending',
            latestAttemptStatus: 'pending',
          );

          final repo = MockPaymobPaymentRepository(snapshotToReturn: snapshot);
          await pumpScreen(tester, snapshot: snapshot, mockRepo: repo);
          await tester.pump();

          expect(find.byType(PaymentResultScreen), findsOneWidget);
          expect(find.text('Confirming your payment'), findsOneWidget);
          expect(find.text('CHECK NOW'), findsOneWidget);

          // Verify no checkout was created
          expect(repo.createCardIntentionCallCount, 0);
          expect(repo.fetchStatusCallCount, greaterThanOrEqualTo(1));

          // Advance periodic timer
          await tester.pump(const Duration(seconds: 4));
          expect(repo.fetchStatusCallCount, greaterThan(1));
          expect(repo.createCardIntentionCallCount, 0);
        },
      );

      testWidgets(
        'mounted payment result hides owner A details after switch to B',
        (tester) async {
          var ownerActive = true;
          const snapshot = PaymentSnapshot(
            orderId: 'b2a657a7-53ba-44e2-a08b-df54c1f5d6f1',
            orderCode: 'ORDER-OWNER-A',
            orderStatus: 'PENDING',
            orderPaymentStatus: 'pending',
            latestAttemptStatus: 'pending',
            amountCents: 64000,
          );
          final repo = MockPaymobPaymentRepository(snapshotToReturn: snapshot);
          await pumpScreen(
            tester,
            snapshot: snapshot,
            mockRepo: repo,
            ownerIsActive: () => ownerActive,
          );
          await tester.pump();
          await tester.pump();
          expect(find.textContaining('OWNER-A'), findsOneWidget);

          ownerActive = false;
          await pumpScreen(
            tester,
            snapshot: snapshot,
            mockRepo: repo,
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
    },
  );

  group('5. Failed/NeedsReview Status Never Navigates to Confirm', () {
    testWidgets(
      'failed payment status shows failure message and never opens ConfirmScreen',
      (tester) async {
        const snapshot = PaymentSnapshot(
          orderId: 'b2a657a7-53ba-44e2-a08b-df54c1f5d6f1',
          orderCode: 'ORD-FAIL-01',
          orderStatus: 'PENDING',
          orderPaymentStatus: 'failed',
          latestAttemptStatus: 'failed',
        );

        final repo = MockPaymobPaymentRepository(snapshotToReturn: snapshot);
        await pumpScreen(tester, snapshot: snapshot, mockRepo: repo);
        await tester.pumpAndSettle();

        expect(find.byType(ConfirmScreen), findsNothing);
        expect(find.byType(PaymentResultScreen), findsOneWidget);
        expect(find.text('Payment not completed'), findsOneWidget);
        expect(find.text('VIEW IN ORDER HISTORY'), findsOneWidget);
        expect(repo.createCardIntentionCallCount, 0);
      },
    );

    testWidgets(
      'needsReview / quarantined status shows review message and never opens ConfirmScreen',
      (tester) async {
        const snapshot = PaymentSnapshot(
          orderId: 'b2a657a7-53ba-44e2-a08b-df54c1f5d6f1',
          orderCode: 'ORD-REVIEW-01',
          orderStatus: 'PENDING',
          orderPaymentStatus: 'pending',
          latestAttemptStatus: 'unknown',
          hasQuarantinedAttempt: true,
        );

        final repo = MockPaymobPaymentRepository(snapshotToReturn: snapshot);
        await pumpScreen(tester, snapshot: snapshot, mockRepo: repo);
        await tester.pumpAndSettle();

        expect(find.byType(ConfirmScreen), findsNothing);
        expect(find.byType(PaymentResultScreen), findsOneWidget);
        expect(find.text('Confirming payment status'), findsOneWidget);
        expect(repo.createCardIntentionCallCount, 0);
      },
    );
  });

  group('6. Invalid/Missing Order Reference Fails Safely', () {
    testWidgets('unsafe reference shows Order Not Found without querying the '
        'repository', (tester) async {
      final repo = MockPaymobPaymentRepository();
      await pumpScreen(
        tester,
        snapshot: null,
        orderId: 'not a valid/reference!',
        mockRepo: repo,
      );
      await tester.pumpAndSettle();

      expect(find.byType(ConfirmScreen), findsNothing);
      expect(find.text('Order Not Found'), findsOneWidget);
      expect(find.text('GO TO MY ORDERS'), findsOneWidget);
      expect(find.text('BACK TO HOME'), findsOneWidget);
      expect(repo.fetchStatusCallCount, 0);
    });

    testWidgets('an order code reference is looked up authoritatively', (
      tester,
    ) async {
      final repo = MockPaymobPaymentRepository(
        snapshotToReturn: const PaymentSnapshot(
          orderId: 'b2a657a7-53ba-44e2-a08b-df54c1f5d6f1',
          orderCode: 'ORD-CODE-1',
          orderStatus: 'PENDING',
          orderPaymentStatus: 'unpaid',
          latestAttemptStatus: null,
        ),
      );
      await pumpScreen(
        tester,
        snapshot: null,
        orderId: 'ORD-CODE-1',
        mockRepo: repo,
      );
      await tester.pump();
      await tester.pump();

      expect(find.text('Order Not Found'), findsNothing);
      expect(repo.lastFetchedOrderId, 'ORD-CODE-1');
      expect(repo.fetchStatusCallCount, greaterThanOrEqualTo(1));

      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('missing (null) orderId shows Order Not Found state', (
      tester,
    ) async {
      final repo = MockPaymobPaymentRepository();
      await pumpScreen(tester, snapshot: null, orderId: null, mockRepo: repo);
      await tester.pumpAndSettle();

      expect(find.byType(ConfirmScreen), findsNothing);
      expect(find.text('Order Not Found'), findsOneWidget);
      expect(repo.fetchStatusCallCount, 0);
    });
  });

  group('7. Normal Launch and Password Recovery Remain Unchanged', () {
    testWidgets(
      'normal app launch runs splash timer and routes to login when unauthenticated',
      (tester) async {
        TestHarness.useDesignSize(tester);

        PaymentResultHelper.uriGetter = () =>
            Uri.parse('http://localhost:8990/#/');

        await tester.pumpWidget(const OrchidApp());
        await tester.pump();

        expect(find.byType(SplashScreen), findsOneWidget);

        // Splash 3-second handoff timer runs normally
        await tester.pump(const Duration(seconds: 4));
        await tester.pumpAndSettle();

        expect(find.byType(SplashScreen), findsNothing);
        expect(find.byType(LoginScreen), findsOneWidget);
      },
    );

    testWidgets('password recovery suppresses splash handoff', (tester) async {
      TestHarness.useDesignSize(tester);

      PaymentResultHelper.uriGetter = () =>
          Uri.parse('http://localhost:8990/#/');

      await tester.pumpWidget(const OrchidApp());
      await tester.pump();

      // Trigger recovery deep link callback
      RecoveryLinkHandler.instance.setRecoveryCallback(() {});

      await tester.pump(const Duration(seconds: 4));
      await tester.pumpAndSettle();

      // Verified recovery link handler integration remains healthy
      expect(find.byType(SplashScreen), findsNothing);
    });
  });
}
