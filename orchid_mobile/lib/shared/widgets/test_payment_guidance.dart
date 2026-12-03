import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';

import '../../core/constants/app_colors.dart';
import '../../core/constants/app_fonts.dart';
import 'custom_text.dart';

enum TestPaymentKind { card, wallet }

class TestPaymentGuidance extends StatelessWidget {
  const TestPaymentGuidance({super.key, required this.kind});

  final TestPaymentKind kind;

  static const cardNumber = '5123450000000008';
  static const walletNumber = '01001001001';

  Future<void> _copy(BuildContext context, String value) async {
    await Clipboard.setData(ClipboardData(text: value));
    if (!context.mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          behavior: SnackBarBehavior.floating,
          backgroundColor: AppColors.darkGreen,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12.r),
          ),
          content: CustomText(
            text: 'Copied to clipboard',
            fontFamily: AppFonts.inriaSerif,
            fontSize: 14.sp,
            textColor: AppColors.white,
          ),
        ),
      );
  }

  @override
  Widget build(BuildContext context) {
    final isCard = kind == TestPaymentKind.card;
    return Container(
      width: double.infinity,
      padding: EdgeInsets.all(14.w),
      decoration: BoxDecoration(
        color: AppColors.white,
        borderRadius: BorderRadius.circular(12.r),
        border: Border.all(color: AppColors.cardBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.science_outlined,
                size: 18.r,
                color: AppColors.primary,
              ),
              SizedBox(width: 6.w),
              CustomText(
                text: 'TEST MODE',
                fontFamily: AppFonts.inriaSerif,
                fontSize: 13.sp,
                fontWeight: FontWeight.bold,
                textColor: AppColors.primary,
              ),
            ],
          ),
          SizedBox(height: 5.h),
          CustomText(
            text:
                'Orchid payments are currently in test mode. Use the test details below to complete your payment.',
            fontSize: 12.sp,
            textColor: AppColors.textSecondary,
          ),
          SizedBox(height: 12.h),
          CustomText(
            text: isCard ? 'TEST CARD DETAILS' : 'TEST WALLET NUMBER',
            fontFamily: AppFonts.inriaSerif,
            fontSize: 12.sp,
            fontWeight: FontWeight.bold,
            textColor: AppColors.black,
          ),
          SizedBox(height: 6.h),
          if (isCard) ...[
            _CopyableValue(
              value: '5123 4500 0000 0008',
              onCopy: () => _copy(context, cardNumber),
            ),
            SizedBox(height: 5.h),
            CustomText(
              text: 'Expiry  01/39     CVV  123     Name  TEST ACCOUNT',
              fontSize: 12.sp,
              textColor: AppColors.textSecondary,
            ),
          ] else ...[
            CustomText(
              text: 'Use this test number on the Kashier payment page.',
              fontSize: 12.sp,
              textColor: AppColors.textSecondary,
            ),
            SizedBox(height: 5.h),
            _CopyableValue(
              value: walletNumber,
              onCopy: () => _copy(context, walletNumber),
            ),
          ],
        ],
      ),
    );
  }
}

class _CopyableValue extends StatelessWidget {
  const _CopyableValue({required this.value, required this.onCopy});
  final String value;
  final VoidCallback onCopy;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      Expanded(
        child: SelectableText(
          value,
          style: TextStyle(
            color: AppColors.black,
            fontFamily: AppFonts.inriaSerif,
            fontSize: 15.sp,
            fontWeight: FontWeight.w600,
            letterSpacing: 0.5,
          ),
        ),
      ),
      TextButton.icon(
        onPressed: onCopy,
        icon: Icon(Icons.copy, size: 16.r),
        label: Text('Copy', style: TextStyle(fontSize: 12.sp)),
      ),
    ],
  );
}
