import 'package:flutter/material.dart';

import '../../../../core/constants/app_colors.dart';
import '../../../../shared/widgets/custom_text.dart';
import 'wallet_provider.dart';

/// Closed-state field showing the selected wallet provider.
class WalletProviderDropdownTrigger extends StatelessWidget {
  final WalletProvider? selectedProvider;
  final String hintText;
  final bool isMenuOpen;
  final VoidCallback onTap;

  const WalletProviderDropdownTrigger({
    super.key,
    required this.selectedProvider,
    required this.hintText,
    required this.isMenuOpen,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final bool isSelected = selectedProvider != null;
    final Color borderColor = isSelected
        ? selectedProvider!.brandColor.withValues(alpha: 0.35)
        : AppColors.incrementButton;
    final Color textColor = isSelected
        ? selectedProvider!.brandColor
        : AppColors.textGrey;

    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: borderColor, width: isSelected ? 1.5 : 1),
        boxShadow: [
          if (isSelected)
            BoxShadow(
              color: selectedProvider!.brandColor.withValues(alpha: 0.08),
              blurRadius: 4,
              offset: const Offset(0, 1),
            ),
        ],
      ),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(10),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          child: Row(
            children: [
              Container(
                width: 24,
                height: 24,
                decoration: BoxDecoration(
                  color: isSelected
                      ? selectedProvider!.lightColor
                      : AppColors.incrementButton.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(
                    color: isSelected
                        ? selectedProvider!.brandColor.withValues(alpha: 0.25)
                        : AppColors.incrementButton.withValues(alpha: 0.25),
                  ),
                ),
                child: Icon(
                  isSelected
                      ? (selectedProvider!.icon ??
                            Icons.account_balance_wallet_outlined)
                      : Icons.account_balance_wallet_outlined,
                  color: isSelected
                      ? selectedProvider!.brandColor
                      : AppColors.textGrey,
                  size: 14,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: AnimatedSwitcher(
                  duration: const Duration(milliseconds: 200),
                  transitionBuilder: (child, animation) {
                    return FadeTransition(
                      opacity: animation,
                      child: child,
                    );
                  },
                  child: isSelected
                      ? CustomText(
                          key: ValueKey(selectedProvider!.name),
                          text: selectedProvider!.name,
                          textColor: textColor,
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        )
                      : CustomText(
                          key: ValueKey(hintText),
                          text: hintText,
                          textColor: AppColors.textGrey,
                          fontSize: 13,
                          fontWeight: FontWeight.w500,
                        ),
                ),
              ),
              AnimatedRotation(
                turns: isMenuOpen ? 0.5 : 0,
                duration: const Duration(milliseconds: 200),
                child: Container(
                  padding: const EdgeInsets.all(2),
                  decoration: BoxDecoration(
                    color: isSelected
                        ? selectedProvider!.lightColor.withValues(alpha: 0.4)
                        : AppColors.incrementButton.withValues(alpha: 0.08),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Icon(
                    Icons.arrow_drop_down,
                    color: isSelected
                        ? selectedProvider!.brandColor
                        : AppColors.textGrey,
                    size: 18,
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
