import 'dart:async';

import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../../../core/app_keys.dart';
import '../../../../core/constants/app_colors.dart';
import '../../../../core/constants/app_fonts.dart';
import '../../../../core/router/app_routes.dart';
import '../../../../core/utils/egyptian_phone_utils.dart';
import '../../../../features/auth/cubit/auth_cubit.dart';
import '../../../../features/checkout/checkout_flow.dart';
import '../../../../features/checkout/cubit/checkout_cubit.dart';
import '../../../../features/payment/data/paymob_payment_repository.dart';
import '../../../../features/payment/data/wallet_payment_tab.dart';
import '../../../../features/payment/models/existing_order_payment_args.dart';
import '../../../../features/payment/view/widgets/payment_pending/payment_pending_args.dart';
import '../../../../shared/widgets/app_snack_bar.dart';
import '../../../../shared/widgets/custom_button.dart';
import '../../../../shared/widgets/custom_text.dart';
import '../../../../shared/widgets/owned_loading_dialog.dart';
import '../widgets/my_wallet_mobile_view.dart';
import '../widgets/wallet_provider.dart';
import '../widgets/web/my_wallet_web_view.dart';

/// Orchestrator for the Egyptian mobile-wallet checkout screen.
///
/// Narrow viewports (< 768 px) show [MyWalletMobileView]; wide viewports show
/// [MyWalletWebView]. Both are backed by the same phone + provider state
/// managed here.
///
/// This screen collects the customer's mobile wallet phone number, suggests
/// the provider from the number prefix, allows a manual provider override
/// (number portability), and shows the actual order total that Paymob will
/// charge.
class MyWalletScreen extends StatefulWidget {
  final VoidCallback? onBackPressed;
  final ExistingOrderPaymentArgs? existingOrder;
  final PaymobPaymentRepository? paymentRepository;

  const MyWalletScreen({
    super.key,
    this.onBackPressed,
    this.existingOrder,
    this.paymentRepository,
  });

  @override
  State<MyWalletScreen> createState() => _MyWalletScreenState();
}

class _MyWalletScreenState extends State<MyWalletScreen> {
  // Phone controller is passed down so both layouts share the same instance.
  final TextEditingController phoneController = TextEditingController();

  WalletProvider? selectedProvider;
  bool manualProviderOverride = false;
  bool phoneError = false;
  bool _submitting = false;
  bool _walletConfirmationInProgress = false;

  PaymobPaymentRepository get _repository =>
      widget.paymentRepository ?? const PaymobPaymentRepository();

  @override
  void initState() {
    super.initState();
    _prefillPhone();
    phoneController.addListener(_onPhoneChanged);
  }

  @override
  void dispose() {
    phoneController.removeListener(_onPhoneChanged);
    phoneController.dispose();
    super.dispose();
  }

  void _prefillPhone() {
    final profilePhone = AuthCubit.instance.userProfile?.phone ?? '';
    final normalized = EgyptianPhoneUtils.normalize(profilePhone);
    if (normalized != null) {
      phoneController.text = EgyptianPhoneUtils.formatDisplay(normalized);
      _suggestProvider(normalized);
    }
  }

  void _onPhoneChanged() {
    if (!manualProviderOverride) {
      final suggested = EgyptianPhoneUtils.suggestProvider(
        phoneController.text,
      );
      if (suggested != null) {
        final provider = WalletProvider.fromName(suggested);
        if (selectedProvider?.name != provider.name) {
          setState(() => selectedProvider = provider);
        }
      }
    }
    if (phoneError) setState(() => phoneError = false);
  }

  void _suggestProvider(String normalized) {
    final suggested = EgyptianPhoneUtils.suggestProvider(normalized);
    if (suggested != null) {
      selectedProvider = WalletProvider.fromName(suggested);
    }
  }

  void handleProviderChanged(WalletProvider provider) {
    setState(() {
      selectedProvider = provider;
      manualProviderOverride = true;
    });
  }

  void handleConfirm() {
    final raw = phoneController.text;
    final normalized = EgyptianPhoneUtils.normalize(raw);
    final messenger = ScaffoldMessenger.of(context);

    if (normalized == null) {
      setState(() => phoneError = true);
      showAppSnackBarWith(
        messenger,
        'Please enter a valid Egyptian mobile number (e.g. 010 1234 5678).',
        isError: true,
      );
      return;
    }

    if (selectedProvider == null) {
      showAppSnackBarWith(
        messenger,
        'Please select your wallet provider.',
        isError: true,
      );
      return;
    }

    _showConfirmDialog(normalized);
  }

  Future<void> _continueExistingOrderWallet(
    ExistingOrderPaymentArgs existing,
    String walletPhone,
    WalletPaymentTab? walletPaymentTab,
  ) async {
    if (_submitting ||
        (existing.ownerId != null &&
            Supabase.instance.client.auth.currentUser?.id !=
                existing.ownerId)) {
      walletPaymentTab?.close();
      _walletConfirmationInProgress = false;
      return;
    }
    _submitting = true;
    var walletTabTransferred = false;
    final messenger = scaffoldMessengerKey.currentState;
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
          walletPaymentTab: walletPaymentTab,
        ),
      );
      walletTabTransferred = true;
    } catch (error) {
      loadingDialog.dismiss();
      if (existing.ownerId != null &&
          Supabase.instance.client.auth.currentUser?.id != existing.ownerId) {
        return;
      }
      if (messenger != null) {
        showAppSnackBarWith(messenger, error.toString(), isError: true);
      }
    } finally {
      if (!walletTabTransferred) walletPaymentTab?.close();
      loadingDialog.dismiss();
      _submitting = false;
      _walletConfirmationInProgress = false;
    }
  }

  Future<void> _showConfirmDialog(String walletPhone) async {
    final existing = widget.existingOrder;
    final total = existing?.totalAmount ?? CheckoutCubit.instance.totalPrice;
    final provider = selectedProvider!;
    return showDialog<void>(
      context: context,
      builder: (ctx) => Dialog(
        insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 20),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        backgroundColor: AppColors.background,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 380),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 48,
                  height: 48,
                  decoration: BoxDecoration(
                    color: provider.lightColor,
                    shape: BoxShape.circle,
                  ),
                  child: Icon(
                    provider.icon ?? Icons.account_balance_wallet_rounded,
                    size: 24,
                    color: provider.brandColor,
                  ),
                ),
                const SizedBox(height: 12),
                CustomText(
                  text: 'Confirm ${provider.name} Payment',
                  fontFamily: AppFonts.goudyOldStyle,
                  fontSize: 18,
                  fontWeight: FontWeight.w700,
                  textColor: AppColors.black,
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 6),
                CustomText(
                  text: 'EGP ${total.toStringAsFixed(2)}',
                  fontFamily: AppFonts.goudyOldStyle,
                  fontSize: 20,
                  fontWeight: FontWeight.bold,
                  textColor: AppColors.primary,
                ),
                const SizedBox(height: 4),
                CustomText(
                  text: 'from ${EgyptianPhoneUtils.formatDisplay(walletPhone)}',
                  fontSize: 13,
                  textColor: AppColors.textSecondary,
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: const Color(0xFFFFF8E1),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: const CustomText(
                    text:
                        'You will receive an authorization prompt or OTP to complete your wallet payment.',
                    fontSize: 11,
                    textColor: Color(0xFF7B5800),
                    textAlign: TextAlign.center,
                    height: 1.35,
                  ),
                ),
                const SizedBox(height: 18),
                Row(
                  children: [
                    Expanded(
                      child: CustomButton(
                        label: 'CANCEL',
                        fontFamily: AppFonts.goudyOldStyle,
                        fontSize: 14,
                        fontWeight: FontWeight.bold,
                        textColor: AppColors.black,
                        backgroundColor: AppColors.white,
                        height: 44,
                        borderRadius: BorderRadius.circular(10),
                        boxShadow: const [],
                        onPressed: () => Navigator.of(ctx).pop(),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: CustomButton(
                        label: 'CONFIRM',
                        fontFamily: AppFonts.goudyOldStyle,
                        fontSize: 14,
                        fontWeight: FontWeight.bold,
                        textColor: AppColors.black,
                        backgroundColor: AppColors.textFieldPink,
                        height: 44,
                        borderRadius: BorderRadius.circular(10),
                        boxShadow: const [],
                        onPressed: () {
                          if (_walletConfirmationInProgress) return;
                          _walletConfirmationInProgress = true;
                          final walletPaymentTab = openWalletPaymentTab();
                          Navigator.of(ctx).pop();
                          if (existing != null) {
                            _continueExistingOrderWallet(
                              existing,
                              walletPhone,
                              walletPaymentTab,
                            );
                          } else {
                            unawaited(() async {
                              try {
                                await submitCheckoutAndConfirm(
                                  context,
                                  paymentMethod: 'wallet',
                                  walletPhone: walletPhone,
                                  walletPaymentTab: walletPaymentTab,
                                );
                              } finally {
                                _walletConfirmationInProgress = false;
                              }
                            }());
                          }
                        },
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth >= 768) {
          return MyWalletWebView(
            onBackPressed: widget.onBackPressed,
            phoneController: phoneController,
            selectedProvider: selectedProvider,
            onProviderChanged: handleProviderChanged,
            phoneError: phoneError,
            onConfirm: handleConfirm,
            totalAmountOverride: widget.existingOrder?.totalAmount,
          );
        }
        return MyWalletMobileView(
          onBackPressed: widget.onBackPressed,
          phoneController: phoneController,
          selectedProvider: selectedProvider,
          onProviderChanged: handleProviderChanged,
          phoneError: phoneError,
          onConfirm: handleConfirm,
          totalAmountOverride: widget.existingOrder?.totalAmount,
        );
      },
    );
  }
}
