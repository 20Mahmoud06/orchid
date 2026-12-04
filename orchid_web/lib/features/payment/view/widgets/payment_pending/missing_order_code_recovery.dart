import 'package:ORCHID/core/constants/app_colors.dart';
import 'package:ORCHID/core/constants/app_fonts.dart';
import 'package:ORCHID/features/payment/cubit/paymob_payment_state.dart';
import 'package:ORCHID/shared/widgets/custom_button.dart';
import 'package:ORCHID/shared/widgets/custom_text.dart';
import 'package:flutter/material.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:ionicons/ionicons.dart';

/// Recovery presentation shown after authoritative payment confirmation when
/// the screen still cannot load a valid order code.
class MissingOrderCodeRecovery extends StatelessWidget {
  const MissingOrderCodeRecovery({
    super.key,
    required this.state,
    required this.wide,
    required this.checking,
    required this.onRetryFetchDetails,
    required this.onOrderHistory,
    required this.onHome,
  });

  final PaymobPaymentState state;
  final bool wide;
  final bool checking;
  final VoidCallback onRetryFetchDetails;
  final VoidCallback onOrderHistory;
  final VoidCallback onHome;
  @override
  Widget build(BuildContext context) {
    final amount = state.snapshot?.amountCents ?? state.checkout?.amountCents;

    final actionButtons = <Widget>[
      CustomButton(
        label: checking ? 'CHECKING...' : 'RETRY DETAILS',
        isLoading: checking,
        fontFamily: AppFonts.goudyOldStyle,
        fontSize: wide ? 16 : 18.sp,
        fontWeight: FontWeight.bold,
        textColor: AppColors.black,
        backgroundColor: AppColors.textFieldPink,
        height: wide ? 50 : 52.h,
        borderRadius: BorderRadius.circular(wide ? 14 : 16.r),
        boxShadow: const [],
        onPressed: checking ? null : onRetryFetchDetails,
      ),
      CustomButton(
        label: 'VIEW MY ORDERS',
        fontFamily: AppFonts.goudyOldStyle,
        fontSize: wide ? 15 : 16.sp,
        fontWeight: FontWeight.bold,
        textColor: AppColors.black,
        backgroundColor: AppColors.white,
        height: wide ? 50 : 48.h,
        borderRadius: BorderRadius.circular(wide ? 14 : 14.r),
        boxShadow: const [],
        onPressed: onOrderHistory,
      ),
      CustomButton(
        label: 'BACK TO HOME',
        fontFamily: AppFonts.goudyOldStyle,
        fontSize: wide ? 15 : 16.sp,
        fontWeight: FontWeight.bold,
        textColor: AppColors.black,
        backgroundColor: AppColors.white,
        height: wide ? 50 : 48.h,
        borderRadius: BorderRadius.circular(wide ? 14 : 14.r),
        boxShadow: const [],
        onPressed: onHome,
      ),
    ];

    return Column(
      children: [
        Container(
          width: double.infinity,
          padding: EdgeInsets.symmetric(
            horizontal: wide ? 40 : 22.w,
            vertical: wide ? 40 : 28.h,
          ),
          decoration: BoxDecoration(
            color: AppColors.white,
            borderRadius: BorderRadius.circular(wide ? 20 : 20.r),
            border: Border.all(color: AppColors.incrementButton, width: 1),
          ),
          child: Column(
            children: [
              Container(
                width: wide ? 64 : 64.r,
                height: wide ? 64 : 64.r,
                decoration: const BoxDecoration(
                  color: AppColors.textFieldPink,
                  shape: BoxShape.circle,
                ),
                child: Icon(
                  Ionicons.checkmark_circle_outline,
                  size: wide ? 32 : 32.r,
                  color: AppColors.black,
                ),
              ),
              SizedBox(height: wide ? 18 : 18.h),
              CustomText(
                text: 'Payment Confirmed',
                fontFamily: AppFonts.goudyOldStyle,
                fontSize: wide ? 24 : 22.sp,
                fontWeight: FontWeight.w700,
                textColor: AppColors.black,
                textAlign: TextAlign.center,
              ),
              if (amount != null && amount > 0) ...[
                SizedBox(height: wide ? 6 : 6.h),
                CustomText(
                  text: 'EGP ${(amount / 100).toStringAsFixed(2)}',
                  fontFamily: AppFonts.inriaSerif,
                  fontSize: wide ? 14 : 14.sp,
                  textColor: AppColors.textPrimary,
                  textAlign: TextAlign.center,
                ),
              ],
              SizedBox(height: wide ? 14 : 14.h),
              ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: wide ? 600 : double.infinity,
                ),
                child: CustomText(
                  text:
                      'Your payment was confirmed successfully, but the order '
                      'confirmation details could not be loaded yet. You can retry '
                      'fetching the order details, or view your orders in Order History.',
                  fontFamily: AppFonts.inriaSerif,
                  fontSize: wide ? 15 : 14.sp,
                  height: 1.5,
                  textColor: AppColors.textPrimary,
                  textAlign: TextAlign.center,
                ),
              ),
            ],
          ),
        ),
        SizedBox(height: wide ? 26 : 26.h),
        if (wide)
          Wrap(
            alignment: WrapAlignment.center,
            spacing: 14,
            runSpacing: 12,
            children: [
              for (final button in actionButtons)
                SizedBox(width: 220, child: button),
            ],
          )
        else
          Column(
            children: [
              for (var index = 0; index < actionButtons.length; index++) ...[
                if (index > 0) const SizedBox(height: 12),
                actionButtons[index],
              ],
            ],
          ),
      ],
    );
  }
}
