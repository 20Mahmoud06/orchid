import 'package:flutter/material.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:ionicons/ionicons.dart';

import 'embedded_card_checkout_components.dart';
import '../../../../../core/constants/app_colors.dart';
import '../../../../../core/constants/app_fonts.dart';
import '../../../../../shared/widgets/custom_button.dart';
import '../../../../../shared/widgets/custom_text.dart';
import '../../../models/paymob_payment.dart';

/// Orchid's frame around Paymob's secure Pixel card form.
///
/// The card preview and order summary are presentation only. The actual card
/// inputs live inside [secureForm], which is Paymob's shadow-DOM component and
/// is never read by Orchid.
class EmbeddedCardCheckout extends StatelessWidget {
  const EmbeddedCardCheckout({
    super.key,
    required this.checkout,
    required this.orderCode,
    required this.wide,
    required this.secureForm,
    required this.ready,
    required this.cardValid,
    required this.submitting,
    required this.timedOut,
    required this.message,
    required this.onPay,
    required this.onUseHostedCheckout,
  });

  final PaymentCheckout checkout;
  final String orderCode;
  final bool wide;
  final Widget secureForm;
  final bool ready;
  final bool cardValid;
  final bool submitting;
  final bool timedOut;
  final String? message;
  final VoidCallback onPay;
  final VoidCallback onUseHostedCheckout;

  String get _currency {
    final value = checkout.currency.trim();
    return value.isEmpty ? 'EGP' : value.toUpperCase();
  }

  String get _amountLabel {
    final amount = checkout.amountCents;
    if (amount <= 0) return _currency;
    return '$_currency ${(amount / 100).toStringAsFixed(2)}';
  }

  bool get _canPay => ready && cardValid && !submitting;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final twoColumn = constraints.maxWidth >= 720;
        return Container(
          width: double.infinity,
          padding: EdgeInsets.all(wide ? 32 : 20.w),
          decoration: BoxDecoration(
            color: AppColors.white,
            borderRadius: BorderRadius.circular(wide ? 24 : 20.r),
            border: Border.all(color: AppColors.incrementButton),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.04),
                offset: const Offset(0, 10),
                blurRadius: 24,
              ),
            ],
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              EmbeddedCardCheckoutHeader(wide: wide, amountLabel: _amountLabel),
              SizedBox(height: wide ? 26 : 20.h),
              if (twoColumn)
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(flex: 5, child: _buildSummary(compact: false)),
                    SizedBox(width: wide ? 30 : 24),
                    Expanded(flex: 6, child: _buildForm()),
                  ],
                )
              else ...[
                _buildSummary(compact: true),
                SizedBox(height: wide ? 24 : 20.h),
                _buildForm(),
              ],
            ],
          ),
        );
      },
    );
  }

  Widget _buildSummary({required bool compact}) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        EmbeddedCardCheckoutPreview(wide: wide, compact: compact),
        SizedBox(height: compact ? 12 : 16),
        CustomText(
          text:
              'Decorative preview only. Your card details are entered in '
              "Paymob's secure form.",
          fontFamily: AppFonts.inriaSerif,
          fontSize: compact ? 12.sp : 12,
          height: 1.4,
          textColor: AppColors.textSecondary,
        ),
        SizedBox(height: compact ? 14 : 20),
        EmbeddedCardOrderSummary(
          wide: wide,
          orderCode: orderCode,
          amountLabel: _amountLabel,
          compact: compact,
        ),
        if (!compact) ...[
          const SizedBox(height: 20),
          const EmbeddedCardSecurityNote(
            icon: Ionicons.shield_checkmark_outline,
            text:
                "Card details go directly to Paymob. Orchid never sees or "
                'stores your card number.',
          ),
          const SizedBox(height: 12),
          const EmbeddedCardSecurityNote(
            icon: Ionicons.receipt_outline,
            text:
                "Your order is marked paid only after Paymob's verified "
                'webhook reaches the backend.',
          ),
        ],
      ],
    );
  }

  Widget _buildForm() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        CustomText(
          text: 'Enter your card details',
          fontFamily: AppFonts.goudyOldStyle,
          fontSize: wide ? 22 : 20.sp,
          fontWeight: FontWeight.w700,
          textColor: AppColors.darkGreen,
        ),
        SizedBox(height: 6),
        CustomText(
          text: 'Secure payment powered by Paymob.',
          fontFamily: AppFonts.inriaSerif,
          fontSize: wide ? 13 : 12.sp,
          textColor: AppColors.textPrimary,
        ),
        SizedBox(height: wide ? 16 : 14.h),
        Container(
          key: const Key('paymob-secure-form-slot'),
          padding: EdgeInsets.all(wide ? 18 : 14.w),
          decoration: BoxDecoration(
            color: AppColors.background.withValues(alpha: 0.5),
            borderRadius: BorderRadius.circular(wide ? 18 : 16.r),
            border: Border.all(color: AppColors.pinkBorder),
          ),
          // Pixel renders real DOM inputs with their own fixed metrics, so
          // keep a stable height instead of scaling it with the viewport.
          child: SizedBox(height: wide ? 400 : 380, child: secureForm),
        ),
        SizedBox(height: wide ? 18 : 16.h),
        AnimatedOpacity(
          opacity: _canPay || submitting ? 1 : 0.55,
          duration: const Duration(milliseconds: 180),
          child: CustomButton(
            label: submitting ? 'PROCESSING PAYMENT...' : 'PAY $_amountLabel',
            fontFamily: AppFonts.goudyOldStyle,
            fontSize: wide ? 16 : 16.sp,
            fontWeight: FontWeight.bold,
            textColor: AppColors.black,
            backgroundColor: AppColors.textFieldPink,
            height: wide ? 54 : 52.h,
            borderRadius: BorderRadius.circular(wide ? 14 : 14.r),
            boxShadow: const [],
            onPressed: _canPay ? onPay : null,
          ),
        ),
        SizedBox(height: wide ? 12 : 10.h),
        if (submitting)
          EmbeddedCardStatusLine(
            wide: wide,
            icon: null,
            text:
                'Processing payment. If your bank asks for verification, '
                "complete it in the secure form above. This page updates "
                'automatically.',
            loading: true,
          ),
        if (timedOut)
          EmbeddedCardStatusLine(
            wide: wide,
            icon: Ionicons.time_outline,
            text:
                "Still waiting for Paymob's confirmation. Keep this page "
                'open; your order updates automatically.',
          ),
        if (message != null && message!.trim().isNotEmpty)
          EmbeddedCardStatusLine(
            wide: wide,
            icon: Ionicons.alert_circle_outline,
            text: message!,
            error: true,
          ),
        if (!ready && !submitting)
          EmbeddedCardStatusLine(
            wide: wide,
            icon: null,
            text: "Loading Paymob's secure form...",
            loading: true,
          ),
        if (ready && !cardValid && !submitting)
          EmbeddedCardStatusLine(
            wide: wide,
            icon: Ionicons.lock_closed_outline,
            text: 'Enter your card details to enable payment.',
          ),
        if (!submitting) ...[
          SizedBox(height: wide ? 10 : 8.h),
          Center(
            child: TextButton(
              onPressed: onUseHostedCheckout,
              style: TextButton.styleFrom(
                foregroundColor: AppColors.primary,
                padding: EdgeInsets.symmetric(
                  horizontal: wide ? 12 : 8.w,
                  vertical: wide ? 8 : 6.h,
                ),
                minimumSize: Size.zero,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              child: CustomText(
                text: "Use Paymob's secure page instead",
                fontFamily: AppFonts.inriaSerif,
                fontSize: wide ? 13 : 12.sp,
                textColor: AppColors.primary,
                style: const TextStyle(decoration: TextDecoration.underline),
                textAlign: TextAlign.center,
              ),
            ),
          ),
        ],
      ],
    );
  }
}
