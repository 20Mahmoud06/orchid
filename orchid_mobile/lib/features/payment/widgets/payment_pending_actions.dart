import 'package:flutter/material.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';

import '../../../core/constants/app_colors.dart';
import '../../../core/constants/app_fonts.dart';
import '../../../shared/widgets/custom_button.dart';
import '../../../shared/widgets/custom_text.dart';
import '../cubit/paymob_payment_state.dart';

/// Action buttons for the existing payment-pending screen states.
class PaymentPendingActions {
  const PaymentPendingActions({
    required this.state,
    required this.starting,
    required this.onCheckAgain,
    required this.onLeave,
    required this.onTryAgain,
    required this.onReopen,
  });

  final PaymobPaymentState state;
  final bool starting;
  final VoidCallback onCheckAgain;
  final VoidCallback onLeave;
  final VoidCallback onTryAgain;
  final VoidCallback onReopen;

  List<Widget> build() {
    if (state.phase == PaymobPaymentPhase.creating || starting) {
      return const [];
    }

    final quarantined = state.snapshot?.isQuarantined == true;
    final reviewing =
        state.snapshot?.needsReview == true ||
        state.phase == PaymobPaymentPhase.needsReview;
    final terminal = state.snapshot?.isTerminalUnpaid == true;
    if (quarantined || reviewing) {
      return [
        CustomButton(
          label: 'CHECK AGAIN',
          fontFamily: AppFonts.goudyOldStyle,
          fontSize: 18.sp,
          fontWeight: FontWeight.bold,
          textColor: AppColors.black,
          backgroundColor: AppColors.textFieldPink,
          height: 52.h,
          borderRadius: BorderRadius.circular(16.r),
          boxShadow: const [],
          onPressed: onCheckAgain,
        ),
        SizedBox(height: 12.h),
        CustomButton(
          label: 'BACK TO HOME',
          fontFamily: AppFonts.goudyOldStyle,
          fontSize: 16.sp,
          fontWeight: FontWeight.bold,
          textColor: AppColors.black,
          backgroundColor: AppColors.white,
          height: 48.h,
          borderRadius: BorderRadius.circular(14.r),
          boxShadow: const [],
          onPressed: onLeave,
        ),
      ];
    }
    if (terminal) {
      return [
        CustomButton(
          label: 'BACK TO HOME',
          fontFamily: AppFonts.goudyOldStyle,
          fontSize: 16.sp,
          fontWeight: FontWeight.bold,
          textColor: AppColors.black,
          backgroundColor: AppColors.white,
          height: 48.h,
          borderRadius: BorderRadius.circular(14.r),
          boxShadow: const [],
          onPressed: onLeave,
        ),
      ];
    }

    if (state.phase == PaymobPaymentPhase.error ||
        state.phase == PaymobPaymentPhase.failed) {
      return [
        CustomButton(
          label: 'TRY AGAIN',
          fontFamily: AppFonts.goudyOldStyle,
          fontSize: 18.sp,
          fontWeight: FontWeight.bold,
          textColor: AppColors.black,
          backgroundColor: AppColors.textFieldPink,
          height: 52.h,
          borderRadius: BorderRadius.circular(16.r),
          boxShadow: const [],
          onPressed: onTryAgain,
        ),
        SizedBox(height: 12.h),
        CustomButton(
          label: 'BACK TO HOME',
          fontFamily: AppFonts.goudyOldStyle,
          fontSize: 16.sp,
          fontWeight: FontWeight.bold,
          textColor: AppColors.black,
          backgroundColor: AppColors.white,
          height: 48.h,
          borderRadius: BorderRadius.circular(14.r),
          boxShadow: const [],
          onPressed: onLeave,
        ),
      ];
    }

    return [
      CustomButton(
        label: 'CHECK AGAIN',
        fontFamily: AppFonts.goudyOldStyle,
        fontSize: 18.sp,
        fontWeight: FontWeight.bold,
        textColor: AppColors.black,
        backgroundColor: AppColors.textFieldPink,
        height: 52.h,
        borderRadius: BorderRadius.circular(16.r),
        boxShadow: const [],
        onPressed: onCheckAgain,
      ),
      SizedBox(height: 12.h),
      CustomButton(
        label: 'REOPEN PAYMENT PAGE',
        fontFamily: AppFonts.goudyOldStyle,
        fontSize: 16.sp,
        fontWeight: FontWeight.bold,
        textColor: AppColors.black,
        backgroundColor: AppColors.white,
        height: 48.h,
        borderRadius: BorderRadius.circular(14.r),
        boxShadow: const [],
        onPressed: onReopen,
      ),
      SizedBox(height: 12.h),
      TextButton(
        onPressed: onLeave,
        child: CustomText(
          text: 'Back to home',
          fontFamily: AppFonts.goudyOldStyle,
          fontSize: 16.sp,
          textColor: AppColors.textPrimary,
        ),
      ),
    ];
  }
}
