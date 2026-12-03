import 'dart:async';

import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../../core/app_keys.dart';
import '../../../../core/router/app_routes.dart';
import '../../../../core/utils/viewport.dart';
import '../../../../features/checkout/checkout_flow.dart';
import '../../../../features/checkout/cubit/checkout_cubit.dart';
import '../../../../features/order/cubit/orders_cubit.dart';
import '../../../../shared/widgets/app_snack_bar.dart';
import '../../../../shared/widgets/owned_loading_dialog.dart';
import '../../data/paymob_payment_repository.dart';
import '../../models/existing_order_payment_args.dart';
import '../../models/payment_method.dart';
import '../widgets/cash_confirmation_dialog.dart';
import '../widgets/payment_mobile_view.dart';
import '../widgets/payment_pending/payment_pending_args.dart';
import '../widgets/web/payment_web_view.dart';
import '../widgets/web/web_payment_widgets.dart';

/// Payment screen matching the Orchid Figma design.
class PaymentScreen extends StatefulWidget {
  final VoidCallback? onBackPressed;
  final ExistingOrderPaymentArgs? existingOrder;
  final PaymobPaymentRepository? paymentRepository;
  final bool Function()? ownerIsActive;

  const PaymentScreen({
    super.key,
    this.onBackPressed,
    this.existingOrder,
    this.paymentRepository,
    this.ownerIsActive,
  });

  @override
  State<PaymentScreen> createState() => _PaymentScreenState();
}

class _PaymentScreenState extends State<PaymentScreen> {
  late PaymentMethod _selected;
  bool _submitting = false;
  String? _ownerId;

  bool get _ownerStillActive {
    final check = widget.ownerIsActive;
    if (check != null) return check();
    return _ownerId != null &&
        Supabase.instance.client.auth.currentUser?.id == _ownerId;
  }

  PaymobPaymentRepository get _repository =>
      widget.paymentRepository ?? const PaymobPaymentRepository();

  @override
  void initState() {
    super.initState();
    _ownerId =
        widget.existingOrder?.ownerId ??
        Supabase.instance.client.auth.currentUser?.id;
    _selected = switch (widget.existingOrder?.initialMethod) {
      'card' => PaymentMethod.card,
      'wallet' => PaymentMethod.wallet,
      _ => PaymentMethod.cash,
    };
  }

  Future<void> _onConfirm() async {
    final existing = widget.existingOrder;
    if (existing != null && !_ownerStillActive) return;
    if (existing != null) {
      switch (_selected) {
        case PaymentMethod.cash:
          await _showCashConfirmationDialog(context);
          break;
        case PaymentMethod.card:
          await _continueExistingOrderCard(existing);
          break;
        case PaymentMethod.wallet:
          Navigator.pushNamed(context, AppRoutes.myWallet, arguments: existing);
          break;
      }
      return;
    }

    switch (_selected) {
      case PaymentMethod.cash:
        await _showCashConfirmationDialog(context);
        break;
      case PaymentMethod.card:
        // Paymob Unified Checkout collects the card data on Paymob's page.
        // The app never handles or stores raw card details.
        await submitCheckoutAndConfirm(context, paymentMethod: 'card');
        break;
      case PaymentMethod.wallet:
        Navigator.pushNamed(context, AppRoutes.myWallet);
        break;
    }
  }

  Future<void> _continueExistingOrderCard(
    ExistingOrderPaymentArgs existing,
  ) async {
    if (_submitting || !_ownerStillActive) return;
    _submitting = true;
    final messenger = scaffoldMessengerKey.currentState;
    final loadingDialog = OwnedLoadingDialog.show(context);

    try {
      await _repository.changeOrderPaymentMethod(
        orderId: existing.orderId,
        paymentMethod: 'card',
      );
      if (!mounted || !_ownerStillActive) return;
      loadingDialog.dismiss();
      Navigator.of(context).pushNamed(
        AppRoutes.paymentPending,
        arguments: PaymentPendingArgs(
          orderId: existing.orderId,
          orderCode: existing.orderCode,
          paymentMethod: 'card',
          autoStart: true,
          returnToPaymentSelection: true,
          ownerId: _ownerId,
        ),
      );
    } catch (error) {
      loadingDialog.dismiss();
      if (!_ownerStillActive) return;
      if (messenger != null) {
        showAppSnackBarWith(messenger, error.toString(), isError: true);
      }
    } finally {
      loadingDialog.dismiss();
      _submitting = false;
    }
  }

  Future<void> _continueExistingOrderCash(
    ExistingOrderPaymentArgs existing,
  ) async {
    if (_submitting || !_ownerStillActive) return;
    _submitting = true;
    final messenger = scaffoldMessengerKey.currentState;
    final loadingDialog = OwnedLoadingDialog.show(context);

    try {
      await _repository.changeOrderPaymentMethod(
        orderId: existing.orderId,
        paymentMethod: 'cash',
      );
      if (!mounted || !_ownerStillActive) return;
      unawaited(OrdersCubit.instance.load(force: true));
      CheckoutCubit.instance.restoreConfirmedOrder(
        orderId: existing.orderId,
        orderCode: existing.orderCode,
        ownerId: _ownerId,
      );
      await Future<void>.delayed(const Duration(milliseconds: 2500));
      if (!mounted || !_ownerStillActive) return;
      loadingDialog.dismiss();
      Navigator.of(context).pushNamedAndRemoveUntil(
        AppRoutes.confirm,
        (_) => false,
        arguments: existing.orderCode,
      );
    } catch (error) {
      loadingDialog.dismiss();
      if (!_ownerStillActive) return;
      if (messenger != null) {
        showAppSnackBarWith(messenger, error.toString(), isError: true);
      }
    } finally {
      loadingDialog.dismiss();
      _submitting = false;
    }
  }

  Future<void> _showCashConfirmationDialog(BuildContext context) async {
    final existing = widget.existingOrder;
    return showDialog<void>(
      context: context,
      builder: (ctx) {
        void onConfirmCash() {
          Navigator.of(ctx).pop();
          if (existing != null) {
            _continueExistingOrderCash(existing);
          } else {
            submitCheckoutAndConfirm(context, paymentMethod: 'cash');
          }
        }

        // The web build pins `MediaQuery.size` to the phone design size, so the
        // desktop decision has to read the real viewport. Mobile is unchanged.
        if (isWideViewport(ctx)) {
          return WebCashConfirmationDialog(
            onCancel: () => Navigator.of(ctx).pop(),
            onConfirm: onConfirmCash,
          );
        }
        return CashConfirmationDialog(
          onCancel: () => Navigator.of(ctx).pop(),
          onConfirm: onConfirmCash,
        );
      },
    );
  }

  void _selectMethod(PaymentMethod method) {
    setState(() => _selected = method);
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        // Desktop-first web presentation (>= 768px). Narrow viewports keep the
        // untouched Orchid mobile layout.
        if (constraints.maxWidth >= 768) {
          return PaymentWebView(
            selected: _selected,
            onMethodSelected: _selectMethod,
            onConfirm: _onConfirm,
            onBackPressed: widget.onBackPressed,
          );
        }
        return PaymentMobileView(
          selected: _selected,
          onMethodSelected: _selectMethod,
          onConfirm: _onConfirm,
          onBackPressed: widget.onBackPressed,
        );
      },
    );
  }
}
