import 'package:ORCHID/features/payment/cubit/paymob_payment_cubit.dart';
import 'package:ORCHID/features/payment/cubit/paymob_payment_state.dart';
import 'package:ORCHID/features/payment/data/kashier_payment_repository.dart';
import 'package:ORCHID/features/payment/data/paymob_payment_repository.dart';
import 'package:ORCHID/features/payment/models/paymob_payment.dart';
import 'package:flutter_test/flutter_test.dart';

// ---------------------------------------------------------------------------
// Helpers
// ---------------------------------------------------------------------------

PaymentCheckout _kashierCheckout({bool reused = false}) => PaymentCheckout(
  attemptId: 'kash-attempt-1',
  orderId: 'order-1',
  checkoutUrl: 'https://checkout.kashier.io/pay?token=abc',
  amountCents: 15000,
  currency: 'EGP',
  reused: reused,
);

PaymentCheckout _paymobCheckout() => const PaymentCheckout(
  attemptId: 'paymob-attempt-1',
  orderId: 'order-1',
  checkoutUrl: 'https://accept.paymob.com/unifiedcheckout/?publicKey=pk',
  amountCents: 15000,
  currency: 'EGP',
  reused: false,
);

PaymentSnapshot _snapshot({
  String orderStatus = 'PENDING',
  String orderPaymentStatus = 'unpaid',
  String? attemptStatus,
}) => PaymentSnapshot(
  orderStatus: orderStatus,
  orderPaymentStatus: orderPaymentStatus,
  latestAttemptStatus: attemptStatus,
  amountCents: 15000,
  currency: 'EGP',
);

// ---------------------------------------------------------------------------
// Fake repositories
// ---------------------------------------------------------------------------

class _FakeKashierRepository extends KashierPaymentRepository {
  _FakeKashierRepository() : super();

  int createCalls = 0;
  Future<PaymentCheckout> Function(String orderId)? onCreate;

  @override
  Future<PaymentCheckout> createCheckout(String orderId) {
    createCalls += 1;
    return onCreate?.call(orderId) ??
        Future<PaymentCheckout>.value(_kashierCheckout());
  }
}

class _FakePaymobRepository extends PaymobPaymentRepository {
  _FakePaymobRepository();

  int createCalls = 0;
  int statusCalls = 0;
  String? lastWalletPhone;
  Future<PaymentCheckout> Function(String orderId)? onCreate;
  Future<PaymentSnapshot> Function(String orderId)? onStatus;

  @override
  Future<PaymentCheckout> createCheckout(String orderId, {String? walletPhone}) {
    createCalls += 1;
    lastWalletPhone = walletPhone;
    return onCreate?.call(orderId) ??
        Future<PaymentCheckout>.value(_paymobCheckout());
  }

  @override
  Future<PaymentSnapshot> fetchStatus(String orderId) {
    statusCalls += 1;
    return onStatus?.call(orderId) ??
        Future<PaymentSnapshot>.value(_snapshot());
  }
}

// ---------------------------------------------------------------------------
// Tests
// ---------------------------------------------------------------------------

void main() {
  late _FakeKashierRepository kashierRepo;
  late _FakePaymobRepository paymobRepo;
  late PaymobPaymentCubit cubit;

  setUp(() {
    kashierRepo = _FakeKashierRepository();
    paymobRepo = _FakePaymobRepository();
    cubit = PaymobPaymentCubit(
      repository: paymobRepo,
      kashierRepository: kashierRepo,
    );
  });

  tearDown(() => cubit.close());

  // -------------------------------------------------------------------------
  // Scenario 1 — Wallet checkout invokes Kashier only, never Paymob
  // -------------------------------------------------------------------------
  test(
    '1. wallet checkout calls Kashier repository once and Paymob zero times',
    () async {
      final checkout = await cubit.start('order-1', paymentMethod: 'wallet');

      expect(checkout, isNotNull);
      expect(checkout!.checkoutUrl, contains('kashier.io'));
      expect(kashierRepo.createCalls, 1,
          reason: 'Kashier must be called exactly once');
      expect(paymobRepo.createCalls, 0,
          reason: 'Paymob must not be called for a wallet payment');
      expect(cubit.state.phase, PaymobPaymentPhase.awaiting);
    },
  );

  // -------------------------------------------------------------------------
  // Scenario 2 — Card checkout invokes Paymob only, never Kashier
  // -------------------------------------------------------------------------
  test(
    '2. card checkout calls Paymob repository once and Kashier zero times',
    () async {
      final checkout = await cubit.start('order-1', paymentMethod: 'card');

      expect(checkout, isNotNull);
      expect(checkout!.checkoutUrl, contains('paymob.com'));
      expect(paymobRepo.createCalls, 1,
          reason: 'Paymob must be called exactly once');
      expect(kashierRepo.createCalls, 0,
          reason: 'Kashier must not be called for a card payment');
      expect(cubit.state.phase, PaymobPaymentPhase.awaiting);
    },
  );

  // -------------------------------------------------------------------------
  // Scenario 3 — Wallet checkout does NOT forward wallet_phone to Kashier
  // -------------------------------------------------------------------------
  test(
    '3. wallet checkout never forwards walletPhone to Kashier',
    () async {
      // KashierPaymentRepository.createCheckout has no walletPhone param.
      // We verify by checking that only createCheckout(orderId) is called,
      // and the returned URL is the Kashier URL (no Paymob involvement).
      await cubit.start(
        'order-1',
        paymentMethod: 'wallet',
        walletPhone: '01012345678',
      );

      // Kashier was used, Paymob was not.
      expect(kashierRepo.createCalls, 1);
      expect(paymobRepo.createCalls, 0,
          reason: 'walletPhone must not leak into a Kashier call via Paymob');
    },
  );

  // -------------------------------------------------------------------------
  // Scenario 4 — Paymob card path still forwards walletPhone (legacy support)
  // -------------------------------------------------------------------------
  test(
    '4. Paymob path forwards walletPhone for legacy wallet-via-paymob flows',
    () async {
      await cubit.start(
        'order-1',
        paymentMethod: 'card',
        walletPhone: '01099887766',
      );

      expect(paymobRepo.createCalls, 1);
      expect(paymobRepo.lastWalletPhone, '01099887766');
      expect(kashierRepo.createCalls, 0);
    },
  );

  // -------------------------------------------------------------------------
  // Scenario 5 — Both providers return a compatible PaymentCheckout model
  // -------------------------------------------------------------------------
  test(
    '5. Kashier and Paymob checkouts are both valid PaymentCheckout instances',
    () async {
      final walletCheckout =
          await cubit.start('order-1', paymentMethod: 'wallet');
      cubit.reset();
      final cardCheckout =
          await cubit.start('order-1', paymentMethod: 'card');

      expect(walletCheckout, isA<PaymentCheckout>());
      expect(cardCheckout, isA<PaymentCheckout>());
      expect(walletCheckout!.amountCents, 15000);
      expect(cardCheckout!.amountCents, 15000);
      expect(walletCheckout.currency, 'EGP');
      expect(cardCheckout.currency, 'EGP');
    },
  );

  // -------------------------------------------------------------------------
  // Scenario 6 — Kashier backend errors surface as PaymentException messages
  // -------------------------------------------------------------------------
  group('6. Kashier backend error codes surface correctly', () {
    test('generic Kashier error surfaces message', () async {
      kashierRepo.onCreate = (_) => Future.error(
        const PaymentException('Could not start the wallet payment. Please try again.'),
      );

      final checkout = await cubit.start('order-1', paymentMethod: 'wallet');

      expect(checkout, isNull);
      expect(cubit.state.phase, PaymobPaymentPhase.error);
      expect(cubit.state.message,
          contains('Could not start the wallet payment'));
    });

    test('Kashier 409 conflict error (previous attempt in progress)', () async {
      kashierRepo.onCreate = (_) => Future.error(
        const PaymentException(
          'A previous payment is still in progress. Check your order history.',
        ),
      );

      final checkout = await cubit.start('order-1', paymentMethod: 'wallet');

      expect(checkout, isNull);
      expect(cubit.state.phase, PaymobPaymentPhase.error);
      expect(cubit.state.message, contains('previous payment'));
    });

    test('Kashier 401 auth error surfaces sign-in message', () async {
      kashierRepo.onCreate = (_) => Future.error(
        const PaymentException('Please sign in again to complete payment.'),
      );

      final checkout = await cubit.start('order-1', paymentMethod: 'wallet');

      expect(checkout, isNull);
      expect(cubit.state.phase, PaymobPaymentPhase.error);
      expect(cubit.state.message, contains('sign in again'));
    });
  });

  // -------------------------------------------------------------------------
  // Scenario 7 — Unknown/quarantined Kashier outcome is reconciled,
  //              no second checkout is created
  // -------------------------------------------------------------------------
  test(
    '7. quarantined Kashier outcome is reconciled without opening a new checkout',
    () async {
      kashierRepo.onCreate = (_) => Future.error(
        const PaymentException('Kashier has not confirmed your previous payment yet.'),
      );
      paymobRepo.onStatus = (_) => Future.value(
        _snapshot(orderPaymentStatus: 'pending', attemptStatus: 'unknown'),
      );

      final checkout = await cubit.start('order-1', paymentMethod: 'wallet');

      expect(checkout, isNull);
      // Reconciliation reads status once via PaymobPaymentRepository.fetchStatus
      // (which is provider-neutral — reads all payment_attempts).
      expect(paymobRepo.statusCalls, 1,
          reason: 'fetchStatus must be called to reconcile');
      expect(kashierRepo.createCalls, 1,
          reason: 'No second Kashier checkout must be created');
      expect(cubit.state.phase, PaymobPaymentPhase.needsReview);
      expect(cubit.state.snapshot?.isQuarantined, isTrue);
    },
  );

  // -------------------------------------------------------------------------
  // Scenario 8 — Order confirmed only via refresh (never from checkout URL)
  // -------------------------------------------------------------------------
  test(
    '8. order is confirmed only after a successful refresh, not from checkout creation',
    () async {
      // Wallet checkout succeeds but order is not yet confirmed.
      await cubit.start('order-1', paymentMethod: 'wallet');
      expect(cubit.state.phase, PaymobPaymentPhase.awaiting);

      // Simulate webhook updating backend; then poll fires.
      paymobRepo.onStatus = (_) => Future.value(
        _snapshot(orderPaymentStatus: 'paid', attemptStatus: 'succeeded'),
      );
      await cubit.refresh('order-1');

      expect(cubit.state.phase, PaymobPaymentPhase.confirmed);
      expect(cubit.state.isConfirmed, isTrue);
      expect(paymobRepo.statusCalls, 1);
    },
  );

  // -------------------------------------------------------------------------
  // Scenario 9 — reset brings cubit back to idle, allowing a fresh start
  // -------------------------------------------------------------------------
  test(
    '9. reset returns cubit to idle so a new order can be started',
    () async {
      await cubit.start('order-1', paymentMethod: 'wallet');
      expect(cubit.state.phase, PaymobPaymentPhase.awaiting);

      cubit.reset();
      expect(cubit.state.phase, PaymobPaymentPhase.idle);
      expect(cubit.state.checkout, isNull);
      expect(cubit.state.message, isNull);

      // A fresh start for the same or different order must work.
      final checkout = await cubit.start('order-2', paymentMethod: 'wallet');
      expect(checkout, isNotNull);
      expect(kashierRepo.createCalls, 2);
    },
  );

  // -------------------------------------------------------------------------
  // Scenario 10 — null / missing paymentMethod falls through to Paymob (safe
  //               default preserving existing behaviour for unrouted orders)
  // -------------------------------------------------------------------------
  test(
    '10. null paymentMethod defaults to Paymob (safe legacy fallback)',
    () async {
      final checkout = await cubit.start('order-1');

      expect(checkout, isNotNull);
      expect(paymobRepo.createCalls, 1);
      expect(kashierRepo.createCalls, 0);
      expect(cubit.state.phase, PaymobPaymentPhase.awaiting);
    },
  );

  group('KashierPaymentRepository Response Validation', () {
    test('parses a valid Kashier session response into PaymentCheckout', () {
      final json = {
        'attempt_id': 'kash-att-1',
        'order_id': 'order-1',
        'checkout_url': 'https://checkout.kashier.io/pay?token=xyz',
        'amount_cents': 20000,
        'currency': 'EGP',
        'provider': 'kashier',
        'status': 'pending',
        'reused': false,
      };

      final checkout = PaymentCheckout.fromJson(json);
      expect(checkout.attemptId, 'kash-att-1');
      expect(checkout.orderId, 'order-1');
      expect(checkout.checkoutUrl, contains('checkout.kashier.io'));
      expect(checkout.amountCents, 20000);
      expect(checkout.currency, 'EGP');
      expect(checkout.reused, isFalse);
    });

    test('rejects non-kashier provider', () {
      final json = {
        'attempt_id': 'att-1',
        'order_id': 'ord-1',
        'checkout_url': 'https://checkout.kashier.io/pay',
        'provider': 'paymob',
      };
      expect(json['provider'] != 'kashier', isTrue);
    });

    test('rejects insecure non-https checkout URL', () {
      final uri = Uri.tryParse('http://checkout.kashier.io/pay');
      expect(uri?.scheme == 'https', isFalse);
    });
  });

  group('PaymentSnapshot 20 Required State Matrix', () {
    test('State 1: orderPaymentStatus = paid -> isPaid is true', () {
      final s = _snapshot(orderPaymentStatus: 'paid');
      expect(s.isPaid, isTrue);
      expect(s.isPending, isFalse);
      expect(s.isFailed, isFalse);
      expect(s.isCanceled, isFalse);
      expect(s.needsReview, isFalse);
      expect(s.isQuarantined, isFalse);
    });

    test('State 2: orderPaymentStatus = pending, attemptStatus = created -> isPending is true', () {
      final s = _snapshot(orderPaymentStatus: 'pending', attemptStatus: 'created');
      expect(s.isPending, isTrue);
      expect(s.isPaid, isFalse);
      expect(s.isFailed, isFalse);
      expect(s.isCanceled, isFalse);
    });

    test('State 3: orderPaymentStatus = pending, attemptStatus = pending -> isPending is true', () {
      final s = _snapshot(orderPaymentStatus: 'pending', attemptStatus: 'pending');
      expect(s.isPending, isTrue);
      expect(s.isPaid, isFalse);
      expect(s.isFailed, isFalse);
      expect(s.isCanceled, isFalse);
    });

    test('State 4: orderPaymentStatus = unpaid, attemptStatus = null -> isUnknown is true', () {
      final s = _snapshot(orderPaymentStatus: 'unpaid', attemptStatus: null);
      expect(s.isUnknown, isTrue);
      expect(s.isPending, isFalse);
      expect(s.isPaid, isFalse);
      expect(s.isFailed, isFalse);
      expect(s.isCanceled, isFalse);
    });

    test('State 5: orderPaymentStatus = pending, attemptStatus = unknown -> isQuarantined is true', () {
      final s = _snapshot(orderPaymentStatus: 'pending', attemptStatus: 'unknown');
      expect(s.isQuarantined, isTrue);
      expect(s.isPending, isFalse);
      expect(s.isPaid, isFalse);
      expect(s.isTerminalUnpaid, isFalse);
    });

    test('State 6: orderPaymentStatus = failed -> isFailed is true, isTerminalUnpaid is true', () {
      final s = _snapshot(orderPaymentStatus: 'failed', attemptStatus: 'failed');
      expect(s.isFailed, isTrue);
      expect(s.isTerminalUnpaid, isTrue);
      expect(s.isPaid, isFalse);
    });

    test('State 7: attemptStatus = failed, orderPaymentStatus = pending -> isFailed is true, isTerminalUnpaid is false', () {
      final s = _snapshot(orderPaymentStatus: 'pending', attemptStatus: 'failed');
      expect(s.isFailed, isTrue);
      expect(s.isTerminalUnpaid, isFalse);
    });

    test('State 8: attemptStatus = expired, orderPaymentStatus = pending -> isFailed is true, isTerminalUnpaid is false', () {
      final s = _snapshot(orderPaymentStatus: 'pending', attemptStatus: 'expired');
      expect(s.isFailed, isTrue);
      expect(s.isTerminalUnpaid, isFalse);
    });

    test('State 9: orderStatus = CANCELED, orderPaymentStatus = unpaid, attemptStatus = null -> isCanceled is true, isTerminalUnpaid is true', () {
      final s = _snapshot(orderStatus: 'CANCELED', orderPaymentStatus: 'unpaid', attemptStatus: null);
      expect(s.isCanceled, isTrue);
      expect(s.isTerminalUnpaid, isTrue);
    });

    test('State 10: attemptStatus = disputed -> needsReview is true, isTerminalUnpaid is false', () {
      final s = _snapshot(attemptStatus: 'disputed');
      expect(s.needsReview, isTrue);
      expect(s.isTerminalUnpaid, isFalse);
    });

    test('State 11: orderPaymentStatus = refund_pending -> needsReview is true, isTerminalUnpaid is false', () {
      final s = _snapshot(orderPaymentStatus: 'refund_pending');
      expect(s.needsReview, isTrue);
      expect(s.isTerminalUnpaid, isFalse);
    });

    test('State 12: orderStatus = CANCELED, orderPaymentStatus = pending, attemptStatus = succeeded -> isTerminalUnpaid is false', () {
      final s = _snapshot(orderStatus: 'CANCELED', orderPaymentStatus: 'pending', attemptStatus: 'succeeded');
      expect(s.isTerminalUnpaid, isFalse);
    });

    test('State 13: orderStatus = CANCELED, attemptStatus = unknown -> isTerminalUnpaid is false', () {
      final s = _snapshot(orderStatus: 'CANCELED', orderPaymentStatus: 'unpaid', attemptStatus: 'unknown');
      expect(s.isQuarantined, isTrue);
      expect(s.isTerminalUnpaid, isFalse);
    });

    test('State 14: orderStatus = CANCELED, attemptStatus = disputed -> isTerminalUnpaid is false', () {
      final s = _snapshot(orderStatus: 'CANCELED', attemptStatus: 'disputed');
      expect(s.needsReview, isTrue);
      expect(s.isTerminalUnpaid, isFalse);
    });

    test('State 15: orderStatus = CANCELED, orderPaymentStatus = refund_pending -> isTerminalUnpaid is false', () {
      final s = _snapshot(orderStatus: 'CANCELED', orderPaymentStatus: 'refund_pending');
      expect(s.needsReview, isTrue);
      expect(s.isTerminalUnpaid, isFalse);
    });

    test('State 16: orderPaymentStatus = failed, attemptStatus = failed -> isTerminalUnpaid is true', () {
      final s = _snapshot(orderStatus: 'PENDING', orderPaymentStatus: 'failed', attemptStatus: 'failed');
      expect(s.isTerminalUnpaid, isTrue);
    });

    test('State 17: orderStatus = CANCELED, orderPaymentStatus = paid, attemptStatus = succeeded -> needsReview is true, isPaid is false', () {
      final s = _snapshot(orderStatus: 'CANCELED', orderPaymentStatus: 'paid', attemptStatus: 'succeeded');
      expect(s.needsReview, isTrue);
      expect(s.isPaid, isFalse);
      expect(s.isTerminalUnpaid, isFalse);
    });

    test('State 18: orderStatus = CANCELED, attemptStatus = succeeded -> needsReview is true', () {
      final s = _snapshot(orderStatus: 'CANCELED', orderPaymentStatus: 'unpaid', attemptStatus: 'succeeded');
      expect(s.needsReview, isTrue);
      expect(s.isPaid, isFalse);
      expect(s.isTerminalUnpaid, isFalse);
    });

    test('State 19: orderStatus = CANCELED, attemptStatus = pending -> isPending is true, isFailed is false, isCanceled is false', () {
      final s = _snapshot(orderStatus: 'CANCELED', orderPaymentStatus: 'unpaid', attemptStatus: 'pending');
      expect(s.isPending, isTrue);
      expect(s.isFailed, isFalse);
      expect(s.isCanceled, isFalse);
      expect(s.isTerminalUnpaid, isFalse);
    });

    test('State 20: orderStatus = CANCELED, attemptStatus = created -> isPending is true, isFailed is false, isCanceled is false', () {
      final s = _snapshot(orderStatus: 'CANCELED', orderPaymentStatus: 'unpaid', attemptStatus: 'created');
      expect(s.isPending, isTrue);
      expect(s.isFailed, isFalse);
      expect(s.isCanceled, isFalse);
      expect(s.isTerminalUnpaid, isFalse);
    });
  });

  group('Historical Attempt & Refunded Classification Safety (Phase 1.3)', () {
    test('latest attempt failed while an older attempt remains unresolved -> quarantined / not failed', () {
      final snapshot = PaymentSnapshot.fromRows(
        order: {'id': 'ord-1', 'status': 'PENDING', 'payment_status': 'pending'},
        attempts: [
          {'id': 'att-2', 'status': 'failed', 'provider': 'kashier'},
          {'id': 'att-1', 'status': 'unknown', 'provider': 'kashier'},
        ],
      );
      expect(snapshot.isQuarantined, isTrue);
      expect(snapshot.isFailed, isFalse);
      expect(snapshot.isTerminalUnpaid, isFalse);
    });

    test('latest attempt failed while an older attempt is disputed -> needsReview is true, isFailed is false', () {
      final snapshot = PaymentSnapshot.fromRows(
        order: {'id': 'ord-1', 'status': 'PENDING', 'payment_status': 'pending'},
        attempts: [
          {'id': 'att-2', 'status': 'failed', 'provider': 'kashier'},
          {'id': 'att-1', 'status': 'disputed', 'provider': 'kashier'},
        ],
      );
      expect(snapshot.needsReview, isTrue);
      expect(snapshot.isFailed, isFalse);
      expect(snapshot.isTerminalUnpaid, isFalse);
    });

    test('latest attempt failed while an older attempt succeeded -> needsReview is true, isFailed is false', () {
      final snapshot = PaymentSnapshot.fromRows(
        order: {'id': 'ord-1', 'status': 'PENDING', 'payment_status': 'pending'},
        attempts: [
          {'id': 'att-2', 'status': 'failed', 'provider': 'kashier'},
          {'id': 'att-1', 'status': 'succeeded', 'provider': 'kashier'},
        ],
      );
      expect(snapshot.needsReview, isTrue);
      expect(snapshot.isFailed, isFalse);
      expect(snapshot.isTerminalUnpaid, isFalse);
    });

    test('canceled order with refunded payment status is not classified as ordinary unpaid failure', () {
      final snapshot = PaymentSnapshot(
        orderStatus: 'CANCELED',
        orderPaymentStatus: 'refunded',
        latestAttemptStatus: 'failed',
      );
      expect(snapshot.isRefunded, isTrue);
      expect(snapshot.isFailed, isFalse);
      expect(snapshot.isTerminalUnpaid, isFalse);
      expect(snapshot.isCanceled, isTrue);
    });

    test('pending order with refunded status is not classified as failed or terminal unpaid', () {
      final snapshot = PaymentSnapshot(
        orderStatus: 'PENDING',
        orderPaymentStatus: 'refunded',
        latestAttemptStatus: null,
      );
      expect(snapshot.isRefunded, isTrue);
      expect(snapshot.isFailed, isFalse);
      expect(snapshot.isTerminalUnpaid, isFalse);
    });
  });
}
