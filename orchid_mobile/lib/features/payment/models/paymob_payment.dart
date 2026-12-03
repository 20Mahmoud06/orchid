/// Minimal, client-safe Paymob payment data.
///
/// The checkout URL includes Paymob's public key and a short-lived client
/// secret. The secret key, API key, and HMAC secret never reach the app.
class PaymentCheckout {
  const PaymentCheckout({
    required this.attemptId,
    required this.orderId,
    required this.checkoutUrl,
    required this.amountCents,
    required this.currency,
    required this.reused,
  });

  final String attemptId;
  final String orderId;
  final String checkoutUrl;
  final int amountCents;
  final String currency;
  final bool reused;

  factory PaymentCheckout.fromJson(Map<String, dynamic> json) {
    final attemptId = json['attempt_id'] as String? ?? '';
    final orderId = json['order_id'] as String? ?? '';
    final checkoutUrl = json['checkout_url'] as String? ?? '';
    final amountCents = (json['amount_cents'] as num?)?.round() ?? 0;
    if (attemptId.isEmpty || orderId.isEmpty || checkoutUrl.isEmpty) {
      throw const PaymentException(
        'The payment service returned an incomplete checkout.',
      );
    }
    return PaymentCheckout(
      attemptId: attemptId,
      orderId: orderId,
      checkoutUrl: checkoutUrl,
      amountCents: amountCents,
      currency: json['currency'] as String? ?? 'EGP',
      reused: json['reused'] == true,
    );
  }
}

/// Authoritative payment state read from `orders` + `payment_attempts`.
///
/// Only the webhook writes these values. The app never trusts redirect query
/// parameters or the browser's success page.
class PaymentSnapshot {
  const PaymentSnapshot({
    this.orderId,
    this.orderCode,
    required this.orderStatus,
    required this.orderPaymentStatus,
    required this.latestAttemptStatus,
    this.latestAttemptProvider,
    this.latestAttemptCheckoutUrl,
    this.hasHistoricalUnresolvedAttempt = false,
    this.hasDisputedAttempt = false,
    this.hasQuarantinedAttempt = false,
    this.hasSucceededAttempt = false,
    this.amountCents,
    this.currency,
    this.orderTotal,
    this.attemptIds = const [],
  });

  final String? orderId;
  final String? orderCode;
  final String orderStatus;
  final String orderPaymentStatus;
  final String? latestAttemptStatus;
  final String? latestAttemptProvider;
  final String? latestAttemptCheckoutUrl;
  final bool hasHistoricalUnresolvedAttempt;
  final bool hasDisputedAttempt;
  final bool hasQuarantinedAttempt;
  final bool hasSucceededAttempt;
  final int? amountCents;
  final String? currency;

  /// Authoritative `orders.total` (whole EGP units), as written by the backend.
  /// Used to show a fresh amount instead of a possibly stale history row.
  final int? orderTotal;

  final List<String> attemptIds;

  /// True ONLY when the order is marked paid AND orderStatus is not CANCELED.
  /// (If order is CANCELED but payment_status == paid, this is an inconsistent
  /// financial state requiring review).
  bool get isPaid =>
      orderPaymentStatus == 'paid' && orderStatus != 'CANCELED';

  /// True when order payment status is refunded.
  bool get isRefunded => orderPaymentStatus == 'refunded';

  /// Flags disputes, refund requirements, and inconsistent states:
  /// - attempt status is disputed (or any attempt in history is disputed)
  /// - order payment status is refund_pending
  /// - an older attempt succeeded while the order is not confirmed paid
  /// - order is CANCELED but has paid status or a succeeded attempt
  bool get needsReview =>
      latestAttemptStatus == 'disputed' ||
      hasDisputedAttempt ||
      orderPaymentStatus == 'refund_pending' ||
      (!isPaid && hasSucceededAttempt) ||
      (orderStatus == 'CANCELED' &&
          (orderPaymentStatus == 'paid' ||
              orderPaymentStatus == 'refund_pending' ||
              latestAttemptStatus == 'succeeded' ||
              hasSucceededAttempt));

  /// Paymob or Kashier may have accepted the last request, but no verified outcome exists.
  /// The backend blocks a new chargeable intention until this is reconciled.
  bool get isQuarantined =>
      !isPaid &&
      !needsReview &&
      (latestAttemptStatus == 'unknown' || hasQuarantinedAttempt);

  /// An active attempt is in flight or pending reconciliation.
  /// Crucially: even if orderStatus == CANCELED, if an attempt is pending or created,
  /// reconciliation is required and it must NOT be prematurely treated as failed/canceled.
  bool get isPending =>
      !isPaid &&
      !needsReview &&
      !isQuarantined &&
      latestAttemptStatus != 'failed' &&
      latestAttemptStatus != 'expired' &&
      latestAttemptStatus != 'cancelled' &&
      (latestAttemptStatus == 'created' ||
          latestAttemptStatus == 'pending' ||
          orderPaymentStatus == 'pending');

  /// Whether the order itself is conclusively terminal and unpaid
  /// (e.g. order payment_status marked failed by backend, or order canceled
  /// with no active or money-moved payment attempt).
  ///
  /// Never returns true when:
  /// - latest attempt is succeeded, unknown, disputed, created, or pending
  /// - order payment status is paid, pending, refund_pending, or refunded.
  bool get isTerminalUnpaid {
    if (isPaid ||
        needsReview ||
        isQuarantined ||
        orderPaymentStatus == 'pending' ||
        orderPaymentStatus == 'refund_pending' ||
        orderPaymentStatus == 'refunded' ||
        orderPaymentStatus == 'paid') {
      return false;
    }

    if (latestAttemptStatus == 'succeeded' ||
        latestAttemptStatus == 'unknown' ||
        latestAttemptStatus == 'disputed' ||
        latestAttemptStatus == 'created' ||
        latestAttemptStatus == 'pending') {
      return false;
    }

    return orderPaymentStatus == 'failed' ||
        (orderStatus == 'CANCELED' &&
            (orderPaymentStatus == 'unpaid' || orderPaymentStatus == 'failed'));
  }

  /// True ONLY when the order is safely terminal and canceled.
  /// Never returns true when latest attempt is succeeded, created, or pending.
  bool get isCanceled =>
      !isPaid &&
      !needsReview &&
      !isQuarantined &&
      latestAttemptStatus != 'succeeded' &&
      latestAttemptStatus != 'created' &&
      latestAttemptStatus != 'pending' &&
      (orderStatus == 'CANCELED' || latestAttemptStatus == 'cancelled');

  /// True when payment attempt or order failed.
  /// Never returns true solely because orderStatus == CANCELED when attempt
  /// is succeeded, created, or pending.
  /// Never returns true when order payment status is refunded.
  bool get isFailed =>
      !isPaid &&
      !needsReview &&
      !isQuarantined &&
      orderPaymentStatus != 'refunded' &&
      latestAttemptStatus != 'succeeded' &&
      latestAttemptStatus != 'created' &&
      latestAttemptStatus != 'pending' &&
      (orderPaymentStatus == 'failed' ||
          latestAttemptStatus == 'failed' ||
          latestAttemptStatus == 'expired' ||
          latestAttemptStatus == 'cancelled' ||
          (orderStatus == 'CANCELED' &&
              (latestAttemptStatus == null ||
                  latestAttemptStatus == 'failed' ||
                  latestAttemptStatus == 'expired' ||
                  latestAttemptStatus == 'cancelled')));

  /// No payment attempt exists at all yet.
  bool get isUnknown =>
      !isPaid &&
      !isFailed &&
      !isCanceled &&
      !needsReview &&
      !isQuarantined &&
      !isPending &&
      latestAttemptStatus == null;

  /// True only when the order is PENDING, unpaid/failed, and has no active,
  /// unknown, disputed, or succeeded payment attempt—matching the backend
  /// `change_order_payment_method` eligibility rules.
  bool get canSwitchPaymentMethod {
    if (orderStatus != 'PENDING') return false;
    if (orderPaymentStatus != 'unpaid' && orderPaymentStatus != 'failed') {
      return false;
    }
    if (isPaid ||
        needsReview ||
        isQuarantined ||
        isPending ||
        hasHistoricalUnresolvedAttempt ||
        hasDisputedAttempt ||
        hasQuarantinedAttempt ||
        hasSucceededAttempt) {
      return false;
    }
    return latestAttemptStatus == null ||
        latestAttemptStatus == 'failed' ||
        latestAttemptStatus == 'expired' ||
        latestAttemptStatus == 'cancelled';
  }

  factory PaymentSnapshot.fromRows({
    required Map<String, dynamic> order,
    required List<Map<String, dynamic>> attempts,
  }) {
    final latest = attempts.isEmpty ? null : attempts.first;
    final hasDisputed = attempts.any((a) => a['status'] == 'disputed');
    final hasQuarantined = attempts.any((a) => a['status'] == 'unknown');
    final hasSucceeded = attempts.any((a) => a['status'] == 'succeeded');
    final hasUnresolved = attempts.any((a) =>
        a['status'] == 'unknown' ||
        a['status'] == 'disputed' ||
        a['status'] == 'pending' ||
        a['status'] == 'created');
    final attemptIds = attempts
        .map((a) => a['id']?.toString() ?? '')
        .where((id) => id.isNotEmpty)
        .toList();

    return PaymentSnapshot(
      orderId: order['id'] as String?,
      orderCode: order['order_code'] as String?,
      orderStatus: order['status'] as String? ?? '',
      orderPaymentStatus: order['payment_status'] as String? ?? 'unpaid',
      latestAttemptStatus: latest?['status'] as String?,
      latestAttemptProvider: latest?['provider'] as String?,
      latestAttemptCheckoutUrl: latest?['checkout_url'] as String?,
      hasHistoricalUnresolvedAttempt: hasUnresolved,
      hasDisputedAttempt: hasDisputed,
      hasQuarantinedAttempt: hasQuarantined,
      hasSucceededAttempt: hasSucceeded,
      amountCents: (latest?['amount_cents'] as num?)?.round(),
      currency: latest?['currency'] as String?,
      orderTotal: (order['total'] as num?)?.round(),
      attemptIds: attemptIds,
    );
  }
}

class PaymentException implements Exception {
  const PaymentException(this.message);

  final String message;

  @override
  String toString() => message;
}
