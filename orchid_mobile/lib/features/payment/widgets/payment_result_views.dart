import 'package:flutter/material.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:ionicons/ionicons.dart';

import '../../../core/constants/app_colors.dart';
import '../../../core/constants/app_fonts.dart';
import '../../../shared/widgets/custom_app_bar.dart';
import '../../../shared/widgets/custom_button.dart';
import '../../../shared/widgets/custom_text.dart';
import '../cubit/paymob_payment_state.dart';

class PaymentResultInvalidOrderView extends StatelessWidget {
  const PaymentResultInvalidOrderView({
    required this.onOrderHistory,
    required this.onHome,
    super.key,
  });

  final VoidCallback onOrderHistory;
  final VoidCallback onHome;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 600),
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: 20.w, vertical: 10.h),
              child: Column(
                children: [
                  CustomAppBar.orchid(
                    title: 'Payment Status',
                    onBackPressed: onHome,
                  ),
                  SizedBox(height: 20.h),
                  Expanded(
                    child: SingleChildScrollView(
                      child: Column(
                        children: [
                          SizedBox(height: 12.h),
                          Container(
                            width: double.infinity,
                            padding: EdgeInsets.symmetric(
                              horizontal: 22.w,
                              vertical: 28.h,
                            ),
                            decoration: BoxDecoration(
                              color: AppColors.white,
                              borderRadius: BorderRadius.circular(20.r),
                              border: Border.all(
                                color: AppColors.incrementButton,
                                width: 1.w,
                              ),
                            ),
                            child: Column(
                              children: [
                                Container(
                                  width: 64.r,
                                  height: 64.r,
                                  decoration: const BoxDecoration(
                                    color: AppColors.textFieldPink,
                                    shape: BoxShape.circle,
                                  ),
                                  child: Icon(
                                    Ionicons.alert_circle_outline,
                                    size: 32.r,
                                    color: AppColors.black,
                                  ),
                                ),
                                SizedBox(height: 18.h),
                                CustomText(
                                  text: 'Order Not Found',
                                  fontFamily: AppFonts.goudyOldStyle,
                                  fontSize: 22.sp,
                                  fontWeight: FontWeight.bold,
                                  textColor: AppColors.black,
                                  textAlign: TextAlign.center,
                                ),
                                SizedBox(height: 10.h),
                                CustomText(
                                  text:
                                      'No valid order reference was provided in the return link. '
                                      'Please check your order history to confirm your payment status.',
                                  textColor: AppColors.textSecondary,
                                  fontSize: 14.sp,
                                  textAlign: TextAlign.center,
                                ),
                              ],
                            ),
                          ),
                          SizedBox(height: 26.h),
                          CustomButton(
                            label: 'GO TO MY ORDERS',
                            fontFamily: AppFonts.goudyOldStyle,
                            fontSize: 18.sp,
                            fontWeight: FontWeight.bold,
                            textColor: AppColors.black,
                            backgroundColor: AppColors.textFieldPink,
                            height: 52.h,
                            borderRadius: BorderRadius.circular(16.r),
                            boxShadow: const [],
                            onPressed: onOrderHistory,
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
                            onPressed: onHome,
                          ),
                          SizedBox(height: 20.h),
                        ],
                      ),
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

class PaymentResultSignInCard extends StatelessWidget {
  const PaymentResultSignInCard({required this.onSignIn, super.key});

  final VoidCallback onSignIn;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: EdgeInsets.symmetric(horizontal: 22.w, vertical: 28.h),
      decoration: BoxDecoration(
        color: AppColors.white,
        borderRadius: BorderRadius.circular(20.r),
        border: Border.all(color: AppColors.incrementButton, width: 1.w),
      ),
      child: Column(
        children: [
          Container(
            width: 64.r,
            height: 64.r,
            decoration: const BoxDecoration(
              color: AppColors.textFieldPink,
              shape: BoxShape.circle,
            ),
            child: Icon(
              Ionicons.lock_closed_outline,
              size: 32.r,
              color: AppColors.black,
            ),
          ),
          SizedBox(height: 18.h),
          CustomText(
            text: 'Sign In Required',
            fontFamily: AppFonts.goudyOldStyle,
            fontSize: 22.sp,
            fontWeight: FontWeight.bold,
            textColor: AppColors.black,
            textAlign: TextAlign.center,
          ),
          SizedBox(height: 10.h),
          CustomText(
            text:
                'Please sign in to view your order payment confirmation. '
                'Your payment result will be available once you sign in.',
            textColor: AppColors.textSecondary,
            fontSize: 14.sp,
            textAlign: TextAlign.center,
          ),
          SizedBox(height: 20.h),
          CustomButton(
            label: 'SIGN IN',
            fontFamily: AppFonts.goudyOldStyle,
            fontSize: 18.sp,
            fontWeight: FontWeight.bold,
            textColor: AppColors.black,
            backgroundColor: AppColors.textFieldPink,
            height: 52.h,
            borderRadius: BorderRadius.circular(16.r),
            boxShadow: const [],
            onPressed: onSignIn,
          ),
        ],
      ),
    );
  }
}

class PaymentResultActions {
  const PaymentResultActions({
    required this.state,
    required this.userSignedIn,
    required this.onCheckNow,
    required this.onOrderHistory,
    required this.onHome,
  });

  final PaymobPaymentState state;
  final bool userSignedIn;
  final VoidCallback onCheckNow;
  final VoidCallback onOrderHistory;
  final VoidCallback onHome;

  List<Widget> build() {
    if (state.phase == PaymobPaymentPhase.creating) {
      return const [];
    }

    if (!userSignedIn &&
        (state.isError || state.message?.contains('access') == true)) {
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
          onPressed: onHome,
        ),
      ];
    }

    final quarantined = state.snapshot?.isQuarantined == true;
    final reviewing =
        state.snapshot?.needsReview == true ||
        state.phase == PaymobPaymentPhase.needsReview;
    final failed =
        state.phase == PaymobPaymentPhase.failed ||
        state.snapshot?.isFailed == true;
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
          onPressed: onCheckNow,
        ),
        SizedBox(height: 12.h),
        CustomButton(
          label: 'VIEW IN ORDER HISTORY',
          fontFamily: AppFonts.goudyOldStyle,
          fontSize: 16.sp,
          fontWeight: FontWeight.bold,
          textColor: AppColors.black,
          backgroundColor: AppColors.white,
          height: 48.h,
          borderRadius: BorderRadius.circular(14.r),
          boxShadow: const [],
          onPressed: onOrderHistory,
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
          onPressed: onHome,
        ),
      ];
    }

    if (failed || terminal) {
      return [
        CustomButton(
          label: 'VIEW IN ORDER HISTORY',
          fontFamily: AppFonts.goudyOldStyle,
          fontSize: 18.sp,
          fontWeight: FontWeight.bold,
          textColor: AppColors.black,
          backgroundColor: AppColors.textFieldPink,
          height: 52.h,
          borderRadius: BorderRadius.circular(16.r),
          boxShadow: const [],
          onPressed: onOrderHistory,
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
          onPressed: onHome,
        ),
      ];
    }

    if (state.phase == PaymobPaymentPhase.error) {
      return [
        CustomButton(
          label: 'RETRY NOW',
          fontFamily: AppFonts.goudyOldStyle,
          fontSize: 18.sp,
          fontWeight: FontWeight.bold,
          textColor: AppColors.black,
          backgroundColor: AppColors.textFieldPink,
          height: 52.h,
          borderRadius: BorderRadius.circular(16.r),
          boxShadow: const [],
          onPressed: onCheckNow,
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
          onPressed: onHome,
        ),
      ];
    }

    return [
      CustomButton(
        label: 'CHECK NOW',
        fontFamily: AppFonts.goudyOldStyle,
        fontSize: 18.sp,
        fontWeight: FontWeight.bold,
        textColor: AppColors.black,
        backgroundColor: AppColors.textFieldPink,
        height: 52.h,
        borderRadius: BorderRadius.circular(16.r),
        boxShadow: const [],
        onPressed: onCheckNow,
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
        onPressed: onHome,
      ),
    ];
  }
}
