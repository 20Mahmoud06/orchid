import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:ionicons/ionicons.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../../core/constants/app_assets.dart';
import '../../../../core/constants/app_colors.dart';
import '../../../../core/constants/app_fonts.dart';
import '../../../../core/router/app_routes.dart';
import '../../../../core/utils/egyptian_phone_utils.dart';
import '../../../../features/auth/cubit/auth_cubit.dart';
import '../../../../features/checkout/checkout_flow.dart';
import '../../../../features/checkout/cubit/checkout_cubit.dart';
import '../../../../features/order/cubit/orders_cubit.dart';
import '../../../../features/payment/data/paymob_payment_repository.dart';
import '../../../../features/payment/models/existing_order_payment_args.dart';
import '../../../../features/payment/view/screens/payment_pending_screen.dart';
import '../../../../shared/widgets/custom_app_bar.dart';
import '../../../../shared/widgets/custom_button.dart';
import '../../../../shared/widgets/custom_text.dart';
import '../../../../shared/widgets/owned_loading_dialog.dart';
import '../../../../shared/widgets/test_payment_guidance.dart';
import '../widgets/wallet_provider.dart';
import '../widgets/wallet_provider_dropdown.dart';

/// Egyptian mobile-wallet checkout screen.
///
/// This screen does NOT present a fake editable balance card. Instead it
/// collects the customer's mobile wallet phone number, suggests the provider
/// from the number prefix, allows a manual provider override (number
/// portability), and shows the actual order total that will be charged.
///
/// Wallet payments are always routed to Kashier (`kashier-create-session`),
/// never to Paymob: card/Visa is the only Paymob channel on mobile. The number
/// and provider chosen here are used only by this screen's own confirmation
/// UI; they are not forwarded to Kashier.
class MyWalletScreen extends StatefulWidget {
  final VoidCallback? onBackPressed;

  /// Set when the customer is changing the method of an already created unpaid
  /// order. The wallet flow then persists `wallet` through the backend RPC and
  /// opens that order's payment status instead of creating a new order.
  final ExistingOrderPaymentArgs? existingOrder;

  /// Injected in tests; production uses the real Supabase-backed repository.
  final PaymobPaymentRepository? paymentRepository;

  const MyWalletScreen({
    super.key,
    this.onBackPressed,
    this.existingOrder,
    this.paymentRepository,
  });

  /// Shown in the confirmation dialog. The wallet channel is Kashier, so this
  /// copy must never name Paymob or promise a Paymob OTP.
  static const String confirmProviderNotice =
      'You will continue to Kashier Wallet checkout to complete this payment.';

  /// Shown on the screen before the customer confirms. It must not claim that
  /// the entered number is transmitted to the provider.
  static const String walletSimNotice =
      'Wallet payments are processed through Kashier Wallet checkout. '
      'Keep access to the registered wallet SIM, since your mobile operator '
      'may ask you to approve the charge.';

  @override
  State<MyWalletScreen> createState() => _MyWalletScreenState();
}

class _MyWalletScreenState extends State<MyWalletScreen> {
  final TextEditingController _phoneController = TextEditingController();

  WalletProvider? _selectedProvider;
  bool _manualProviderOverride = false;
  bool _phoneError = false;
  bool _submitting = false;

  /// Authoritative amount read from the backend for an existing order. The
  /// history row the screen was opened with can be stale and is never used
  /// for Wallet confirmation.
  int? _authoritativeTotal;
  bool _refreshingTotal = false;
  bool _totalRefreshFailed = false;

  PaymobPaymentRepository get _repository =>
      widget.paymentRepository ?? const PaymobPaymentRepository();

  int? get _total => widget.existingOrder == null
      ? CheckoutCubit.instance.totalPrice
      : _authoritativeTotal;

  bool get _canConfirm =>
      !_submitting &&
      !_refreshingTotal &&
      (widget.existingOrder == null
          ? CheckoutCubit.instance.hasCompletePricing
          : _authoritativeTotal != null);

  @override
  void initState() {
    super.initState();
    _prefillPhone();
    _phoneController.addListener(_onPhoneChanged);
    if (widget.existingOrder != null) {
      unawaited(_refreshAuthoritativeTotal());
    }
  }

  /// Re-reads the order so the confirmation shows the amount the backend will
  /// actually charge instead of a possibly stale history row.
  Future<void> _refreshAuthoritativeTotal() async {
    final existing = widget.existingOrder;
    if (existing == null || _refreshingTotal) return;
    setState(() {
      _refreshingTotal = true;
      _totalRefreshFailed = false;
    });
    try {
      final snapshot = await _repository.fetchStatus(existing.orderId);
      if (!mounted) return;
      setState(() {
        _authoritativeTotal = snapshot.orderTotal;
        _totalRefreshFailed = snapshot.orderTotal == null;
        _refreshingTotal = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _totalRefreshFailed = true;
        _refreshingTotal = false;
      });
    }
  }

  @override
  void dispose() {
    _phoneController.removeListener(_onPhoneChanged);
    _phoneController.dispose();
    super.dispose();
  }

  void _prefillPhone() {
    // Pre-fill with the profile phone so the customer does not have to retype.
    final profilePhone = AuthCubit.instance.userProfile?.phone ?? '';
    final normalized = EgyptianPhoneUtils.normalize(profilePhone);
    if (normalized != null) {
      _phoneController.text = EgyptianPhoneUtils.formatDisplay(normalized);
      _suggestProvider(normalized);
    }
  }

  void _onPhoneChanged() {
    if (!_manualProviderOverride) {
      final raw = _phoneController.text;
      final suggested = EgyptianPhoneUtils.suggestProvider(raw);
      if (suggested != null) {
        final provider = WalletProvider.fromName(suggested);
        if (_selectedProvider?.name != provider.name) {
          setState(() => _selectedProvider = provider);
        }
      }
    }
    if (_phoneError) {
      setState(() => _phoneError = false);
    }
  }

  void _suggestProvider(String normalized) {
    final suggested = EgyptianPhoneUtils.suggestProvider(normalized);
    if (suggested != null) {
      _selectedProvider = WalletProvider.fromName(suggested);
    }
  }

  void _onProviderChanged(WalletProvider provider) {
    setState(() {
      _selectedProvider = provider;
      _manualProviderOverride = true;
    });
  }

  void _handleConfirm() {
    if (!_canConfirm) return;
    final raw = _phoneController.text;
    final normalized = EgyptianPhoneUtils.normalize(raw);
    final messenger = ScaffoldMessenger.of(context);

    if (normalized == null) {
      setState(() => _phoneError = true);
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(
          const SnackBar(
            content: CustomText(
              text:
                  'Please enter a valid Egyptian mobile number (e.g. 010 1234 5678).',
              textColor: AppColors.white,
            ),
            behavior: SnackBarBehavior.floating,
          ),
        );
      return;
    }

    if (_selectedProvider == null) {
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(
          const SnackBar(
            content: CustomText(
              text: 'Please select your wallet provider.',
              textColor: AppColors.white,
            ),
            behavior: SnackBarBehavior.floating,
          ),
        );
      return;
    }

    _showConfirmDialog(context, normalized);
  }

  /// Persists `wallet` for the existing order through the backend RPC, then
  /// continues to its payment status screen. Nothing new is ordered or charged
  /// here: the gateway session is created by that screen.
  Future<void> _continueExistingOrderWallet(
    ExistingOrderPaymentArgs existing,
    String walletPhone,
  ) async {
    if (_submitting ||
        (existing.ownerId != null &&
            Supabase.instance.client.auth.currentUser?.id !=
                existing.ownerId)) {
      return;
    }
    _submitting = true;
    final messenger = ScaffoldMessenger.of(context);
    final loadingDialog = OwnedLoadingDialog.show(context);

    try {
      await _repository.changeOrderPaymentMethod(
        orderId: existing.orderId,
        paymentMethod: 'wallet',
      );
      if (!mounted ||
          (existing.ownerId != null &&
              Supabase.instance.client.auth.currentUser?.id !=
                  existing.ownerId)) {
        return;
      }
      // Keep Order History in step with the method that was just persisted.
      unawaited(OrdersCubit.instance.load(force: true));
      if (!mounted) return;
      loadingDialog.dismiss();
      Navigator.of(context).pushReplacementNamed(
        AppRoutes.paymentPending,
        arguments: PaymentPendingArgs(
          orderId: existing.orderId,
          orderCode: existing.orderCode,
          walletPhone: walletPhone,
          paymentMethod: 'wallet',
          autoStart: true,
          returnToPaymentSelection: true,
          ownerId: existing.ownerId,
        ),
      );
    } catch (error) {
      loadingDialog.dismiss();
      if (existing.ownerId != null &&
          Supabase.instance.client.auth.currentUser?.id != existing.ownerId) {
        return;
      }
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(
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

  Future<void> _showConfirmDialog(
    BuildContext context,
    String walletPhone,
  ) async {
    final existing = widget.existingOrder;
    final total = _total;
    if (total == null) return;
    final provider = _selectedProvider!;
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
                    color: provider.lightColor,
                    shape: BoxShape.circle,
                  ),
                  child: Icon(
                    provider.icon ?? Ionicons.wallet_outline,
                    size: 32.r,
                    color: provider.brandColor,
                  ),
                ),
                SizedBox(height: 16.h),
                CustomText(
                  text: 'Confirm ${provider.name} Payment',
                  fontFamily: AppFonts.goudyOldStyle,
                  fontSize: 20.sp,
                  fontWeight: FontWeight.w700,
                  textColor: AppColors.black,
                  textAlign: TextAlign.center,
                ),
                SizedBox(height: 12.h),
                CustomText(
                  text: 'EGP ${total.toStringAsFixed(2)}',
                  fontFamily: AppFonts.goudyOldStyle,
                  fontSize: 26.sp,
                  fontWeight: FontWeight.bold,
                  textColor: AppColors.primary,
                ),
                SizedBox(height: 6.h),
                CustomText(
                  text:
                      'will be charged from ${EgyptianPhoneUtils.formatDisplay(walletPhone)}',
                  fontSize: 14.sp,
                  textColor: AppColors.textSecondary,
                  textAlign: TextAlign.center,
                ),
                SizedBox(height: 20.h),
                Container(
                  padding: EdgeInsets.symmetric(
                    horizontal: 14.w,
                    vertical: 10.h,
                  ),
                  decoration: BoxDecoration(
                    color: const Color(0xFFFFF8E1),
                    borderRadius: BorderRadius.circular(8.r),
                    border: Border.all(color: const Color(0xFFFFECB3)),
                  ),
                  child: const CustomText(
                    text: MyWalletScreen.confirmProviderNotice,
                    fontSize: 12,
                    textColor: Color(0xFF7B5800),
                    textAlign: TextAlign.center,
                  ),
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
                        onPressed: _canConfirm
                            ? () {
                                if (!_canConfirm) return;
                                Navigator.of(ctx).pop();
                                if (existing != null) {
                                  _continueExistingOrderWallet(
                                    existing,
                                    walletPhone,
                                  );
                                } else {
                                  submitCheckoutAndConfirm(
                                    context,
                                    paymentMethod: 'wallet',
                                    walletPhone: walletPhone,
                                  );
                                }
                              }
                            : null,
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
    final total = _total;

    return Scaffold(
      backgroundColor: AppColors.background,
      body: SafeArea(
        child: SingleChildScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: EdgeInsets.symmetric(horizontal: 18.w, vertical: 10.h),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              CustomAppBar.orchid(
                title: 'mobile wallet',
                onBackPressed: widget.onBackPressed,
                centerWidget: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    CustomText(
                      text: 'mobile wallet',
                      fontFamily: AppFonts.goudyOldStyle,
                      fontSize: 24.sp,
                      fontWeight: FontWeight.w400,
                      textColor: AppColors.black,
                    ),
                  ],
                ),
              ),
              SizedBox(height: 16.h),
              const TestPaymentGuidance(kind: TestPaymentKind.wallet),
              SizedBox(height: 16.h),
              Image.asset(
                AppAssets.myWallet,
                width: 240.w,
                height: 180.h,
                fit: BoxFit.contain,
              ),
              SizedBox(height: 20.h),

              // ── Order total (display only, never editable) ──────────────────
              Container(
                padding: EdgeInsets.symmetric(horizontal: 16.w, vertical: 14.h),
                decoration: BoxDecoration(
                  color: AppColors.white,
                  borderRadius: BorderRadius.circular(14.r),
                  border: Border.all(
                    color: AppColors.primary.withValues(alpha: 0.25),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        CustomText(
                          text: 'Amount to pay',
                          fontSize: 15.sp,
                          fontFamily: AppFonts.goudyOldStyle,
                          textColor: AppColors.textSecondary,
                        ),
                        CustomText(
                          text: total == null
                              ? 'EGP —'
                              : 'EGP ${total.toStringAsFixed(2)}',
                          fontSize: 20.sp,
                          fontFamily: AppFonts.goudyOldStyle,
                          fontWeight: FontWeight.bold,
                          textColor: AppColors.primary,
                        ),
                      ],
                    ),
                    if (widget.existingOrder != null) ...[
                      SizedBox(height: 6.h),
                      if (_refreshingTotal)
                        CustomText(
                          text: 'Checking the current order total…',
                          fontSize: 11.sp,
                          textColor: AppColors.textSecondary,
                        )
                      else if (_totalRefreshFailed)
                        Row(
                          children: [
                            Expanded(
                              child: CustomText(
                                text:
                                    'Could not refresh the current order total. Check the amount before paying.',
                                fontSize: 11.sp,
                                textColor: AppColors.redText,
                              ),
                            ),
                            TextButton(
                              onPressed: _refreshAuthoritativeTotal,
                              child: CustomText(
                                text: 'RETRY',
                                fontSize: 11.sp,
                                fontWeight: FontWeight.bold,
                                textColor: AppColors.primary,
                              ),
                            ),
                          ],
                        ),
                    ],
                  ],
                ),
              ),
              SizedBox(height: 20.h),

              // ── Wallet phone number ─────────────────────────────────────────
              CustomText(
                text: 'Wallet Phone Number',
                fontSize: 14.sp,
                fontFamily: AppFonts.goudyOldStyle,
                fontWeight: FontWeight.w600,
                textColor: AppColors.black,
              ),
              SizedBox(height: 8.h),
              TextField(
                controller: _phoneController,
                keyboardType: TextInputType.phone,
                inputFormatters: [
                  FilteringTextInputFormatter.allow(RegExp(r'[\d\s\+]')),
                ],
                decoration: InputDecoration(
                  hintText: 'e.g. 010 1234 5678',
                  hintStyle: TextStyle(
                    fontSize: 14.sp,
                    color: AppColors.textSecondary,
                  ),
                  prefixIcon: const Icon(
                    Ionicons.phone_portrait_outline,
                    color: AppColors.primary,
                  ),
                  filled: true,
                  fillColor: AppColors.white,
                  errorText: _phoneError
                      ? 'Please enter a valid 11-digit Egyptian number'
                      : null,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12.r),
                    borderSide: BorderSide(color: AppColors.primary),
                  ),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12.r),
                    borderSide: BorderSide(
                      color: _phoneError
                          ? Colors.red
                          : AppColors.primary.withValues(alpha: 0.3),
                    ),
                  ),
                  focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12.r),
                    borderSide: BorderSide(
                      color: AppColors.primary,
                      width: 1.5,
                    ),
                  ),
                  contentPadding: EdgeInsets.symmetric(
                    horizontal: 16.w,
                    vertical: 14.h,
                  ),
                ),
                style: TextStyle(fontSize: 15.sp, color: AppColors.black),
              ),
              SizedBox(height: 18.h),

              // ── Wallet provider ─────────────────────────────────────────────
              CustomText(
                text: 'Wallet Provider',
                fontSize: 14.sp,
                fontFamily: AppFonts.goudyOldStyle,
                fontWeight: FontWeight.w600,
                textColor: AppColors.black,
              ),
              SizedBox(height: 4.h),
              CustomText(
                text:
                    'Auto-suggested from your number — override if you have ported.',
                fontSize: 12.sp,
                textColor: AppColors.textSecondary,
              ),
              SizedBox(height: 8.h),
              WalletProviderDropdown(
                selectedProvider: _selectedProvider,
                onChanged: _onProviderChanged,
              ),
              SizedBox(height: 20.h),

              // ── Info notice ─────────────────────────────────────────────────
              Container(
                padding: EdgeInsets.symmetric(horizontal: 14.w, vertical: 12.h),
                decoration: BoxDecoration(
                  color: const Color(0xFFFFF8E1),
                  borderRadius: BorderRadius.circular(10.r),
                  border: Border.all(color: const Color(0xFFFFECB3)),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      Ionicons.information_circle_outline,
                      color: const Color(0xFF7B5800),
                      size: 18.r,
                    ),
                    SizedBox(width: 10.w),
                    Expanded(
                      child: CustomText(
                        text: MyWalletScreen.walletSimNotice,
                        fontSize: 12.sp,
                        textColor: const Color(0xFF7B5800),
                      ),
                    ),
                  ],
                ),
              ),
              SizedBox(height: 28.h),

              // ── Confirm button ──────────────────────────────────────────────
              CustomButton(
                label: 'PAY WITH WALLET',
                fontFamily: AppFonts.goudyOldStyle,
                fontSize: 18.sp,
                fontWeight: FontWeight.bold,
                textColor: AppColors.black,
                backgroundColor: AppColors.textFieldPink,
                height: 52.h,
                borderRadius: BorderRadius.circular(16.r),
                boxShadow: const [],
                onPressed: _canConfirm ? _handleConfirm : null,
              ),
              SizedBox(height: 20.h),
            ],
          ),
        ),
      ),
    );
  }
}
