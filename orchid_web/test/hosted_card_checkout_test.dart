import 'package:flutter/material.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ORCHID/core/router/app_routes.dart';
import 'package:ORCHID/features/payment/cubit/paymob_payment_cubit.dart';
import 'package:ORCHID/features/payment/data/paymob_checkout_launcher.dart';
import 'package:ORCHID/features/payment/data/paymob_payment_repository.dart';
import 'package:ORCHID/features/payment/models/paymob_payment.dart';
import 'package:ORCHID/features/payment/view/screens/payment_pending_screen.dart';
import 'package:ORCHID/features/payment/view/widgets/payment_pending/embedded_card_checkout.dart';
import 'package:ORCHID/features/payment/view/widgets/payment_pending/payment_pending_actions.dart';
import 'package:ORCHID/features/payment/view/widgets/payment_pending/payment_pending_args.dart';
import 'package:ORCHID/features/payment/view/widgets/payment_pending/pending_panel.dart';

import 'helpers/test_harness.dart';

class _FakeRepository extends PaymobPaymentRepository {
  _FakeRepository({
    this.checkoutToReturn,
    this.statusToReturn,
  });

  PaymentCheckout? checkoutToReturn;
  PaymentSnapshot? statusToReturn;
  int createCalls = 0;
  int statusCalls = 0;
  String? lastCreatedOrderId;
  void Function(String orderId)? onCreate;

  @override
  Future<PaymentCheckout> createCheckout(String orderId, {String? walletPhone}) async {
    createCalls += 1;
    lastCreatedOrderId = orderId;
    onCreate?.call(orderId);
    return checkoutToReturn ??
        PaymentCheckout(
          attemptId: 'attempt-card-1',
          orderId: orderId,
          checkoutUrl:
              'https://accept.paymob.com/unifiedcheckout/'
              '?publicKey=pk_test_123&clientSecret=csk_test_456',
          amountCents: 15000,
          currency: 'EGP',
          reused: false,
        );
  }

  @override
  Future<PaymentSnapshot> fetchStatus(String orderId) async {
    statusCalls += 1;
    return statusToReturn ??
        const PaymentSnapshot(
          orderStatus: 'PENDING',
          orderPaymentStatus: 'unpaid',
          latestAttemptStatus: null,
          orderCode: 'ORD-100',
          amountCents: 15000,
          currency: 'EGP',
        );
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

  Future<void> pumpScreen(
    WidgetTester tester, {
    required PaymobPaymentCubit cubit,
    PaymentPendingArgs? args,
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
                builder: (_) => const Scaffold(
                  body: Text('CONFIRMATION_SCREEN_REACHED'),
                ),
              );
            }
            return null;
          },
        ),
        child: PaymentPendingScreen(
          args: args ??
              const PaymentPendingArgs(
                orderId: '00000000-0000-0000-0000-000000000001',
                orderCode: 'ORD-100',
                paymentMethod: 'card',
                autoStart: true,
              ),
          cubit: cubit,
        ),
      ),
    );
    await tester.pump();
  }

  group('Web Paymob Card Hosted-Only Flow', () {
    testWidgets(
      'Card payment launches hosted checkout and never renders embedded Pixel UI',
      (tester) async {
        final launchedUrls = <String>[];
        paymobCheckoutLauncherOverride = (url) async {
          launchedUrls.add(url);
          return true;
        };

        final fakeRepo = _FakeRepository(
          checkoutToReturn: const PaymentCheckout(
            attemptId: 'att-1',
            orderId: '00000000-0000-0000-0000-000000000001',
            checkoutUrl:
                'https://accept.paymob.com/unifiedcheckout/'
                '?publicKey=pk_test_sample&clientSecret=csk_test_sample',
            amountCents: 15000,
            currency: 'EGP',
            reused: false,
          ),
          statusToReturn: const PaymentSnapshot(
            orderStatus: 'PENDING',
            orderPaymentStatus: 'unpaid',
            latestAttemptStatus: null,
            orderCode: 'ORD-100',
            amountCents: 15000,
            currency: 'EGP',
          ),
        );

        final cubit = PaymobPaymentCubit(repository: fakeRepo);

        await pumpScreen(tester, cubit: cubit);

        // Allow post frame bootstrap to run
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        // 1. Verify launchPaymobCheckout was called with the exact backend URL
        expect(launchedUrls, hasLength(1));
        expect(
          launchedUrls.first,
          'https://accept.paymob.com/unifiedcheckout/'
          '?publicKey=pk_test_sample&clientSecret=csk_test_sample',
        );

        // 2. Verify EmbeddedCardCheckout is NEVER rendered
        expect(find.byType(EmbeddedCardCheckout), findsNothing);

        // 3. Verify PendingPanel and PaymentPendingActions are rendered
        expect(find.byType(PendingPanel), findsOneWidget);
        expect(find.byType(PaymentPendingActions), findsOneWidget);
        expect(find.text('Confirming your payment'), findsOneWidget);
        expect(find.text('REOPEN PAYMENT PAGE'), findsOneWidget);
      },
    );

    testWidgets(
      'Polling continues while awaiting payment without re-launching checkout',
      (tester) async {
        final launchedUrls = <String>[];
        paymobCheckoutLauncherOverride = (url) async {
          launchedUrls.add(url);
          return true;
        };

        final fakeRepo = _FakeRepository(
          statusToReturn: const PaymentSnapshot(
            orderStatus: 'PENDING',
            orderPaymentStatus: 'unpaid',
            latestAttemptStatus: null,
            orderCode: 'ORD-100',
            amountCents: 15000,
            currency: 'EGP',
          ),
        );

        final cubit = PaymobPaymentCubit(repository: fakeRepo);

        await pumpScreen(tester, cubit: cubit);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        // Initial bootstrap fetchStatus + start createCheckout
        final initialStatusCalls = fakeRepo.statusCalls;
        expect(initialStatusCalls, greaterThanOrEqualTo(1));
        expect(fakeRepo.createCalls, 1);
        expect(launchedUrls, hasLength(1));

        // Advance 3 seconds for next poll interval
        await tester.pump(const Duration(seconds: 3));
        expect(fakeRepo.statusCalls, greaterThan(initialStatusCalls));
        // Ensure createCheckout is NOT called again
        expect(fakeRepo.createCalls, 1);
        expect(launchedUrls, hasLength(1));
      },
    );

    testWidgets(
      'Navigates to confirmation screen only after backend reports paid status',
      (tester) async {
        paymobCheckoutLauncherOverride = (url) async => true;

        final fakeRepo = _FakeRepository();
        fakeRepo.checkoutToReturn = const PaymentCheckout(
          attemptId: 'att-1',
          orderId: '00000000-0000-0000-0000-000000000001',
          checkoutUrl: 'https://accept.paymob.com/unifiedcheckout/?pk=test',
          amountCents: 15000,
          currency: 'EGP',
          reused: false,
        );

        final cubit = PaymobPaymentCubit(repository: fakeRepo);

        await pumpScreen(tester, cubit: cubit);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        // Initially unpaid, screen stays on PaymentPendingScreen
        expect(find.text('CONFIRMATION_SCREEN_REACHED'), findsNothing);
        expect(find.byType(PaymentPendingScreen), findsOneWidget);

        // Update fake repo to return paid order on subsequent poll
        fakeRepo.statusToReturn = const PaymentSnapshot(
          orderStatus: 'PROCESSING',
          orderPaymentStatus: 'paid',
          latestAttemptStatus: 'succeeded',
          orderCode: 'ORD-100',
          amountCents: 15000,
          currency: 'EGP',
        );

        // Trigger next poll
        await tester.pump(const Duration(seconds: 3));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        // Navigates to confirmation
        expect(find.text('CONFIRMATION_SCREEN_REACHED'), findsOneWidget);
      },
    );

    testWidgets(
      'Resuming an existing pending checkout reuses stored checkout URL without auto-popup or second createCheckout',
      (tester) async {
        final launchedUrls = <String>[];
        paymobCheckoutLauncherOverride = (url) async {
          launchedUrls.add(url);
          return true;
        };

        const existingCheckoutUrl =
            'https://accept.paymob.com/unifiedcheckout/?existing=session-123';

        final fakeRepo = _FakeRepository(
          statusToReturn: const PaymentSnapshot(
            orderStatus: 'PENDING',
            orderPaymentStatus: 'pending',
            latestAttemptStatus: 'pending',
            latestAttemptCheckoutUrl: existingCheckoutUrl,
            orderCode: 'ORD-100',
            amountCents: 15000,
            currency: 'EGP',
          ),
        );

        final cubit = PaymobPaymentCubit(repository: fakeRepo);

        await pumpScreen(tester, cubit: cubit);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        // 1. On bootstrap with pending attempt, it must NOT auto-launch popup
        expect(launchedUrls, isEmpty);
        // 2. It must NOT call createCheckout (no second checkout attempt)
        expect(fakeRepo.createCalls, 0);

        // 3. User taps "REOPEN PAYMENT PAGE"
        final reopenButton = find.text('REOPEN PAYMENT PAGE');
        expect(reopenButton, findsOneWidget);
        await tester.tap(reopenButton);
        await tester.pump();

        // 4. Verifies launch was invoked with the existing stored checkout URL
        expect(launchedUrls, hasLength(1));
        expect(launchedUrls.first, existingCheckoutUrl);
        // 5. Still zero calls to createCheckout
        expect(fakeRepo.createCalls, 0);
      },
    );

    testWidgets(
      'Launch failure surfaces error message and keeps reopen action available',
      (tester) async {
        // Simulate popup blocked / launch failed
        paymobCheckoutLauncherOverride = (url) async => false;

        final fakeRepo = _FakeRepository(
          checkoutToReturn: const PaymentCheckout(
            attemptId: 'att-1',
            orderId: '00000000-0000-0000-0000-000000000001',
            checkoutUrl: 'https://accept.paymob.com/unifiedcheckout/?pk=test',
            amountCents: 15000,
            currency: 'EGP',
            reused: false,
          ),
          statusToReturn: const PaymentSnapshot(
            orderStatus: 'PENDING',
            orderPaymentStatus: 'unpaid',
            latestAttemptStatus: null,
            orderCode: 'ORD-100',
            amountCents: 15000,
            currency: 'EGP',
          ),
        );

        final cubit = PaymobPaymentCubit(repository: fakeRepo);

        await pumpScreen(tester, cubit: cubit);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        // Screen remains usable
        expect(find.byType(PaymentPendingScreen), findsOneWidget);
        // Reopen button is present
        expect(find.text('REOPEN PAYMENT PAGE'), findsOneWidget);
        // Launch failure message is emitted to cubit state
        expect(
          cubit.state.message,
          'The payment page could not be opened. Tap "Reopen payment page" to try again.',
        );
      },
    );
  });

  group('PAY NOW / Terminal Unpaid Failed Card Retry', () {
    testWidgets(
      'terminal unpaid failed card order triggers a fresh checkout once after bootstrap',
      (tester) async {
        final launchedUrls = <String>[];
        paymobCheckoutLauncherOverride = (url) async {
          launchedUrls.add(url);
          return true;
        };

        final fakeRepo = _FakeRepository(
          checkoutToReturn: const PaymentCheckout(
            attemptId: 'att-card-retry',
            orderId: '00000000-0000-0000-0000-000000000001',
            checkoutUrl:
                'https://accept.paymob.com/unifiedcheckout/?retry=session-fresh',
            amountCents: 15000,
            currency: 'EGP',
            reused: false,
          ),
          statusToReturn: const PaymentSnapshot(
            orderStatus: 'PENDING',
            orderPaymentStatus: 'failed',
            latestAttemptStatus: 'failed',
            orderCode: 'ORD-100',
            amountCents: 15000,
            currency: 'EGP',
          ),
        );

        // When a new attempt is created, the server payment status transitions to pending
        fakeRepo.onCreate = (orderId) {
          fakeRepo.statusToReturn = const PaymentSnapshot(
            orderStatus: 'PENDING',
            orderPaymentStatus: 'pending',
            latestAttemptStatus: 'created',
            orderCode: 'ORD-100',
            amountCents: 15000,
            currency: 'EGP',
          );
        };

        final cubit = PaymobPaymentCubit(repository: fakeRepo);

        await pumpScreen(
          tester,
          cubit: cubit,
          args: const PaymentPendingArgs(
            orderId: '00000000-0000-0000-0000-000000000001',
            orderCode: 'ORD-100',
            paymentMethod: 'card',
            autoStart: true,
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        // 1. Definitively failed terminal unpaid card order must trigger a fresh checkout
        expect(fakeRepo.createCalls, 1);
        expect(fakeRepo.lastCreatedOrderId, '00000000-0000-0000-0000-000000000001');

        // 2. The new checkout URL is launched
        expect(launchedUrls, hasLength(1));
        expect(
          launchedUrls.first,
          'https://accept.paymob.com/unifiedcheckout/?retry=session-fresh',
        );

        // 3. UI stays on pending status and shows action buttons
        expect(find.byType(PaymentPendingScreen), findsOneWidget);
        expect(find.text('REOPEN PAYMENT PAGE'), findsOneWidget);
      },
    );

    testWidgets(
      'failed latest attempt with order payment status still pending does not trigger a new checkout',
      (tester) async {
        final launchedUrls = <String>[];
        paymobCheckoutLauncherOverride = (url) async {
          launchedUrls.add(url);
          return true;
        };

        final fakeRepo = _FakeRepository(
          statusToReturn: const PaymentSnapshot(
            orderStatus: 'PENDING',
            orderPaymentStatus: 'pending',
            latestAttemptStatus: 'failed',
            orderCode: 'ORD-100',
            amountCents: 15000,
            currency: 'EGP',
          ),
        );

        final cubit = PaymobPaymentCubit(repository: fakeRepo);

        await pumpScreen(
          tester,
          cubit: cubit,
          args: const PaymentPendingArgs(
            orderId: '00000000-0000-0000-0000-000000000001',
            orderCode: 'ORD-100',
            paymentMethod: 'card',
            autoStart: true,
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        // Must NOT trigger a new checkout attempt because order payment status is still pending
        expect(fakeRepo.createCalls, 0);
        expect(launchedUrls, isEmpty);
      },
    );

    testWidgets(
      'unknown/quarantined order does not trigger a new checkout',
      (tester) async {
        final launchedUrls = <String>[];
        paymobCheckoutLauncherOverride = (url) async {
          launchedUrls.add(url);
          return true;
        };

        final fakeRepo = _FakeRepository(
          statusToReturn: const PaymentSnapshot(
            orderStatus: 'PENDING',
            orderPaymentStatus: 'unpaid',
            latestAttemptStatus: 'unknown',
            orderCode: 'ORD-100',
            amountCents: 15000,
            currency: 'EGP',
          ),
        );

        final cubit = PaymobPaymentCubit(repository: fakeRepo);

        await pumpScreen(
          tester,
          cubit: cubit,
          args: const PaymentPendingArgs(
            orderId: '00000000-0000-0000-0000-000000000001',
            orderCode: 'ORD-100',
            paymentMethod: 'card',
            autoStart: true,
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        // Must NOT trigger a checkout; quarantined orders are protected
        expect(fakeRepo.createCalls, 0);
        expect(launchedUrls, isEmpty);
      },
    );

    testWidgets(
      'paid order does not trigger a new checkout',
      (tester) async {
        final launchedUrls = <String>[];
        paymobCheckoutLauncherOverride = (url) async {
          launchedUrls.add(url);
          return true;
        };

        final fakeRepo = _FakeRepository(
          statusToReturn: const PaymentSnapshot(
            orderStatus: 'PROCESSING',
            orderPaymentStatus: 'paid',
            latestAttemptStatus: 'succeeded',
            orderCode: 'ORD-100',
            amountCents: 15000,
            currency: 'EGP',
          ),
        );

        final cubit = PaymobPaymentCubit(repository: fakeRepo);

        await pumpScreen(
          tester,
          cubit: cubit,
          args: const PaymentPendingArgs(
            orderId: '00000000-0000-0000-0000-000000000001',
            orderCode: 'ORD-100',
            paymentMethod: 'card',
            autoStart: true,
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        // Must NOT trigger checkout for an already-paid order
        expect(fakeRepo.createCalls, 0);
        expect(launchedUrls, isEmpty);
      },
    );

    testWidgets(
      'canceled order does not trigger a new checkout',
      (tester) async {
        final launchedUrls = <String>[];
        paymobCheckoutLauncherOverride = (url) async {
          launchedUrls.add(url);
          return true;
        };

        final fakeRepo = _FakeRepository(
          statusToReturn: const PaymentSnapshot(
            orderStatus: 'CANCELED',
            orderPaymentStatus: 'failed',
            latestAttemptStatus: 'failed',
            orderCode: 'ORD-100',
            amountCents: 15000,
            currency: 'EGP',
          ),
        );

        final cubit = PaymobPaymentCubit(repository: fakeRepo);

        await pumpScreen(
          tester,
          cubit: cubit,
          args: const PaymentPendingArgs(
            orderId: '00000000-0000-0000-0000-000000000001',
            orderCode: 'ORD-100',
            paymentMethod: 'card',
            autoStart: true,
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        // Must NOT trigger checkout for a canceled order
        expect(fakeRepo.createCalls, 0);
        expect(launchedUrls, isEmpty);
      },
    );

    testWidgets(
      'failed wallet order does not trigger a new checkout',
      (tester) async {
        final launchedUrls = <String>[];
        paymobCheckoutLauncherOverride = (url) async {
          launchedUrls.add(url);
          return true;
        };

        final fakeRepo = _FakeRepository(
          statusToReturn: const PaymentSnapshot(
            orderStatus: 'PENDING',
            orderPaymentStatus: 'failed',
            latestAttemptStatus: 'failed',
            orderCode: 'ORD-100',
            amountCents: 15000,
            currency: 'EGP',
          ),
        );

        final cubit = PaymobPaymentCubit(repository: fakeRepo);

        await pumpScreen(
          tester,
          cubit: cubit,
          args: const PaymentPendingArgs(
            orderId: '00000000-0000-0000-0000-000000000001',
            orderCode: 'ORD-100',
            paymentMethod: 'wallet',
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        // Must NOT trigger checkout for failed wallet orders (scoped to card only)
        expect(fakeRepo.createCalls, 0);
        expect(launchedUrls, isEmpty);
      },
    );
  });
}
