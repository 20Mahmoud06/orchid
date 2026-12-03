import 'package:flutter/material.dart';

import '../../../../core/constants/app_colors.dart';
import '../../../../shared/widgets/custom_text.dart';
import 'wallet_provider.dart';

/// Scrollable overlay panel listing every wallet provider.
class WalletProviderMenu extends StatelessWidget {
  final WalletProvider? selectedProvider;
  final double width;
  final double maxHeight;
  final ValueChanged<WalletProvider> onSelected;

  const WalletProviderMenu({
    super.key,
    required this.selectedProvider,
    required this.width,
    required this.maxHeight,
    required this.onSelected,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      elevation: 2,
      color: Colors.white,
      borderRadius: BorderRadius.circular(10),
      clipBehavior: Clip.antiAlias,
      child: Container(
        constraints: BoxConstraints(maxHeight: maxHeight),
        width: width,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: AppColors.incrementButton.withValues(alpha: 0.15),
          ),
        ),
        child: SingleChildScrollView(
          physics: const ClampingScrollPhysics(),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final provider in WalletProvider.providers)
                _WalletProviderMenuOption(
                  provider: provider,
                  isSelected: selectedProvider?.name == provider.name,
                  onTap: () => onSelected(provider),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _WalletProviderMenuOption extends StatelessWidget {
  final WalletProvider provider;
  final bool isSelected;
  final VoidCallback onTap;

  const _WalletProviderMenuOption({
    required this.provider,
    required this.isSelected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 10),
        width: double.infinity,
        decoration: BoxDecoration(
          color: isSelected
              ? provider.lightColor.withValues(alpha: 0.2)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(0),
        ),
        child: Row(
          children: [
            Container(
              width: 24,
              height: 24,
              decoration: BoxDecoration(
                color: provider.lightColor,
                borderRadius: BorderRadius.circular(6),
                border: Border.all(
                  color: provider.brandColor.withValues(alpha: 0.25),
                ),
              ),
              child: Icon(
                provider.icon ?? Icons.phone_android,
                color: provider.brandColor,
                size: 14,
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: CustomText(
                text: provider.name,
                textColor: isSelected
                    ? provider.brandColor
                    : AppColors.textGrey,
                fontWeight: isSelected ? FontWeight.w600 : FontWeight.w500,
                fontSize: 13,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            if (isSelected)
              Container(
                padding: const EdgeInsets.all(2),
                decoration: BoxDecoration(
                  color: provider.brandColor.withValues(alpha: 0.1),
                  shape: BoxShape.circle,
                ),
                child: Icon(
                  Icons.check_circle,
                  color: provider.brandColor,
                  size: 14,
                ),
              ),
          ],
        ),
      ),
    );
  }
}
