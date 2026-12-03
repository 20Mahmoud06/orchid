import 'dart:async';
import 'package:ORCHID/features/payment/view/widgets/payment_pending/payment_pending_args.dart';
import 'package:ORCHID/features/payment/data/wallet_payment_tab.dart';
import 'package:flutter/material.dart';
import '../../core/app_keys.dart';
import '../../core/router/app_routes.dart';
import '../../shared/widgets/app_snack_bar.dart';
import '../order/cubit/orders_cubit.dart';
import 'cubit/checkout_cubit.dart';
import 'checkout_submission_guard.dart';

final _checkoutSubmissionGuard = CheckoutSubmissionGuard();

/// Submits the pending checkout to Supabase.
///
/// Cash on Delivery keeps the existing spinner + confirmation screen. Online
/// payments (Card and Mobile Wallet) create the order first, then hand off to
/// Paymob Unified Checkout and a status screen that waits for the verified
/// webhook. There is no fake success delay on online payment paths.
Future<void> submitCheckoutAndConfirm(
  BuildContext context, {
  required String paymentMethod,
  String? walletPhone,
  WalletPaymentTab? walletPaymentTab,
}) async {
  if (!_checkoutSubmissionGuard.tryAcquire()) {
    walletPaymentTab?.close();
    return;
  }
  var walletTabTransferred = false;
  final messenger = scaffoldMessengerKey.currentState;
  CheckoutCubit.instance.setPaymentMethod(paymentMethod);

  showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => const Center(child: CircularProgressIndicator()),
  );

  try {
    final placed = await CheckoutCubit.instance.submitOrder();

    if (!CheckoutCubit.instance.ownsCurrentSession(placed.ownerId)) {
      if (context.mounted) Navigator.of(context).pop();
      if (messenger != null) {
        showAppSnackBarWith(
          messenger,
          'Sign back in to recover your completed order.',
          isError: true,
        );
      }
      return;
    }

    // Keep the history fresh so a new order shows up without a hot reload.
    unawaited(OrdersCubit.instance.load(force: true));

    if (placed.paymentMethod == 'card' || placed.paymentMethod == 'wallet') {
      if (!context.mounted) return;
      Navigator.of(context).pop(); // dismiss the loading dialog
      Navigator.of(context).pushNamed(
        AppRoutes.paymentPending,
        arguments: PaymentPendingArgs(
          orderId: placed.id,
          orderCode: placed.code,
          walletPhone: walletPhone,
          paymentMethod: placed.paymentMethod,
          autoStart: !placed.isRecovery,
          recoveredOrder: placed.isRecovery,
          ownerId: placed.ownerId,
          walletPaymentTab: placed.paymentMethod == 'wallet'
              ? walletPaymentTab
              : null,
        ),
      );
      walletTabTransferred = placed.paymentMethod == 'wallet';
      return;
    }

    // Cash on Delivery keeps the short progress moment used by the original
    // checkout. Paymob never uses this path.
    await Future<void>.delayed(const Duration(milliseconds: 2500));
    if (!context.mounted) return;
    if (!CheckoutCubit.instance.ownsCurrentSession(placed.ownerId)) {
      Navigator.of(context).pop();
      if (messenger != null) {
        showAppSnackBarWith(
          messenger,
          'Sign back in to recover your completed order.',
          isError: true,
        );
      }
      return;
    }
    Navigator.of(context).pop(); // dismiss the loading dialog
    Navigator.of(
      context,
    ).pushNamedAndRemoveUntil(AppRoutes.confirm, (_) => false);
    unawaited(CheckoutCubit.instance.acknowledgeOrderHandoff(placed));
  } on CheckoutException catch (error) {
    if (context.mounted) Navigator.of(context).pop();
    if (messenger != null) {
      showAppSnackBarWith(messenger, error.message, isError: true);
    }
  } catch (_) {
    if (context.mounted) Navigator.of(context).pop();
    if (messenger != null) {
      showAppSnackBarWith(
        messenger,
        'Could not place your order. Check your connection and try again.',
        isError: true,
      );
    }
  } finally {
    if (!walletTabTransferred) walletPaymentTab?.close();
    _checkoutSubmissionGuard.release();
  }
}
