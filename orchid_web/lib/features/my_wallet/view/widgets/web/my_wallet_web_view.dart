import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:ionicons/ionicons.dart';

import '../../../../../core/constants/app_assets.dart';
import '../../../../../core/constants/app_colors.dart';
import '../../../../../core/constants/app_fonts.dart';
import '../../../../../features/checkout/cubit/checkout_cubit.dart';
import '../../../../../shared/widgets/custom_button.dart';
import '../../../../../shared/widgets/custom_text.dart';
import '../../../../../shared/widgets/test_payment_guidance.dart';
import '../wallet_provider.dart';
import '../wallet_provider_dropdown.dart';
import 'web_wallet_widgets.dart';

/// Desktop-first Egyptian mobile-wallet checkout page (>= 768 px).
///
/// Wallet illustration on the left; the phone-number entry, provider
/// selector and CONFIRM action in the right sidebar.
class MyWalletWebView extends StatelessWidget {
  final VoidCallback? onBackPressed;
  final TextEditingController phoneController;
  final WalletProvider? selectedProvider;
  final ValueChanged<WalletProvider> onProviderChanged;
  final bool phoneError;
  final VoidCallback onConfirm;
  final int? totalAmountOverride;

  const MyWalletWebView({
    super.key,
    required this.onBackPressed,
    required this.phoneController,
    required this.selectedProvider,
    required this.onProviderChanged,
    required this.phoneError,
    required this.onConfirm,
    this.totalAmountOverride,
  });

  @override
  Widget build(BuildContext context) {
    final total = totalAmountOverride ?? CheckoutCubit.instance.totalPrice;

    return Scaffold(
      backgroundColor: AppColors.background,
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1100),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(40, 36, 40, 32),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  WebWalletHeader(onBackPressed: onBackPressed),
                  const SizedBox(height: 24),
                  Expanded(
                    child: LayoutBuilder(
                      builder: (context, rowConstraints) {
                        final sideWidth = (rowConstraints.maxWidth * 0.40)
                            .clamp(360.0, 460.0);
                        return Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            // Left: illustration
                            Expanded(
                              child: SingleChildScrollView(
                                child: Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    const SizedBox(height: 24),
                                    Center(
                                      child: Image.asset(
                                        AppAssets.myWallet,
                                        width: 440,
                                        height: 320,
                                        fit: BoxFit.contain,
                                      ),
                                    ),
                                    const SizedBox(height: 28),
                                    Center(
                                      child: ConstrainedBox(
                                        constraints: const BoxConstraints(
                                          maxWidth: 420,
                                        ),
                                        child: const CustomText(
                                          text:
                                              'Pay quickly with your Egyptian mobile wallet. '
                                              'You will authorize the charge securely through your wallet provider.',
                                          fontSize: 15,
                                          textColor: AppColors.textSecondary,
                                          textAlign: TextAlign.center,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                            const SizedBox(width: 32),
                            // Right: form sidebar
                            SizedBox(
                              width: sideWidth,
                              child: SingleChildScrollView(
                                child: Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    const SizedBox(height: 8),
                                    const TestPaymentGuidance(
                                      kind: TestPaymentKind.wallet,
                                    ),
                                    const SizedBox(height: 18),
                                    // Order total (read-only)
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 16,
                                        vertical: 12,
                                      ),
                                      decoration: BoxDecoration(
                                        color: AppColors.white,
                                        borderRadius: BorderRadius.circular(10),
                                        border: Border.all(
                                          color: AppColors.primary.withOpacity(
                                            0.25,
                                          ),
                                        ),
                                      ),
                                      child: Row(
                                        mainAxisAlignment:
                                            MainAxisAlignment.spaceBetween,
                                        children: [
                                          const CustomText(
                                            text: 'Amount to pay',
                                            fontSize: 14,
                                            fontFamily: AppFonts.goudyOldStyle,
                                            textColor: AppColors.textSecondary,
                                          ),
                                          CustomText(
                                            text:
                                                'EGP ${total.toStringAsFixed(2)}',
                                            fontSize: 18,
                                            fontFamily: AppFonts.goudyOldStyle,
                                            fontWeight: FontWeight.bold,
                                            textColor: AppColors.primary,
                                          ),
                                        ],
                                      ),
                                    ),
                                    const SizedBox(height: 18),
                                    const CustomText(
                                      text: 'Wallet Phone Number',
                                      fontSize: 13,
                                      fontFamily: AppFonts.goudyOldStyle,
                                      fontWeight: FontWeight.w600,
                                      textColor: AppColors.black,
                                    ),
                                    const SizedBox(height: 8),
                                    TextField(
                                      controller: phoneController,
                                      keyboardType: TextInputType.phone,
                                      inputFormatters: [
                                        FilteringTextInputFormatter.allow(
                                          RegExp(r'[\d\s\+]'),
                                        ),
                                      ],
                                      decoration: InputDecoration(
                                        hintText: 'e.g. 010 1234 5678',
                                        hintStyle: const TextStyle(
                                          fontSize: 13,
                                          color: AppColors.textSecondary,
                                        ),
                                        prefixIcon: const Icon(
                                          Ionicons.phone_portrait_outline,
                                          color: AppColors.primary,
                                          size: 18,
                                        ),
                                        filled: true,
                                        fillColor: AppColors.white,
                                        errorText: phoneError
                                            ? 'Enter a valid 11-digit Egyptian number'
                                            : null,
                                        border: OutlineInputBorder(
                                          borderRadius: BorderRadius.circular(
                                            10,
                                          ),
                                          borderSide: const BorderSide(
                                            color: AppColors.primary,
                                          ),
                                        ),
                                        enabledBorder: OutlineInputBorder(
                                          borderRadius: BorderRadius.circular(
                                            10,
                                          ),
                                          borderSide: BorderSide(
                                            color: phoneError
                                                ? Colors.red
                                                : AppColors.primary.withOpacity(
                                                    0.3,
                                                  ),
                                          ),
                                        ),
                                        focusedBorder: OutlineInputBorder(
                                          borderRadius: BorderRadius.circular(
                                            10,
                                          ),
                                          borderSide: const BorderSide(
                                            color: AppColors.primary,
                                            width: 1.2,
                                          ),
                                        ),
                                        contentPadding:
                                            const EdgeInsets.symmetric(
                                              horizontal: 12,
                                              vertical: 10,
                                            ),
                                      ),
                                      style: const TextStyle(
                                        fontSize: 14,
                                        color: AppColors.black,
                                      ),
                                    ),
                                    const SizedBox(height: 4),
                                    const CustomText(
                                      text: 'Wallet Provider',
                                      fontSize: 13,
                                      fontFamily: AppFonts.goudyOldStyle,
                                      fontWeight: FontWeight.w600,
                                      textColor: AppColors.black,
                                    ),
                                    const SizedBox(height: 2),
                                    const CustomText(
                                      text:
                                          'Auto-suggested from your number — override if you have ported.',
                                      fontSize: 11,
                                      textColor: AppColors.textSecondary,
                                    ),
                                    const SizedBox(height: 8),
                                    WalletProviderDropdown(
                                      selectedProvider: selectedProvider,
                                      onChanged: onProviderChanged,
                                    ),
                                    const SizedBox(height: 16),
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 12,
                                        vertical: 10,
                                      ),
                                      decoration: BoxDecoration(
                                        color: const Color(0xFFFFF8E1),
                                        borderRadius: BorderRadius.circular(8),
                                        border: Border.all(
                                          color: const Color(0xFFFFECB3),
                                        ),
                                      ),
                                      child: Row(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          const Icon(
                                            Ionicons.information_circle_outline,
                                            color: Color(0xFF7B5800),
                                            size: 16,
                                          ),
                                          const SizedBox(width: 8),
                                          const Expanded(
                                            child: CustomText(
                                              text:
                                                  'You will be redirected to the secure wallet payment page. '
                                                  'Make sure you have access to the registered wallet SIM.',
                                              fontSize: 11,
                                              textColor: Color(0xFF7B5800),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                    const SizedBox(height: 20),
                                    CustomButton(
                                      label: 'PAY WITH WALLET',
                                      fontFamily: AppFonts.goudyOldStyle,
                                      fontSize: 16,
                                      fontWeight: FontWeight.bold,
                                      textColor: AppColors.black,
                                      backgroundColor: AppColors.textFieldPink,
                                      height: 46,
                                      borderRadius: BorderRadius.circular(12),
                                      boxShadow: const [],
                                      onPressed: onConfirm,
                                    ),
                                    const SizedBox(height: 12),
                                  ],
                                ),
                              ),
                            ),
                          ],
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
