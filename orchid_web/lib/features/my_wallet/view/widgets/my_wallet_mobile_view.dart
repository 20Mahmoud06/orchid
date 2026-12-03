import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:ionicons/ionicons.dart';

import '../../../../core/constants/app_assets.dart';
import '../../../../core/constants/app_colors.dart';
import '../../../../core/constants/app_fonts.dart';
import '../../../../features/checkout/cubit/checkout_cubit.dart';
import '../../../../shared/widgets/custom_app_bar.dart';
import '../../../../shared/widgets/custom_button.dart';
import '../../../../shared/widgets/custom_text.dart';
import '../../../../shared/widgets/test_payment_guidance.dart';
import '../widgets/wallet_provider.dart';
import '../widgets/wallet_provider_dropdown.dart';

/// Mobile layout of the web my-wallet screen on narrow viewports (< 768 px).
///
/// Reuses the orchestrator screen's shared state and handlers for a single
/// source of truth for phone, provider, validation, and confirmation.
class MyWalletMobileView extends StatelessWidget {
  final VoidCallback? onBackPressed;
  final TextEditingController phoneController;
  final WalletProvider? selectedProvider;
  final ValueChanged<WalletProvider> onProviderChanged;
  final bool phoneError;
  final VoidCallback onConfirm;
  final int? totalAmountOverride;

  const MyWalletMobileView({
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
        child: SingleChildScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: EdgeInsets.symmetric(horizontal: 18.w, vertical: 10.h),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              CustomAppBar.orchid(
                title: 'mobile wallet',
                onBackPressed: onBackPressed,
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
              // Order total (read-only)
              Container(
                padding: EdgeInsets.symmetric(horizontal: 16.w, vertical: 14.h),
                decoration: BoxDecoration(
                  color: AppColors.white,
                  borderRadius: BorderRadius.circular(14.r),
                  border: Border.all(
                    color: AppColors.primary.withValues(alpha: 0.25),
                  ),
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    CustomText(
                      text: 'Amount to pay',
                      fontSize: 15.sp,
                      fontFamily: AppFonts.goudyOldStyle,
                      textColor: AppColors.textSecondary,
                    ),
                    CustomText(
                      text: 'EGP ${total.toStringAsFixed(2)}',
                      fontSize: 20.sp,
                      fontFamily: AppFonts.goudyOldStyle,
                      fontWeight: FontWeight.bold,
                      textColor: AppColors.primary,
                    ),
                  ],
                ),
              ),
              SizedBox(height: 20.h),
              CustomText(
                text: 'Wallet Phone Number',
                fontSize: 14.sp,
                fontFamily: AppFonts.goudyOldStyle,
                fontWeight: FontWeight.w600,
                textColor: AppColors.black,
              ),
              SizedBox(height: 8.h),
              TextField(
                controller: phoneController,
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
                  errorText: phoneError
                      ? 'Enter a valid 11-digit Egyptian number'
                      : null,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12.r),
                    borderSide: BorderSide(color: AppColors.primary),
                  ),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12.r),
                    borderSide: BorderSide(
                      color: phoneError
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
                selectedProvider: selectedProvider,
                onChanged: onProviderChanged,
              ),
              SizedBox(height: 20.h),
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
                        text:
                            'You will be redirected to the secure wallet payment page to complete authorization. '
                            'Make sure you have access to the registered wallet SIM.',
                        fontSize: 12.sp,
                        textColor: const Color(0xFF7B5800),
                      ),
                    ),
                  ],
                ),
              ),
              SizedBox(height: 28.h),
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
                onPressed: onConfirm,
              ),
              SizedBox(height: 20.h),
            ],
          ),
        ),
      ),
    );
  }
}
