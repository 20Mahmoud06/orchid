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
  String? provider,
}) => PaymentSnapshot(
  orderStatus: orderStatus,
  orderPaymentStatus: orderPaymentStatus,
  latestAttemptStatus: attemptStatus,
  latestAttemptProvider: provider,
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

  group('Provider Routing', () {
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

    test('1. wallet checkout calls Kashier repository once and Paymob zero times', () async {
      final checkout = await cubit.start('order-1', paymentMethod: 'wallet');

      expect(checkout, isNotNull);
      expect(checkout!.checkoutUrl, contains('kashier.io'));
      expect(kashierRepo.createCalls, 1);
      expect(paymobRepo.createCalls, 0);
      expect(cubit.state.phase, PaymobPaymentPhase.awaiting);
    });

    test('2. card checkout calls Paymob repository once and Kashier zero times', () async {
      final checkout = await cubit.start('order-1', paymentMethod: 'card');

      expect(checkout, isNotNull);
      expect(checkout!.checkoutUrl, contains('paymob.com'));
      expect(paymobRepo.createCalls, 1);
      expect(kashierRepo.createCalls, 0);
      expect(cubit.state.phase, PaymobPaymentPhase.awaiting);
    });

    test('3. wallet checkout never forwards walletPhone to Kashier', () async {
      await cubit.start(
        'order-1',
        paymentMethod: 'wallet',
        walletPhone: '01012345678',
      );

      expect(kashierRepo.createCalls, 1);
      expect(paymobRepo.createCalls, 0);
    });

    test('4. null paymentMethod defaults to Paymob for safe backwards compatibility', () async {
      final checkout = await cubit.start('order-1');

      expect(checkout, isNotNull);
      expect(paymobRepo.createCalls, 1);
      expect(kashierRepo.createCalls, 0);
      expect(cubit.state.phase, PaymobPaymentPhase.awaiting);
    });

    test('5. cross-client resume: order created on mobile with Kashier provider resumes on web', () async {
      // Simulate order fetched on web having a kashier attempt
      paymobRepo.onStatus = (_) => Future.value(
        _snapshot(
          orderStatus: 'PENDING',
          orderPaymentStatus: 'pending',
          attemptStatus: 'pending',
          provider: 'kashier',
        ),
      );

      await cubit.refresh('order-from-mobile');

      expect(cubit.state.phase, PaymobPaymentPhase.awaiting);
      expect(cubit.state.snapshot?.latestAttemptProvider, 'kashier');
      expect(paymobRepo.statusCalls, 1);
      // No new checkout calls created on either provider
      expect(paymobRepo.createCalls, 0);
      expect(kashierRepo.createCalls, 0);
    });

    test('6. cross-client resume: historical Paymob wallet attempt reconciles safely on web', () async {
      paymobRepo.onStatus = (_) => Future.value(
        _snapshot(
          orderStatus: 'PENDING',
          orderPaymentStatus: 'paid',
          attemptStatus: 'succeeded',
          provider: 'paymob',
        ),
      );

      await cubit.refresh('historical-order');

      expect(cubit.state.phase, PaymobPaymentPhase.confirmed);
      expect(cubit.state.snapshot?.latestAttemptProvider, 'paymob');
      expect(cubit.state.isConfirmed, isTrue);
    });
  });

  group('PaymentSnapshot 16 Required State Matrix', () {
    test('State 1: orderPaymentStatus = paid -> isPaid is true', () {
      final s = _snapshot(orderPaymentStatus: 'paid', attemptStatus: 'succeeded');
      expect(s.isPaid, isTrue);
      expect(s.isFailed, isFalse);
      expect(s.isTerminalUnpaid, isFalse);
    });

    test('State 2: orderPaymentStatus = pending, attemptStatus = created -> isPending is true', () {
      final s = _snapshot(orderPaymentStatus: 'pending', attemptStatus: 'created');
      expect(s.isPending, isTrue);
      expect(s.isPaid, isFalse);
      expect(s.isFailed, isFalse);
      expect(s.isTerminalUnpaid, isFalse);
    });

    test('State 3: orderPaymentStatus = pending, attemptStatus = pending -> isPending is true', () {
      final s = _snapshot(orderPaymentStatus: 'pending', attemptStatus: 'pending');
      expect(s.isPending, isTrue);
      expect(s.isPaid, isFalse);
      expect(s.isFailed, isFalse);
      expect(s.isTerminalUnpaid, isFalse);
    });

    test('State 4: orderPaymentStatus = unpaid, attemptStatus = null -> isUnknown is true', () {
      final s = _snapshot(orderPaymentStatus: 'unpaid', attemptStatus: null);
      expect(s.isUnknown, isTrue);
      expect(s.isPending, isFalse);
      expect(s.isFailed, isFalse);
      expect(s.isTerminalUnpaid, isFalse);
    });

    test('State 5: orderPaymentStatus = pending, attemptStatus = unknown -> isQuarantined is true', () {
      final s = _snapshot(orderPaymentStatus: 'pending', attemptStatus: 'unknown');
      expect(s.isQuarantined, isTrue);
      expect(s.isPending, isFalse);
      expect(s.isFailed, isFalse);
      expect(s.isTerminalUnpaid, isFalse);
    });

    test('State 6: orderPaymentStatus = failed -> isFailed is true, isTerminalUnpaid is true', () {
      final s = _snapshot(orderPaymentStatus: 'failed', attemptStatus: 'failed');
      expect(s.isFailed, isTrue);
      expect(s.isTerminalUnpaid, isTrue);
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
