import 'package:flutter/material.dart';
import 'package:ionicons/ionicons.dart';

import 'package:ORCHID/core/constants/app_colors.dart';
import 'package:ORCHID/core/constants/app_fonts.dart';
import 'package:ORCHID/shared/widgets/custom_text.dart';

/// Clear-cart confirmation, the mobile dialog at desktop sizing (fixed logical
/// pixels, maxWidth 440) so it matches the other web modals.
class WebClearCartDialog extends StatelessWidget {
  final VoidCallback onDeleteAll;
  final VoidCallback onCancel;

  const WebClearCartDialog({
    super.key,
    required this.onDeleteAll,
    required this.onCancel,
  });

  @override
  Widget build(BuildContext context) {
    return Dialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      backgroundColor: AppColors.background,
      insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 20),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 380),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 52,
                height: 52,
                decoration: const BoxDecoration(
                  color: AppColors.redBackground,
                  shape: BoxShape.circle,
                ),
                child: const Icon(
                  Ionicons.trash,
                  size: 26,
                  color: AppColors.redText,
                ),
              ),
              const SizedBox(height: 14),
              const CustomText(
                text: 'Clear Cart',
                fontFamily: AppFonts.goudyOldStyle,
                fontSize: 18,
                fontWeight: FontWeight.w700,
                textColor: AppColors.redText,
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 8),
              const CustomText(
                text:
                    'are you sure you want to remove all items '
                    'from your cart?\nthis action cannot be undone.',
                fontFamily: AppFonts.inriaSerif,
                fontSize: 13,
                textColor: AppColors.textPrimary,
                textAlign: TextAlign.center,
                height: 1.4,
              ),
              const SizedBox(height: 18),
              SizedBox(
                width: double.infinity,
                height: 44,
                child: ElevatedButton(
                  onPressed: onDeleteAll,
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppColors.canceledText,
                    elevation: 0,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                  child: const CustomText(
                    text: 'Delete All',
                    fontFamily: AppFonts.goudyOldStyle,
                    fontSize: 14,
                    fontWeight: FontWeight.bold,
                    textColor: AppColors.white,
                    letterSpacing: 0.5,
                  ),
                ),
              ),
              const SizedBox(height: 10),
              SizedBox(
                width: double.infinity,
                height: 44,
                child: ElevatedButton(
                  onPressed: onCancel,
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppColors.textFieldDarkerPink,
                    elevation: 0,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                  child: const CustomText(
                    text: 'Cancel',
                    fontFamily: AppFonts.goudyOldStyle,
                    fontSize: 14,
                    fontWeight: FontWeight.bold,
                    textColor: AppColors.darkGreen,
                    letterSpacing: 0.5,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
