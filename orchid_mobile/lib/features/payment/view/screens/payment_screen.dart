import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:ionicons/ionicons.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../../../core/app_keys.dart';
import '../../../../core/constants/app_assets.dart';
import '../../../../core/constants/app_colors.dart';
import '../../../../core/constants/app_fonts.dart';
import '../../../../core/router/app_routes.dart';
import '../../../../features/checkout/checkout_flow.dart';
import '../../../../features/checkout/cubit/checkout_cubit.dart';
import '../../../../features/checkout/cubit/checkout_state.dart';
import '../../../../shared/widgets/custom_app_bar.dart';
import '../../../../shared/widgets/custom_button.dart';
import '../../../../shared/widgets/custom_text.dart';
import '../../../../shared/widgets/owned_loading_dialog.dart';
import '../../../../shared/widgets/message_option_card.dart';
import '../../../../shared/widgets/test_payment_guidance.dart';
import '../../../order/cubit/orders_cubit.dart';
import '../../data/paymob_payment_repository.dart';
import '../../models/existing_order_payment_args.dart';
import 'payment_pending_screen.dart';

/// Payment screen matching the Orchid Figma design.
///
/// It creates an order from the current draft (cart / bouquet checkout), or —
/// when [existingOrder] is supplied — changes the payment method of an already
/// created unpaid order through the backend RPC without creating a new one.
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
  /// Method chosen for an existing order. A new-order checkout keeps using
  /// [CheckoutCubit] so the rest of the draft flow is untouched.
  String _existingMethod = 'cash';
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
    final existing = widget.existingOrder;
    _ownerId =
        existing?.ownerId ?? Supabase.instance.client.auth.currentUser?.id;
    if (existing != null) {
      _existingMethod = switch (existing.initialMethod) {
        'card' => 'card',
        'wallet' => 'wallet',
        _ => 'cash',
      };
      return;
    }
    // A fresh payment screen always starts on cash, even if a previous
    // checkout attempt left another method selected.
    CheckoutCubit.instance.setPaymentMethod('cash');
  }

  void _selectMethod(String method) {
    if (widget.existingOrder != null) {
      setState(() => _existingMethod = method);
      return;
    }
    CheckoutCubit.instance.setPaymentMethod(method);
  }

  Future<void> _onConfirm(BuildContext context) async {
    if (widget.existingOrder != null && !_ownerStillActive) return;
    final existing = widget.existingOrder;
    final method = existing != null
        ? _existingMethod
        : CheckoutCubit.instance.state.paymentMethod;

    if (existing != null) {
      switch (method) {
        case 'cash':
          await _showCashConfirmationDialog(
            context,
            () => _continueExistingOrderCash(existing),
          );
          break;
        case 'card':
          await _continueExistingOrderCard(existing);
          break;
        case 'wallet':
          Navigator.pushNamed(context, AppRoutes.myWallet, arguments: existing);
          break;
      }
      return;
    }

    switch (method) {
      case 'cash':
        await _showCashConfirmationDialog(
          context,
          () => submitCheckoutAndConfirm(context, paymentMethod: 'cash'),
        );
        break;
      case 'card':
        // Paymob Unified Checkout collects the card data on Paymob's page.
        // The app never handles or stores raw card details.
        await submitCheckoutAndConfirm(context, paymentMethod: 'card');
        break;
      case 'wallet':
        Navigator.pushNamed(context, AppRoutes.myWallet);
        break;
    }
  }

  /// Persists the switch to Paymob card through the backend RPC, then opens the
  /// existing order's payment status screen. No new order is created.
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
      // The persisted method changed: refresh the history list so it does not
      // keep showing the previous one. Failure of this refresh must not block
      // the payment flow, so it is fire-and-forget.
      unawaited(OrdersCubit.instance.load(force: true));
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
      messenger?.hideCurrentSnackBar();
      messenger?.showSnackBar(
        SnackBar(
          content: CustomText(
            text: error.toString(),
            textColor: AppColors.white,
          ),
          behavior: SnackBarBehavior.floating,
        ),
      );
    } finally {
      loadingDialog.dismiss();
      _submitting = false;
    }
  }

  /// Persists the switch to Cash on Delivery, then shows the order as
  /// confirmed. Cash never opens a gateway and never re-creates the order.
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
      Navigator.of(
        context,
      ).pushNamedAndRemoveUntil(AppRoutes.confirm, (_) => false);
    } catch (error) {
      loadingDialog.dismiss();
      if (!_ownerStillActive) return;
      messenger?.hideCurrentSnackBar();
      messenger?.showSnackBar(
        SnackBar(
          content: CustomText(
            text: error.toString(),
            textColor: AppColors.white,
          ),
          behavior: SnackBarBehavior.floating,
        ),
      );
    } finally {
      loadingDialog.dismiss();
      _submitting = false;
    }
  }

  Future<void> _showCashConfirmationDialog(
    BuildContext context,
    VoidCallback onConfirmCash,
  ) async {
    return showDialog<void>(
      context: context,
      builder: (ctx) {
        return Dialog(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20.r),
          ),
          backgroundColor: AppColors.background,
          child: Padding(
            padding: EdgeInsets.symmetric(horizontal: 24.w, vertical: 28.h),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 64.r,
                  height: 64.r,
                  decoration: BoxDecoration(
                    color: AppColors.textFieldPink,
                    shape: BoxShape.circle,
                  ),
                  child: Icon(
                    Ionicons.cash_outline,
                    size: 32.r,
                    color: AppColors.black,
                  ),
                ),
                SizedBox(height: 16.h),
                CustomText(
                  text: 'Confirm Cash Payment',
                  fontFamily: AppFonts.goudyOldStyle,
                  fontSize: 20.sp,
                  fontWeight: FontWeight.w700,
                  textColor: AppColors.black,
                ),
                SizedBox(height: 12.h),
                CustomText(
                  text:
                      'You will pay in cash upon delivery. Do you want to confirm this order?',
                  fontFamily: AppFonts.goudyOldStyle,
                  fontSize: 14.sp,
                  textColor: AppColors.textPrimary,
                  textAlign: TextAlign.center,
                ),
                SizedBox(height: 24.h),
                Row(
                  children: [
                    Expanded(
                      child: CustomButton(
                        label: 'CANCEL',
                        fontFamily: AppFonts.goudyOldStyle,
                        fontSize: 16.sp,
                        fontWeight: FontWeight.bold,
                        textColor: AppColors.black,
                        backgroundColor: AppColors.white,
                        height: 48.h,
                        borderRadius: BorderRadius.circular(12.r),
                        boxShadow: const [],
                        onPressed: () => Navigator.of(ctx).pop(),
                      ),
                    ),
                    SizedBox(width: 12.w),
                    Expanded(
                      child: CustomButton(
                        label: 'CONFIRM',
                        fontFamily: AppFonts.goudyOldStyle,
                        fontSize: 16.sp,
                        fontWeight: FontWeight.bold,
                        textColor: AppColors.black,
                        backgroundColor: AppColors.textFieldPink,
                        height: 48.h,
                        borderRadius: BorderRadius.circular(12.r),
                        boxShadow: const [],
                        onPressed: () {
                          Navigator.of(ctx).pop();
                          onConfirmCash();
                        },
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    return BlocBuilder<CheckoutCubit, CheckoutState>(
      bloc: CheckoutCubit.instance,
      builder: (context, state) {
        final selected = widget.existingOrder != null
            ? _existingMethod
            : state.paymentMethod;
        return Scaffold(
          backgroundColor: AppColors.background,
          body: SafeArea(
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: 20.w, vertical: 10.h),
              child: Column(
                children: [
                  CustomAppBar.orchid(
                    title: 'Order Summary',
                    onBackPressed: widget.onBackPressed,
                  ),
                  SizedBox(height: 20.h),
                  Expanded(
                    child: SingleChildScrollView(
                      child: Column(
                        children: [
                          Container(
                            width: double.infinity,
                            padding: EdgeInsets.all(20.w),
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(10.r),
                              border: Border.all(
                                color: AppColors.incrementButton,
                                width: 1.w,
                              ),
                            ),
                            child: Image.asset(
                              AppAssets.payment,
                              width: 300.w,
                              height: 300.h,
                              fit: BoxFit.contain,
                            ),
                          ),
                          SizedBox(height: 50.h),
                          MessageOptionCard(
                            icon: Ionicons.cash_outline,
                            label: 'cash',
                            isSelected: selected == 'cash',
                            isEnabledStyle: true,
                            onTap: () => _selectMethod('cash'),
                          ),
                          SizedBox(height: 18.h),
                          MessageOptionCard(
                            customIcon: selected == 'card'
                                ? Image.asset(
                                    AppAssets.visaBlackIcon,
                                    width: 30.w,
                                    height: 30.h,
                                  )
                                : Image.asset(
                                    AppAssets.visaGreyIcon,
                                    width: 30.w,
                                    height: 30.h,
                                  ),
                            label: 'credit \\ debit card',
                            isSelected: selected == 'card',
                            isEnabledStyle: true,
                            onTap: () => _selectMethod('card'),
                          ),
                          if (selected == 'card') ...[
                            SizedBox(height: 12.h),
                            TestPaymentGuidance(kind: TestPaymentKind.card),
                          ],
                          SizedBox(height: 18.h),
                          MessageOptionCard(
                            icon: Ionicons.wallet_outline,
                            label: 'wallet',
                            isSelected: selected == 'wallet',
                            isEnabledStyle: true,
                            onTap: () => _selectMethod('wallet'),
                          ),
                          if (selected == 'wallet') ...[
                            SizedBox(height: 18.h),
                            TestPaymentGuidance(kind: TestPaymentKind.wallet),
                          ],
                        ],
                      ),
                    ),
                  ),
                  SizedBox(
                    key: const ValueKey('payment-confirm-spacing'),
                    height: selected == 'card' || selected == 'wallet'
                        ? 18.h
                        : 0,
                  ),
                  CustomButton(
                    label: 'CONFIRM',
                    fontFamily: AppFonts.goudyOldStyle,
                    fontSize: 18.sp,
                    fontWeight: FontWeight.bold,
                    textColor: AppColors.black,
                    backgroundColor: AppColors.textFieldPink,
                    height: 52.h,
                    borderRadius: BorderRadius.circular(16.r),
                    boxShadow: const [],
                    onPressed: () => _onConfirm(context),
                  ),
                  SizedBox(height: 24.h),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}
