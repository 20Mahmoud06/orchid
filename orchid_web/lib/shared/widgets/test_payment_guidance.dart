import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../core/constants/app_colors.dart';
import '../../core/constants/app_fonts.dart';
import 'app_snack_bar.dart';
import 'custom_text.dart';

enum TestPaymentKind { card, wallet }

class TestPaymentGuidance extends StatelessWidget {
  const TestPaymentGuidance({super.key, required this.kind});
  final TestPaymentKind kind;

  static const cardNumber = '5123450000000008';
  static const walletNumber = '01001001001';

  Future<void> _copy(BuildContext context, String value) async {
    await Clipboard.setData(ClipboardData(text: value));
    if (context.mounted) showAppSnackBar(context, 'Copied to clipboard');
  }

  @override
  Widget build(BuildContext context) {
    final isCard = kind == TestPaymentKind.card;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppColors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.cardBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(
                Icons.science_outlined,
                size: 18,
                color: AppColors.primary,
              ),
              const SizedBox(width: 6),
              const CustomText(
                text: 'TEST MODE',
                fontFamily: AppFonts.inriaSerif,
                fontSize: 13,
                fontWeight: FontWeight.bold,
                textColor: AppColors.primary,
              ),
            ],
          ),
          const SizedBox(height: 5),
          const CustomText(
            text:
                'Orchid payments are currently in test mode. Use the test details below to complete your payment.',
            fontSize: 12,
            textColor: AppColors.textSecondary,
          ),
          const SizedBox(height: 12),
          CustomText(
            text: isCard ? 'TEST CARD DETAILS' : 'TEST WALLET NUMBER',
            fontFamily: AppFonts.inriaSerif,
            fontSize: 12,
            fontWeight: FontWeight.bold,
            textColor: AppColors.black,
          ),
          const SizedBox(height: 6),
          if (isCard) ...[
            _CopyableValue(
              value: '5123 4500 0000 0008',
              onCopy: () => _copy(context, cardNumber),
            ),
            const SizedBox(height: 5),
            const CustomText(
              text: 'Expiry  01/39     CVV  123     Name  TEST ACCOUNT',
              fontSize: 12,
              textColor: AppColors.textSecondary,
            ),
          ] else ...[
            const CustomText(
              text: 'Use this test number on the Kashier payment page.',
              fontSize: 12,
              textColor: AppColors.textSecondary,
            ),
            const SizedBox(height: 5),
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
          style: const TextStyle(
            color: AppColors.black,
            fontFamily: AppFonts.inriaSerif,
            fontSize: 15,
            fontWeight: FontWeight.w600,
            letterSpacing: 0.5,
          ),
        ),
      ),
      TextButton.icon(
        onPressed: onCopy,
        icon: const Icon(Icons.copy, size: 16),
        label: const Text('Copy', style: TextStyle(fontSize: 12)),
      ),
    ],
  );
}
