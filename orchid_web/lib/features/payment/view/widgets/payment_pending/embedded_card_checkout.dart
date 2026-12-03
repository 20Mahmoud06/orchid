import 'package:flutter/material.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:ionicons/ionicons.dart';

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
              _Header(wide: wide, amountLabel: _amountLabel),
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
        _CardPreview(wide: wide, compact: compact),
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
        _OrderSummary(
          wide: wide,
          orderCode: orderCode,
          amountLabel: _amountLabel,
          compact: compact,
        ),
        if (!compact) ...[
          const SizedBox(height: 20),
          const _SecurityNote(
            icon: Ionicons.shield_checkmark_outline,
            text:
                "Card details go directly to Paymob. Orchid never sees or "
                'stores your card number.',
          ),
          const SizedBox(height: 12),
          const _SecurityNote(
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
          _StatusLine(
            wide: wide,
            icon: null,
            text:
                'Processing payment. If your bank asks for verification, '
                "complete it in the secure form above. This page updates "
                'automatically.',
            loading: true,
          ),
        if (timedOut)
          _StatusLine(
            wide: wide,
            icon: Ionicons.time_outline,
            text:
                "Still waiting for Paymob's confirmation. Keep this page "
                'open; your order updates automatically.',
          ),
        if (message != null && message!.trim().isNotEmpty)
          _StatusLine(
            wide: wide,
            icon: Ionicons.alert_circle_outline,
            text: message!,
            error: true,
          ),
        if (!ready && !submitting)
          _StatusLine(
            wide: wide,
            icon: null,
            text: "Loading Paymob's secure form...",
            loading: true,
          ),
        if (ready && !cardValid && !submitting)
          _StatusLine(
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

class _Header extends StatelessWidget {
  const _Header({required this.wide, required this.amountLabel});

  final bool wide;
  final String amountLabel;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Container(
          width: wide ? 48 : 42.r,
          height: wide ? 48 : 42.r,
          decoration: const BoxDecoration(
            color: AppColors.textFieldPink,
            shape: BoxShape.circle,
          ),
          child: Icon(
            Ionicons.card_outline,
            size: wide ? 24 : 22.r,
            color: AppColors.black,
          ),
        ),
        SizedBox(width: wide ? 14 : 12.w),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              CustomText(
                text: 'Secure card payment',
                fontFamily: AppFonts.goudyOldStyle,
                fontSize: wide ? 22 : 20.sp,
                fontWeight: FontWeight.w700,
                textColor: AppColors.black,
              ),
              const SizedBox(height: 3),
              CustomText(
                text: '$amountLabel · powered by Paymob',
                fontFamily: AppFonts.inriaSerif,
                fontSize: wide ? 13 : 12.sp,
                textColor: AppColors.textSecondary,
              ),
            ],
          ),
        ),
        Icon(
          Ionicons.lock_closed_outline,
          size: wide ? 20 : 18.r,
          color: AppColors.primary,
        ),
      ],
    );
  }
}

class _CardPreview extends StatelessWidget {
  const _CardPreview({required this.wide, required this.compact});

  final bool wide;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final height = compact
            ? (width / 2.05).clamp(140.0, 170.0)
            : (width / 1.62).clamp(170.0, 225.0);
        return ExcludeSemantics(
          child: Container(
            key: const Key('paymob-card-preview'),
            width: double.infinity,
            height: height,
            padding: EdgeInsets.all(compact ? 16 : 20),
            decoration: BoxDecoration(
              gradient: const LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [Color(0xFFFFE8F8), AppColors.incrementButton],
              ),
              borderRadius: BorderRadius.circular(wide ? 20 : 18.r),
              boxShadow: [
                BoxShadow(
                  color: AppColors.incrementButton.withValues(alpha: 0.45),
                  offset: const Offset(0, 10),
                  blurRadius: 24,
                ),
              ],
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    CustomText(
                      text: 'ORCHID',
                      fontFamily: AppFonts.goudyOldStyle,
                      fontSize: compact ? 16 : 18,
                      fontWeight: FontWeight.w800,
                      textColor: AppColors.deepGreen,
                      letterSpacing: 2.4,
                    ),
                    const Spacer(),
                    Icon(
                      Ionicons.flower_outline,
                      size: compact ? 20 : 24,
                      color: AppColors.deepGreen.withValues(alpha: 0.75),
                    ),
                  ],
                ),
                const Spacer(),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Container(
                      width: compact ? 32 : 38,
                      height: compact ? 23 : 27,
                      decoration: BoxDecoration(
                        color: AppColors.white.withValues(alpha: 0.55),
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(
                          color: AppColors.deepGreen.withValues(alpha: 0.18),
                        ),
                      ),
                    ),
                    const Spacer(),
                    Icon(
                      Ionicons.wifi_outline,
                      size: compact ? 20 : 24,
                      color: AppColors.deepGreen.withValues(alpha: 0.75),
                    ),
                  ],
                ),
                SizedBox(height: compact ? 10 : 14),
                CustomText(
                  text: '••••  ••••  ••••  ••••',
                  fontFamily: AppFonts.inriaSerif,
                  fontSize: compact ? 16 : 19,
                  fontWeight: FontWeight.w600,
                  textColor: AppColors.deepGreen,
                  letterSpacing: 2.2,
                ),
                const Spacer(),
                Row(
                  children: [
                    Expanded(
                      child: _CardCaption(
                        label: 'CARD HOLDER',
                        value: 'YOUR NAME',
                        compact: compact,
                      ),
                    ),
                    const SizedBox(width: 12),
                    _CardCaption(
                      label: 'EXPIRES',
                      value: 'MM/YY',
                      compact: compact,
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
}

class _CardCaption extends StatelessWidget {
  const _CardCaption({
    required this.label,
    required this.value,
    required this.compact,
  });

  final String label;
  final String value;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        CustomText(
          text: label,
          fontFamily: AppFonts.inriaSerif,
          fontSize: compact ? 7 : 8,
          fontWeight: FontWeight.w600,
          textColor: AppColors.deepGreen.withValues(alpha: 0.6),
          letterSpacing: 1,
        ),
        const SizedBox(height: 2),
        CustomText(
          text: value,
          fontFamily: AppFonts.inriaSerif,
          fontSize: compact ? 10 : 11,
          fontWeight: FontWeight.w600,
          textColor: AppColors.deepGreen,
          letterSpacing: 0.8,
        ),
      ],
    );
  }
}

class _OrderSummary extends StatelessWidget {
  const _OrderSummary({
    required this.wide,
    required this.orderCode,
    required this.amountLabel,
    required this.compact,
  });

  final bool wide;
  final String orderCode;
  final String amountLabel;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: EdgeInsets.symmetric(
        horizontal: wide ? 16 : 14.w,
        vertical: wide ? 14 : 12.h,
      ),
      decoration: BoxDecoration(
        color: AppColors.background,
        borderRadius: BorderRadius.circular(wide ? 14 : 12.r),
        border: Border.all(color: AppColors.pinkBorder),
      ),
      child: Column(
        children: [
          if (orderCode.isNotEmpty) ...[
            _SummaryRow(
              label: 'Order',
              value: orderCode,
              wide: wide,
              compact: compact,
            ),
            SizedBox(height: compact ? 6 : 8),
          ],
          _SummaryRow(
            label: 'Total',
            value: amountLabel,
            wide: wide,
            compact: compact,
            emphasize: true,
          ),
        ],
      ),
    );
  }
}

class _SummaryRow extends StatelessWidget {
  const _SummaryRow({
    required this.label,
    required this.value,
    required this.wide,
    required this.compact,
    this.emphasize = false,
  });

  final String label;
  final String value;
  final bool wide;
  final bool compact;
  final bool emphasize;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        CustomText(
          text: label,
          fontFamily: AppFonts.inriaSerif,
          fontSize: compact ? 12 : 13,
          textColor: AppColors.textSecondary,
        ),
        const Spacer(),
        CustomText(
          text: value,
          fontFamily: AppFonts.goudyOldStyle,
          fontSize: compact ? 14 : 15,
          fontWeight: emphasize ? FontWeight.w700 : FontWeight.w600,
          textColor: AppColors.darkGreen,
        ),
      ],
    );
  }
}

class _SecurityNote extends StatelessWidget {
  const _SecurityNote({required this.icon, required this.text});

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 17, color: AppColors.primary),
        const SizedBox(width: 8),
        Expanded(
          child: CustomText(
            text: text,
            fontFamily: AppFonts.inriaSerif,
            fontSize: 12,
            height: 1.45,
            textColor: AppColors.textPrimary,
          ),
        ),
      ],
    );
  }
}

class _StatusLine extends StatelessWidget {
  const _StatusLine({
    required this.wide,
    required this.icon,
    required this.text,
    this.loading = false,
    this.error = false,
  });

  final bool wide;
  final IconData? icon;
  final String text;
  final bool loading;
  final bool error;

  @override
  Widget build(BuildContext context) {
    final color = error ? AppColors.error : AppColors.textSecondary;
    return Padding(
      padding: EdgeInsets.only(top: wide ? 4 : 3.h),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (loading)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: SizedBox(
                width: wide ? 14 : 13.r,
                height: wide ? 14 : 13.r,
                child: const CircularProgressIndicator(strokeWidth: 2),
              ),
            )
          else if (icon != null)
            Padding(
              padding: const EdgeInsets.only(top: 1),
              child: Icon(icon, size: wide ? 15 : 14.r, color: color),
            )
          else
            const SizedBox.shrink(),
          SizedBox(width: wide ? 8 : 7.w),
          Expanded(
            child: CustomText(
              text: text,
              fontFamily: AppFonts.inriaSerif,
              fontSize: wide ? 12 : 11.sp,
              height: 1.45,
              textColor: color,
            ),
          ),
        ],
      ),
    );
  }
}
