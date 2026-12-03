import 'dart:async';

import 'package:ORCHID/features/payment/cubit/paymob_payment_cubit.dart';
import 'package:ORCHID/features/payment/cubit/paymob_payment_state.dart';
import 'package:ORCHID/features/payment/data/paymob_payment_repository.dart';
import 'package:ORCHID/features/payment/models/paymob_payment.dart';
import 'package:flutter_test/flutter_test.dart';

PaymentCheckout _checkout({bool reused = false}) {
  return PaymentCheckout(
    attemptId: 'attempt-1',
    orderId: 'order-1',
    checkoutUrl: 'https://accept.paymob.com/unifiedcheckout/?publicKey=pk',
    amountCents: 12500,
    currency: 'EGP',
    reused: reused,
  );
}

PaymentSnapshot _snapshot({
  String orderStatus = 'PENDING',
  String orderPaymentStatus = 'unpaid',
  String? attemptStatus,
}) {
  return PaymentSnapshot(
    orderStatus: orderStatus,
    orderPaymentStatus: orderPaymentStatus,
    latestAttemptStatus: attemptStatus,
    amountCents: 12500,
    currency: 'EGP',
  );
}

class _FakeRepository extends PaymobPaymentRepository {
  _FakeRepository();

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
        Future<PaymentCheckout>.value(_checkout());
  }

  @override
  Future<PaymentSnapshot> fetchStatus(String orderId) {
    statusCalls += 1;
    return onStatus?.call(orderId) ??
        Future<PaymentSnapshot>.value(_snapshot());
  }
}

void main() {
  group('PaymentCheckout', () {
    test('parses the minimal checkout response', () {
      final checkout = PaymentCheckout.fromJson({
        'attempt_id': 'attempt-1',
        'order_id': 'order-1',
        'checkout_url': 'https://accept.paymob.com/unifiedcheckout/?x=1',
        'amount_cents': 12500,
        'currency': 'EGP',
        'reused': true,
      });

      expect(checkout.attemptId, 'attempt-1');
      expect(checkout.orderId, 'order-1');
      expect(checkout.checkoutUrl, contains('accept.paymob.com'));
      expect(checkout.amountCents, 12500);
      expect(checkout.currency, 'EGP');
      expect(checkout.reused, isTrue);
    });

    test('rejects an incomplete checkout response', () {
      expect(
        () => PaymentCheckout.fromJson({
          'attempt_id': 'attempt-1',
          'order_id': 'order-1',
          'amount_cents': 12500,
        }),
        throwsA(isA<PaymentException>()),
      );
    });
  });

  group('PaymentSnapshot', () {
    test('reports a paid order', () {
      final snapshot = _snapshot(
        orderPaymentStatus: 'paid',
        attemptStatus: 'succeeded',
      );

      expect(snapshot.isPaid, isTrue);
      expect(snapshot.isFailed, isFalse);
      expect(snapshot.needsReview, isFalse);
    });

    test('treats pending Paymob attempts as pending', () {
      expect(_snapshot(attemptStatus: 'created').isPending, isTrue);
      expect(_snapshot(attemptStatus: 'pending').isPending, isTrue);
    });

    test('treats failed Paymob attempts as failed', () {
      for (final status in ['failed', 'expired', 'cancelled']) {
        expect(
          _snapshot(attemptStatus: status).isFailed,
          isTrue,
          reason: status,
        );
      }
    });

    test('treats a canceled order as failed', () {
      expect(_snapshot(orderStatus: 'CANCELED').isFailed, isTrue);
    });

    test('flags disputes and refund-pending orders for review', () {
      expect(_snapshot(attemptStatus: 'disputed').needsReview, isTrue);
      expect(
        _snapshot(orderPaymentStatus: 'refund_pending').needsReview,
        isTrue,
      );
    });

    test('reports an unknown state when no attempt exists', () {
      expect(_snapshot().isUnknown, isTrue);
    });

    test('quarantines an uncertain Paymob attempt', () {
      final snapshot = _snapshot(
        orderPaymentStatus: 'pending',
        attemptStatus: 'unknown',
      );

      expect(snapshot.isQuarantined, isTrue);
      expect(snapshot.isPending, isFalse);
      expect(snapshot.isFailed, isFalse);
      expect(snapshot.isPaid, isFalse);
    });

    test('reads the latest attempt from the joined rows', () {
      final snapshot = PaymentSnapshot.fromRows(
        order: {'status': 'PENDING', 'payment_status': 'pending', 'total': 125},
        attempts: [
          {'status': 'pending', 'amount_cents': 12500, 'currency': 'EGP'},
        ],
      );

      expect(snapshot.latestAttemptStatus, 'pending');
      expect(snapshot.amountCents, 12500);
      expect(snapshot.isPending, isTrue);
    });

    test('isTerminalUnpaid distinguishes terminal order from failed attempt with pending order', () {
      final pendingWithFailedAttempt = _snapshot(
        orderPaymentStatus: 'pending',
        attemptStatus: 'failed',
      );
      expect(pendingWithFailedAttempt.isFailed, isTrue);
      expect(pendingWithFailedAttempt.isTerminalUnpaid, isFalse);

      final failedOrderPayment = _snapshot(
        orderPaymentStatus: 'failed',
        attemptStatus: 'failed',
      );
      expect(failedOrderPayment.isTerminalUnpaid, isTrue);

      final canceledOrder = _snapshot(
        orderStatus: 'CANCELED',
        orderPaymentStatus: 'unpaid',
      );
      expect(canceledOrder.isTerminalUnpaid, isTrue);

      final paidOrder = _snapshot(
        orderPaymentStatus: 'paid',
        attemptStatus: 'succeeded',
      );
      expect(paidOrder.isTerminalUnpaid, isFalse);

      // CANCELED + pending + succeeded -> not terminal unpaid
      final canceledPendingSucceeded = _snapshot(
        orderStatus: 'CANCELED',
        orderPaymentStatus: 'pending',
        attemptStatus: 'succeeded',
      );
      expect(canceledPendingSucceeded.isTerminalUnpaid, isFalse);

      // CANCELED + unknown -> not terminal unpaid
      final canceledUnknown = _snapshot(
        orderStatus: 'CANCELED',
        orderPaymentStatus: 'unpaid',
        attemptStatus: 'unknown',
      );
      expect(canceledUnknown.isTerminalUnpaid, isFalse);

      final canceledPendingUnknown = _snapshot(
        orderStatus: 'CANCELED',
        orderPaymentStatus: 'pending',
        attemptStatus: 'unknown',
      );
      expect(canceledPendingUnknown.isTerminalUnpaid, isFalse);

      // CANCELED + unpaid + no active/money-moved attempt -> terminal unpaid
      final canceledUnpaidNoAttempt = _snapshot(
        orderStatus: 'CANCELED',
        orderPaymentStatus: 'unpaid',
      );
      expect(canceledUnpaidNoAttempt.isTerminalUnpaid, isTrue);

      final canceledUnpaidFailedAttempt = _snapshot(
        orderStatus: 'CANCELED',
        orderPaymentStatus: 'unpaid',
        attemptStatus: 'failed',
      );
      expect(canceledUnpaidFailedAttempt.isTerminalUnpaid, isTrue);

      final canceledUnpaidExpiredAttempt = _snapshot(
        orderStatus: 'CANCELED',
        orderPaymentStatus: 'unpaid',
        attemptStatus: 'expired',
      );
      expect(canceledUnpaidExpiredAttempt.isTerminalUnpaid, isTrue);

      final canceledUnpaidCancelledAttempt = _snapshot(
        orderStatus: 'CANCELED',
        orderPaymentStatus: 'unpaid',
        attemptStatus: 'cancelled',
      );
      expect(canceledUnpaidCancelledAttempt.isTerminalUnpaid, isTrue);

      // failed payment status remains terminal unpaid
      final failedPaymentStatus = _snapshot(
        orderStatus: 'PENDING',
        orderPaymentStatus: 'failed',
        attemptStatus: 'failed',
      );
      expect(failedPaymentStatus.isTerminalUnpaid, isTrue);

      final failedPaymentStatusNoAttempt = _snapshot(
        orderStatus: 'PENDING',
        orderPaymentStatus: 'failed',
      );
      expect(failedPaymentStatusNoAttempt.isTerminalUnpaid, isTrue);

      // CANCELED + disputed -> not terminal unpaid
      final canceledDisputed = _snapshot(
        orderStatus: 'CANCELED',
        attemptStatus: 'disputed',
      );
      expect(canceledDisputed.isTerminalUnpaid, isFalse);

      // CANCELED + refund_pending -> not terminal unpaid
      final canceledRefundPending = _snapshot(
        orderStatus: 'CANCELED',
        orderPaymentStatus: 'refund_pending',
      );
      expect(canceledRefundPending.isTerminalUnpaid, isFalse);
    });
  });

  group('PaymobPaymentCubit', () {
    late _FakeRepository repository;
    late PaymobPaymentCubit cubit;

    setUp(() {
      repository = _FakeRepository();
      cubit = PaymobPaymentCubit(repository: repository);
    });

    tearDown(() => cubit.close());

    test('start emits awaiting with the backend checkout', () async {
      final checkout = await cubit.start('order-1');

      expect(checkout, isNotNull);
      expect(cubit.state.phase, PaymobPaymentPhase.awaiting);
      expect(cubit.state.checkout?.attemptId, 'attempt-1');
      expect(repository.createCalls, 1);
    });

    test('start surfaces a readable backend error', () async {
      repository.onCreate = (_) =>
          Future<PaymentCheckout>.error(const PaymentException('No card.'));

      final checkout = await cubit.start('order-1');

      expect(checkout, isNull);
      expect(cubit.state.phase, PaymobPaymentPhase.error);
      expect(cubit.state.message, 'No card.');
      expect(repository.statusCalls, 0);
    });

    test('start reconciles an uncertain backend outcome', () async {
      repository.onCreate = (_) => Future<PaymentCheckout>.error(
        const PaymentException(
          'Paymob has not confirmed your previous payment yet.',
        ),
      );
      repository.onStatus = (_) => Future<PaymentSnapshot>.value(
        _snapshot(orderPaymentStatus: 'pending', attemptStatus: 'unknown'),
      );

      final checkout = await cubit.start('order-1');

      expect(checkout, isNull);
      expect(cubit.state.phase, PaymobPaymentPhase.needsReview);
      expect(cubit.state.snapshot?.isQuarantined, isTrue);
      expect(repository.statusCalls, 1);
    });

    test('start upgrades to confirmed when the order is already paid', () async {
      repository.onCreate = (_) => Future<PaymentCheckout>.error(
        const PaymentException('This order has already been paid.'),
      );
      repository.onStatus = (_) => Future<PaymentSnapshot>.value(
        _snapshot(orderPaymentStatus: 'paid', attemptStatus: 'succeeded'),
      );

      final checkout = await cubit.start('order-1');

      expect(checkout, isNull);
      expect(cubit.state.phase, PaymobPaymentPhase.confirmed);
      expect(repository.statusCalls, 1);
    });

    test('start upgrades to confirmed when reconciliation finds payment', () async {
      repository.onCreate = (_) => Future<PaymentCheckout>.error(
        const PaymentException('Could not confirm the Paymob response.'),
      );
      repository.onStatus = (_) => Future<PaymentSnapshot>.value(
        _snapshot(orderPaymentStatus: 'paid', attemptStatus: 'succeeded'),
      );

      final checkout = await cubit.start('order-1');

      expect(checkout, isNull);
      expect(cubit.state.phase, PaymobPaymentPhase.confirmed);
      expect(repository.statusCalls, 1);
    });

    test(
      'a second start while creating does not call the backend twice',
      () async {
        final completer = Completer<PaymentCheckout>();
        repository.onCreate = (_) => completer.future;

        final first = cubit.start('order-1');
        final second = await cubit.start('order-1');

        expect(second, isNull);
        expect(repository.createCalls, 1);
        expect(cubit.state.phase, PaymobPaymentPhase.creating);

        completer.complete(_checkout());
        expect(await first, isNotNull);
        expect(cubit.state.phase, PaymobPaymentPhase.awaiting);
      },
    );

    test('refresh confirms only from the backend paid state', () async {
      repository.onStatus = (_) => Future<PaymentSnapshot>.value(
        _snapshot(orderPaymentStatus: 'paid', attemptStatus: 'succeeded'),
      );

      await cubit.refresh('order-1');

      expect(cubit.state.phase, PaymobPaymentPhase.confirmed);
      expect(cubit.state.isConfirmed, isTrue);
      expect(repository.statusCalls, 1);
    });

    test('refresh reports failed attempts without confirming', () async {
      repository.onStatus = (_) =>
          Future<PaymentSnapshot>.value(_snapshot(attemptStatus: 'failed'));

      await cubit.refresh('order-1');

      expect(cubit.state.phase, PaymobPaymentPhase.failed);
      expect(cubit.state.isConfirmed, isFalse);
    });

    test(
      'refresh keeps a transient error visible while staying awaiting',
      () async {
        await cubit.start('order-1');
        repository.onStatus = (_) => Future<PaymentSnapshot>.error(
          const PaymentException('Network is offline.'),
        );

        await cubit.refresh('order-1');

        expect(cubit.state.phase, PaymobPaymentPhase.awaiting);
        expect(cubit.state.message, 'Network is offline.');
      },
    );

    test('refresh never regresses a confirmed payment', () async {
      repository.onStatus = (_) => Future<PaymentSnapshot>.value(
        _snapshot(orderPaymentStatus: 'paid', attemptStatus: 'succeeded'),
      );
      await cubit.refresh('order-1');

      repository.onStatus = (_) =>
          Future<PaymentSnapshot>.value(_snapshot(attemptStatus: 'failed'));
      await cubit.refresh('order-1');

      expect(cubit.state.phase, PaymobPaymentPhase.confirmed);
      expect(repository.statusCalls, 1);
    });

    test(
      'markLaunchFailed keeps the checkout available for reopening',
      () async {
        await cubit.start('order-1');

        cubit.markLaunchFailed();

        expect(cubit.state.checkout, isNotNull);
        expect(cubit.state.message, contains('Reopen payment page'));
      },
    );

    test('start forwards wallet phone to repository for wallet payment', () async {
      await cubit.start('order-1', walletPhone: '01012345678');

      expect(repository.createCalls, 1);
      expect(repository.lastWalletPhone, '01012345678');
    });

    test('refresh maps unknown attempt to needsReview', () async {
      repository.onStatus = (_) => Future<PaymentSnapshot>.value(
        _snapshot(orderPaymentStatus: 'pending', attemptStatus: 'unknown'),
      );
      await cubit.refresh('order-1');
      expect(cubit.state.phase, PaymobPaymentPhase.needsReview);
      expect(cubit.state.isNeedsReview, isTrue);
    });

    test('refresh maps disputed attempt to needsReview', () async {
      repository.onStatus = (_) => Future<PaymentSnapshot>.value(
        _snapshot(orderPaymentStatus: 'pending', attemptStatus: 'disputed'),
      );
      await cubit.refresh('order-1');
      expect(cubit.state.phase, PaymobPaymentPhase.needsReview);
      expect(cubit.state.isNeedsReview, isTrue);
    });

    test('refresh maps refund_pending to needsReview', () async {
      repository.onStatus = (_) => Future<PaymentSnapshot>.value(
        _snapshot(orderPaymentStatus: 'refund_pending', attemptStatus: 'succeeded'),
      );
      await cubit.refresh('order-1');
      expect(cubit.state.phase, PaymobPaymentPhase.needsReview);
      expect(cubit.state.isNeedsReview, isTrue);
    });

    test('refresh maps pending attempt to awaiting', () async {
      repository.onStatus = (_) => Future<PaymentSnapshot>.value(
        _snapshot(orderPaymentStatus: 'pending', attemptStatus: 'pending'),
      );
      await cubit.refresh('order-1');
      expect(cubit.state.phase, PaymobPaymentPhase.awaiting);
    });

    test('refresh maps no attempts (isUnknown) to awaiting', () async {
      repository.onStatus = (_) => Future<PaymentSnapshot>.value(
        _snapshot(),
      );
      await cubit.refresh('order-1');
      expect(cubit.state.phase, PaymobPaymentPhase.awaiting);
    });

    test('refresh maps failed, expired, cancelled to failed', () async {
      for (final status in ['failed', 'expired', 'cancelled']) {
        repository.onStatus = (_) => Future<PaymentSnapshot>.value(
          _snapshot(attemptStatus: status),
        );
        await cubit.refresh('order-1');
        expect(cubit.state.phase, PaymobPaymentPhase.failed, reason: status);
      }
    });

    test('refresh fails closed into needsReview on unclassified state', () async {
      repository.onStatus = (_) => Future<PaymentSnapshot>.value(
        const PaymentSnapshot(
          orderStatus: 'CUSTOM_UNKNOWN',
          orderPaymentStatus: 'unrecognized_state',
          latestAttemptStatus: 'custom_status',
        ),
      );
      await cubit.refresh('order-1');
      expect(cubit.state.phase, PaymobPaymentPhase.needsReview);
    });

    test('no new checkout call after unresolved unknown / disputed state', () async {
      // First refresh reports unknown/quarantined state
      repository.onStatus = (_) => Future<PaymentSnapshot>.value(
        _snapshot(orderPaymentStatus: 'pending', attemptStatus: 'unknown'),
      );
      await cubit.refresh('order-1');
      expect(cubit.state.phase, PaymobPaymentPhase.needsReview);
      expect(repository.createCalls, 0);

      // Attempting start on the same unresolved order must not call createCheckout
      final checkout = await cubit.start('order-1');
      expect(checkout, isNull);
      expect(repository.createCalls, 0);
      expect(cubit.state.phase, PaymobPaymentPhase.needsReview);

      // Even after reset(), the unresolved order must not initiate a new checkout
      cubit.reset();
      final checkoutAfterReset = await cubit.start('order-1');
      expect(checkoutAfterReset, isNull);
      expect(repository.createCalls, 0);
      expect(cubit.state.phase, PaymobPaymentPhase.needsReview);

      // But a fresh order can start normally
      final checkoutNewOrder = await cubit.start('order-2');
      expect(checkoutNewOrder, isNotNull);
      expect(repository.createCalls, 1);
    });

    test('start reconciliation emits awaiting when status is pending', () async {
      repository.onCreate = (_) => Future<PaymentCheckout>.error(
        const PaymentException('A payment is already in progress for this order.'),
      );
      repository.onStatus = (_) => Future<PaymentSnapshot>.value(
        _snapshot(orderPaymentStatus: 'pending', attemptStatus: 'pending'),
      );

      final checkout = await cubit.start('order-1');
      expect(checkout, isNull);
      expect(cubit.state.phase, PaymobPaymentPhase.awaiting);
      expect(repository.statusCalls, 1);
    });

    test('unresolved order tracking survives navigation to other orders and resets', () async {
      // 1. Order A becomes quarantined
      repository.onStatus = (orderId) => Future<PaymentSnapshot>.value(
        _snapshot(orderPaymentStatus: 'pending', attemptStatus: 'unknown'),
      );
      await cubit.refresh('order-A');
      expect(cubit.state.phase, PaymobPaymentPhase.needsReview);
      expect(repository.createCalls, 0);

      // 2. Reset and start order B successfully
      cubit.reset();
      expect(cubit.state.phase, PaymobPaymentPhase.idle);

      final checkoutB = await cubit.start('order-B');
      expect(checkoutB, isNotNull);
      expect(repository.createCalls, 1);
      expect(cubit.state.phase, PaymobPaymentPhase.awaiting);

      // 3. Reset and attempt to start order A again
      cubit.reset();
      expect(cubit.state.phase, PaymobPaymentPhase.idle);

      final checkoutA = await cubit.start('order-A');
      // 4. Verify no additional createCheckout call is made for A
      expect(checkoutA, isNull);
      expect(repository.createCalls, 1);
      expect(cubit.state.phase, PaymobPaymentPhase.needsReview);

      // 5. Verify B can still start normally
      cubit.reset();
      final checkoutB2 = await cubit.start('order-B');
      expect(checkoutB2, isNotNull);
      expect(repository.createCalls, 2);

      // 6. Verify authoritative paid and terminal statuses clear the corresponding order's marker only
      // Order C becomes quarantined as well
      await cubit.refresh('order-C');
      expect(cubit.state.phase, PaymobPaymentPhase.needsReview);

      // Authoritative status confirms order A is paid
      repository.onStatus = (orderId) {
        if (orderId == 'order-A') {
          return Future<PaymentSnapshot>.value(
            _snapshot(orderPaymentStatus: 'paid', attemptStatus: 'succeeded'),
          );
        }
        if (orderId == 'order-C') {
          return Future<PaymentSnapshot>.value(
            _snapshot(orderPaymentStatus: 'failed', attemptStatus: 'failed'),
          );
        }
        return Future<PaymentSnapshot>.value(_snapshot());
      };

      await cubit.refresh('order-A');
      expect(cubit.state.phase, PaymobPaymentPhase.confirmed);

      // Order A marker cleared: starting A now creates checkout
      cubit.reset();
      final checkoutAAfterPaid = await cubit.start('order-A');
      expect(checkoutAAfterPaid, isNotNull);
      expect(repository.createCalls, 3);

      // Order C is still quarantined/unresolved until terminal status refresh
      cubit.reset();
      final checkoutCBlocked = await cubit.start('order-C');
      expect(checkoutCBlocked, isNull);
      expect(repository.createCalls, 3);

      // Authoritative terminal status for C clears C
      await cubit.refresh('order-C');
      expect(cubit.state.phase, PaymobPaymentPhase.failed);

      cubit.reset();
      final checkoutCAfterFailed = await cubit.start('order-C');
      expect(checkoutCAfterFailed, isNotNull);
      expect(repository.createCalls, 4);
    });

    test('orderPaymentStatus: pending + attemptStatus: failed must not clear an existing unresolved marker', () async {
      // Order A becomes quarantined
      repository.onStatus = (_) => Future<PaymentSnapshot>.value(
        _snapshot(orderPaymentStatus: 'pending', attemptStatus: 'unknown'),
      );
      await cubit.refresh('order-A');
      expect(cubit.state.phase, PaymobPaymentPhase.needsReview);

      // Webhook reports attempt failed, but order payment is still pending
      repository.onStatus = (_) => Future<PaymentSnapshot>.value(
        _snapshot(orderPaymentStatus: 'pending', attemptStatus: 'failed'),
      );
      await cubit.refresh('order-A');
      // Phase remains needsReview because order is still unresolved and pending
      expect(cubit.state.phase, PaymobPaymentPhase.needsReview);

      // Attempting start on order-A must remain blocked (no new checkout call)
      cubit.reset();
      final checkoutA = await cubit.start('order-A');
      expect(checkoutA, isNull);
      expect(repository.createCalls, 0);
      expect(cubit.state.phase, PaymobPaymentPhase.needsReview);
    });

    test('a genuinely terminal unpaid order can clear its marker', () async {
      // Order A becomes quarantined
      repository.onStatus = (_) => Future<PaymentSnapshot>.value(
        _snapshot(orderPaymentStatus: 'pending', attemptStatus: 'unknown'),
      );
      await cubit.refresh('order-A');
      expect(cubit.state.phase, PaymobPaymentPhase.needsReview);

      // Authoritative snapshot proves order is terminal unpaid (orderPaymentStatus: 'failed')
      repository.onStatus = (_) => Future<PaymentSnapshot>.value(
        _snapshot(orderPaymentStatus: 'failed', attemptStatus: 'failed'),
      );
      await cubit.refresh('order-A');
      expect(cubit.state.phase, PaymobPaymentPhase.failed);

      // Marker is cleared: start can create a new session
      cubit.reset();
      final checkout = await cubit.start('order-A');
      expect(checkout, isNotNull);
      expect(repository.createCalls, 1);
    });

    test('a paid order clears only its own marker while other unresolved markers remain protected', () async {
      // Both Order A and Order B become quarantined
      repository.onStatus = (_) => Future<PaymentSnapshot>.value(
        _snapshot(orderPaymentStatus: 'pending', attemptStatus: 'unknown'),
      );
      await cubit.refresh('order-A');
      await cubit.refresh('order-B');
      expect(cubit.state.phase, PaymobPaymentPhase.needsReview);

      // Order A is confirmed paid; Order B remains quarantined
      repository.onStatus = (orderId) {
        if (orderId == 'order-A') {
          return Future<PaymentSnapshot>.value(
            _snapshot(orderPaymentStatus: 'paid', attemptStatus: 'succeeded'),
          );
        }
        return Future<PaymentSnapshot>.value(
          _snapshot(orderPaymentStatus: 'pending', attemptStatus: 'unknown'),
        );
      };

      await cubit.refresh('order-A');
      expect(cubit.state.phase, PaymobPaymentPhase.confirmed);

      // Order A marker cleared: can start
      cubit.reset();
      final checkoutA = await cubit.start('order-A');
      expect(checkoutA, isNotNull);
      expect(repository.createCalls, 1);

      // Order B remains protected: cannot start
      cubit.reset();
      final checkoutB = await cubit.start('order-B');
      expect(checkoutB, isNull);
      expect(repository.createCalls, 1);
      expect(cubit.state.phase, PaymobPaymentPhase.needsReview);
    });
  });
}
