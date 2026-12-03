import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../data/kashier_payment_repository.dart';
import '../data/paymob_payment_repository.dart';
import '../models/paymob_payment.dart';
import 'paymob_payment_state.dart';

/// Coordinates backend-created checkouts and authoritative status checks.
/// Routes wallet payments to [KashierPaymentRepository] and card/other payments
/// to [PaymobPaymentRepository]. It never marks a payment successful on its
/// own: only `orders.payment_status = paid` (written by the webhook RPC) does
/// that.
class PaymobPaymentCubit extends Cubit<PaymobPaymentState> {
  PaymobPaymentCubit({
    PaymobPaymentRepository? repository,
    KashierPaymentRepository? kashierRepository,
    this.ownerId,
    this.scopedOrderId,
    bool Function()? ownerActive,
  }) : _repository = repository ?? const PaymobPaymentRepository(),
       _kashierRepository =
           kashierRepository ?? const KashierPaymentRepository(),
       _ownerActive =
           ownerActive ??
           (() =>
               ownerId == null ||
               Supabase.instance.client.auth.currentUser?.id == ownerId),
       super(const PaymobPaymentState());

  static final PaymobPaymentCubit instance = PaymobPaymentCubit();

  final String? ownerId;
  final String? scopedOrderId;
  final bool Function() _ownerActive;

  bool _allowsOrder(String orderId) =>
      scopedOrderId == null ||
      (scopedOrderId == orderId && ownerId != null && _ownerActive());

  final PaymobPaymentRepository _repository;
  final KashierPaymentRepository _kashierRepository;
  bool _refreshing = false;
  final Set<String> _unresolvedOrderIds = <String>{};

  Future<PaymentCheckout?> start(
    String orderId, {
    String? paymentMethod,
    String? walletPhone,
  }) async {
    if (!_allowsOrder(orderId)) return null;
    if (state.phase == PaymobPaymentPhase.creating) {
      return state.checkout;
    }

    // Never initiate a new chargeable checkout for an order in needsReview or quarantined state.
    if (_unresolvedOrderIds.contains(orderId) ||
        (state.phase == PaymobPaymentPhase.needsReview &&
            state.snapshot?.orderId != null &&
            state.snapshot!.orderId == orderId)) {
      if (state.phase != PaymobPaymentPhase.needsReview) {
        emit(
          state.copyWith(
            phase: PaymobPaymentPhase.needsReview,
            message:
                state.message ??
                'This order requires review before payment can proceed.',
          ),
        );
      }
      return null;
    }

    // Protect active/unresolved/historical-non-terminal Paymob orders from being
    // routed to Kashier. Terminal unpaid Paymob attempts may safely switch to
    // Kashier Wallet once the backend confirms eligibility.
    if (paymentMethod == 'wallet' &&
        state.snapshot?.latestAttemptProvider == 'paymob' &&
        state.snapshot?.canSwitchPaymentMethod != true) {
      _unresolvedOrderIds.add(orderId);
      emit(
        state.copyWith(
          phase: PaymobPaymentPhase.needsReview,
          message:
              'A previous payment for this order was started with Paymob. Please check your order history.',
        ),
      );
      return null;
    }

    emit(const PaymobPaymentState(phase: PaymobPaymentPhase.creating));

    try {
      final checkout = paymentMethod == 'wallet'
          ? await _kashierRepository.createCheckout(orderId)
          : await _repository.createCheckout(orderId, walletPhone: walletPhone);
      if (isClosed) return null;
      if (!_allowsOrder(orderId)) return null;
      emit(
        PaymobPaymentState(
          phase: PaymobPaymentPhase.awaiting,
          checkout: checkout,
        ),
      );
      return checkout;
    } on PaymentException catch (error) {
      if (isClosed || !_allowsOrder(orderId)) return null;

      // The backend may have quarantined the attempt while we were calling it,
      // or a late webhook may have settled the order, or an active payment
      // is already in progress. Re-read the authoritative state before showing an error.
      PaymentSnapshot? snapshot;
      if (_shouldReconcile(error.message)) {
        try {
          snapshot = await _repository.fetchStatus(orderId);
        } catch (_) {
          // Keep the safe backend message.
        }
        if (isClosed || !_allowsOrder(orderId)) return null;
        if (snapshot != null) {
          if (snapshot.isPaid) {
            _unresolvedOrderIds.remove(orderId);
            emit(
              PaymobPaymentState(
                phase: PaymobPaymentPhase.confirmed,
                snapshot: snapshot,
              ),
            );
            return null;
          }
          if (snapshot.isTerminalUnpaid) {
            _unresolvedOrderIds.remove(orderId);
          }
          if (snapshot.isQuarantined || snapshot.needsReview) {
            _unresolvedOrderIds.add(orderId);
            final nonRetryMessage = error.message.isNotEmpty
                ? error.message
                : (snapshot.isQuarantined
                      ? 'Payment status could not be confirmed. Please check again in a few minutes.'
                      : 'Payment requires review. Please contact support with your order code.');
            emit(
              PaymobPaymentState(
                phase: PaymobPaymentPhase.needsReview,
                snapshot: snapshot,
                message: nonRetryMessage,
              ),
            );
            return null;
          }
          if (snapshot.isPending) {
            emit(
              PaymobPaymentState(
                phase: PaymobPaymentPhase.awaiting,
                snapshot: snapshot,
              ),
            );
            return null;
          }
        }
      }

      emit(
        PaymobPaymentState(
          phase: PaymobPaymentPhase.error,
          snapshot: snapshot,
          message: error.message,
        ),
      );
      return null;
    } catch (_) {
      if (isClosed || !_allowsOrder(orderId)) return null;
      emit(
        const PaymobPaymentState(
          phase: PaymobPaymentPhase.error,
          message:
              'Could not start the payment. Check your connection and try again.',
        ),
      );
      return null;
    }
  }

  Future<void> refresh(String orderId, {bool force = false}) async {
    if (!_allowsOrder(orderId)) return;
    if (_refreshing || (!force && state.phase == PaymobPaymentPhase.confirmed))
      return;
    _refreshing = true;
    try {
      final snapshot = await _repository.fetchStatus(orderId);
      if (isClosed) return;
      if (!_allowsOrder(orderId)) return;

      final PaymobPaymentPhase phase;
      if (snapshot.isPaid) {
        _unresolvedOrderIds.remove(orderId);
        phase = PaymobPaymentPhase.confirmed;
      } else if (snapshot.isQuarantined || snapshot.needsReview) {
        _unresolvedOrderIds.add(orderId);
        phase = PaymobPaymentPhase.needsReview;
      } else if (snapshot.isTerminalUnpaid) {
        _unresolvedOrderIds.remove(orderId);
        phase = PaymobPaymentPhase.failed;
      } else if (_unresolvedOrderIds.contains(orderId)) {
        // Retain marker conservatively if transition is ambiguous or order is still pending.
        phase = PaymobPaymentPhase.needsReview;
      } else if (snapshot.isFailed || snapshot.isCanceled) {
        phase = PaymobPaymentPhase.failed;
      } else if (snapshot.isPending || snapshot.isUnknown) {
        phase = PaymobPaymentPhase.awaiting;
      } else {
        // Any unclassified state must fail closed into needsReview.
        _unresolvedOrderIds.add(orderId);
        phase = PaymobPaymentPhase.needsReview;
      }

      emit(
        state.copyWith(phase: phase, snapshot: snapshot, clearMessage: true),
      );
    } on PaymentException catch (error) {
      if (isClosed ||
          !_allowsOrder(orderId) ||
          state.phase == PaymobPaymentPhase.confirmed)
        return;
      // Keep polling on a transient status error, but show it in the UI.
      emit(state.copyWith(message: error.message));
    } finally {
      _refreshing = false;
    }
  }

  void markLaunchFailed() {
    if (isClosed || (scopedOrderId != null && !_ownerActive())) return;
    emit(
      state.copyWith(
        message:
            'The payment page could not be opened. Tap "Reopen payment page" to try again.',
      ),
    );
  }

  void attachExistingCheckout(PaymentCheckout checkout) {
    if (isClosed || !_allowsOrder(checkout.orderId)) return;
    emit(
      state.copyWith(phase: PaymobPaymentPhase.awaiting, checkout: checkout),
    );
  }

  void reset() {
    if (isClosed || (scopedOrderId != null && !_ownerActive())) return;
    emit(const PaymobPaymentState());
  }

  bool _shouldReconcile(String message) {
    final lower = message.toLowerCase();
    return lower.contains('not confirmed') ||
        lower.contains('outcome is unknown') ||
        lower.contains('could not confirm') ||
        lower.contains('already been paid') ||
        lower.contains('already paid') ||
        lower.contains('quarantin') ||
        lower.contains('in progress') ||
        lower.contains('active attempt') ||
        lower.contains('previous payment');
  }
}
