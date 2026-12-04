import 'package:flutter/material.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:ionicons/ionicons.dart';

import '../../../../core/constants/app_colors.dart';
import '../../../../core/constants/app_fonts.dart';
import '../../../../core/utils/egyptian_phone_utils.dart';
import '../../../../shared/widgets/custom_button.dart';
import '../../../../shared/widgets/custom_text.dart';
import 'wallet_provider.dart';

/// Confirmation presentation for the wallet checkout screen.
class WalletPaymentConfirmationDialog extends StatelessWidget {
  const WalletPaymentConfirmationDialog({
    required this.provider,
    required this.total,
    required this.walletPhone,
    required this.providerNotice,
    required this.canConfirm,
    required this.onCancel,
    required this.onConfirm,
    super.key,
  });

  final WalletProvider provider;
  final int total;
  final String walletPhone;
  final String providerNotice;
  final bool canConfirm;
  final VoidCallback onCancel;
  final VoidCallback onConfirm;

  @override
  Widget build(BuildContext context) {
    return Dialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20.r)),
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
              padding: EdgeInsets.symmetric(horizontal: 14.w, vertical: 10.h),
              decoration: BoxDecoration(
                color: const Color(0xFFFFF8E1),
                borderRadius: BorderRadius.circular(8.r),
                border: Border.all(color: const Color(0xFFFFECB3)),
              ),
              child: CustomText(
                text: providerNotice,
                fontSize: 12,
                textColor: const Color(0xFF7B5800),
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
                    onPressed: onCancel,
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
                    onPressed: canConfirm ? onConfirm : null,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
