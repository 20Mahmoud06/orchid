import 'package:ORCHID/core/constants/app_colors.dart';
import 'package:ORCHID/core/constants/app_fonts.dart';
import 'package:ORCHID/shared/widgets/custom_text.dart';
import 'package:flutter/material.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:ionicons/ionicons.dart';

class EmbeddedCardCheckoutHeader extends StatelessWidget {
  const EmbeddedCardCheckoutHeader({
    super.key,
    required this.wide,
    required this.amountLabel,
  });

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

class EmbeddedCardCheckoutPreview extends StatelessWidget {
  const EmbeddedCardCheckoutPreview({
    super.key,
    required this.wide,
    required this.compact,
  });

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
                      child: EmbeddedCardCaption(
                        label: 'CARD HOLDER',
                        value: 'YOUR NAME',
                        compact: compact,
                      ),
                    ),
                    const SizedBox(width: 12),
                    EmbeddedCardCaption(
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

class EmbeddedCardCaption extends StatelessWidget {
  const EmbeddedCardCaption({
    super.key,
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

class EmbeddedCardOrderSummary extends StatelessWidget {
  const EmbeddedCardOrderSummary({
    super.key,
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
            EmbeddedCardSummaryRow(
              label: 'Order',
              value: orderCode,
              wide: wide,
              compact: compact,
            ),
            SizedBox(height: compact ? 6 : 8),
          ],
          EmbeddedCardSummaryRow(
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

class EmbeddedCardSummaryRow extends StatelessWidget {
  const EmbeddedCardSummaryRow({
    super.key,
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

class EmbeddedCardSecurityNote extends StatelessWidget {
  const EmbeddedCardSecurityNote({
    super.key,
    required this.icon,
    required this.text,
  });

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

class EmbeddedCardStatusLine extends StatelessWidget {
  const EmbeddedCardStatusLine({
    super.key,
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
