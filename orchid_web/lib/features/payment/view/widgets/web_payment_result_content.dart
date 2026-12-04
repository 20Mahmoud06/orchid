import 'package:flutter/material.dart';
import 'package:ionicons/ionicons.dart';
import '../../../../../core/constants/app_colors.dart';
import '../../../../../core/constants/app_fonts.dart';
import '../../../../../shared/widgets/custom_button.dart';
import '../../../../../shared/widgets/custom_text.dart';
import '../../../../../shared/widgets/orchid_brand_widget.dart';
import '../../models/paymob_payment.dart';
import 'web_payment_result_state.dart';

/// Presentation-only content for the authoritative Web payment result screen.
/// Payment verification, ownership checks, and navigation timing remain in
/// [WebPaymentResultScreen].
class WebPaymentResultContent extends StatelessWidget {
  const WebPaymentResultContent({
    super.key,
    required this.state,
    required this.snapshot,
    required this.errorMessage,
    required this.resolvedOrderId,
    required this.isDesktop,
    required this.onHome,
    required this.onOrderHistory,
    required this.onRetryCheckout,
    required this.onCheckStatus,
    required this.onContactSupport,
  });

  final WebPaymentResultState state;
  final PaymentSnapshot? snapshot;
  final String? errorMessage;
  final String? resolvedOrderId;
  final bool isDesktop;
  final VoidCallback onHome;
  final VoidCallback onOrderHistory;
  final VoidCallback onRetryCheckout;
  final VoidCallback onCheckStatus;
  final VoidCallback onContactSupport;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildHeader(),
        const SizedBox(height: 28),
        _buildCard(isDesktop),
      ],
    );
  }

  Widget _buildHeader() {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        const OrchidBrandWidget(
          flowerSize: 28,
          orchidFontSize: 22,
          flowerShopFontSize: 10,
          spacing: 2,
        ),
        TextButton.icon(
          onPressed: onHome,
          icon: const Icon(
            Ionicons.home_outline,
            size: 18,
            color: AppColors.primary,
          ),
          label: const CustomText(
            text: 'Home',
            fontFamily: AppFonts.goudyOldStyle,
            fontSize: 16,
            fontWeight: FontWeight.bold,
            textColor: AppColors.primary,
          ),
        ),
      ],
    );
  }

  Widget _buildCard(bool isDesktop) {
    return Container(
      decoration: BoxDecoration(
        color: AppColors.white,
        borderRadius: BorderRadius.circular(20),
        boxShadow: const [
          BoxShadow(
            color: Color(0x10000000),
            blurRadius: 18,
            offset: Offset(0, 6),
          ),
        ],
      ),
      padding: EdgeInsets.all(isDesktop ? 36 : 24),
      child: switch (state) {
        WebPaymentResultState.loading => _buildLoadingState(),
        WebPaymentResultState.pending => _buildPendingState(),
        WebPaymentResultState.confirmed => _buildConfirmedState(),
        WebPaymentResultState.failed => _buildFailedState(),
        WebPaymentResultState.canceled => _buildCanceledState(),
        WebPaymentResultState.review => _buildReviewState(),
        WebPaymentResultState.networkError => _buildNetworkErrorState(),
        WebPaymentResultState.notFound => _buildNotFoundState(),
      },
    );
  }

  Widget _buildLoadingState() {
    return const Padding(
      padding: EdgeInsets.symmetric(vertical: 40),
      child: Column(
        children: [
          SizedBox(
            width: 48,
            height: 48,
            child: CircularProgressIndicator(
              strokeWidth: 3,
              color: AppColors.primary,
            ),
          ),
          SizedBox(height: 24),
          CustomText(
            text: 'Checking Payment Status',
            fontFamily: AppFonts.goudyOldStyle,
            fontSize: 22,
            fontWeight: FontWeight.bold,
            textColor: AppColors.black,
          ),
          SizedBox(height: 12),
          CustomText(
            text: 'Communicating with the payment processor...',
            textColor: AppColors.textSecondary,
            fontSize: 14,
            textAlign: TextAlign.center,
          ),
        ],
      ),
    );
  }

  Widget _buildPendingState() {
    return Column(
      children: [
        Container(
          width: 72,
          height: 72,
          decoration: BoxDecoration(
            color: const Color(0xFFFFF3CD),
            shape: BoxShape.circle,
            border: Border.all(color: const Color(0xFFFFEEBA), width: 2),
          ),
          child: const Center(
            child: SizedBox(
              width: 36,
              height: 36,
              child: CircularProgressIndicator(
                strokeWidth: 3.5,
                color: Color(0xFF856404),
              ),
            ),
          ),
        ),
        const SizedBox(height: 20),
        const CustomText(
          text: 'Verifying Payment...',
          fontFamily: AppFonts.goudyOldStyle,
          fontSize: 24,
          fontWeight: FontWeight.bold,
          textColor: AppColors.black,
        ),
        const SizedBox(height: 10),
        const CustomText(
          text:
              'Waiting for Paymob and your bank to confirm the transaction. This usually takes just a few seconds.',
          textColor: AppColors.textSecondary,
          fontSize: 14,
          textAlign: TextAlign.center,
        ),
        if (errorMessage != null) ...[
          const SizedBox(height: 14),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: const Color(0xFFFFF8E1),
              borderRadius: BorderRadius.circular(8),
            ),
            child: CustomText(
              text: errorMessage!,
              textColor: const Color(0xFFB78103),
              fontSize: 13,
              textAlign: TextAlign.center,
            ),
          ),
        ],
        const SizedBox(height: 24),
        _buildDetailsTable(),
        const SizedBox(height: 28),
        Row(
          children: [
            Expanded(
              child: CustomButton(
                label: 'CHECK NOW',
                fontFamily: AppFonts.goudyOldStyle,
                fontSize: 16,
                fontWeight: FontWeight.bold,
                textColor: AppColors.black,
                backgroundColor: AppColors.textFieldPink,
                height: 48,
                borderRadius: BorderRadius.circular(12),
                boxShadow: const [],
                onPressed: onCheckStatus,
              ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: OutlinedButton(
                onPressed: onOrderHistory,
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size.fromHeight(48),
                  side: const BorderSide(color: AppColors.primary),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
                child: const CustomText(
                  text: 'View in Orders',
                  fontFamily: AppFonts.goudyOldStyle,
                  fontSize: 15,
                  fontWeight: FontWeight.bold,
                  textColor: AppColors.primary,
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildConfirmedState() {
    return Column(
      children: [
        Container(
          width: 76,
          height: 76,
          decoration: const BoxDecoration(
            color: Color(0xFFE8F5E9),
            shape: BoxShape.circle,
          ),
          child: const Center(
            child: Icon(
              Ionicons.checkmark_circle,
              color: Color(0xFF2E7D32),
              size: 52,
            ),
          ),
        ),
        const SizedBox(height: 20),
        const CustomText(
          text: 'Payment Confirmed!',
          fontFamily: AppFonts.goudyOldStyle,
          fontSize: 26,
          fontWeight: FontWeight.bold,
          textColor: AppColors.primary,
        ),
        const SizedBox(height: 10),
        const CustomText(
          text:
              'Thank you! Your transaction has been authoritatively verified. Orchid is now preparing your order.',
          textColor: AppColors.textSecondary,
          fontSize: 14,
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 24),
        _buildDetailsTable(),
        const SizedBox(height: 28),
        CustomButton(
          label: 'VIEW ORDER IN HISTORY',
          fontFamily: AppFonts.goudyOldStyle,
          fontSize: 16,
          fontWeight: FontWeight.bold,
          textColor: AppColors.white,
          backgroundColor: AppColors.primary,
          height: 50,
          borderRadius: BorderRadius.circular(12),
          boxShadow: const [],
          onPressed: onOrderHistory,
        ),
        const SizedBox(height: 12),
        TextButton(
          onPressed: onHome,
          child: const CustomText(
            text: 'Continue Shopping',
            fontFamily: AppFonts.goudyOldStyle,
            fontSize: 16,
            textColor: AppColors.primary,
            fontWeight: FontWeight.bold,
          ),
        ),
      ],
    );
  }

  Widget _buildFailedState() {
    return Column(
      children: [
        Container(
          width: 76,
          height: 76,
          decoration: const BoxDecoration(
            color: Color(0xFFFFEBEE),
            shape: BoxShape.circle,
          ),
          child: const Center(
            child: Icon(
              Ionicons.close_circle,
              color: Color(0xFFC62828),
              size: 52,
            ),
          ),
        ),
        const SizedBox(height: 20),
        const CustomText(
          text: 'Payment Failed',
          fontFamily: AppFonts.goudyOldStyle,
          fontSize: 24,
          fontWeight: FontWeight.bold,
          textColor: Color(0xFFC62828),
        ),
        const SizedBox(height: 10),
        const CustomText(
          text:
              'Your payment could not be processed by your bank or the payment processor. No charges were captured.',
          textColor: AppColors.textSecondary,
          fontSize: 14,
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 24),
        _buildDetailsTable(),
        const SizedBox(height: 28),
        CustomButton(
          label: 'TRY AGAIN',
          fontFamily: AppFonts.goudyOldStyle,
          fontSize: 16,
          fontWeight: FontWeight.bold,
          textColor: AppColors.black,
          backgroundColor: AppColors.textFieldPink,
          height: 50,
          borderRadius: BorderRadius.circular(12),
          boxShadow: const [],
          onPressed: onRetryCheckout,
        ),
        const SizedBox(height: 12),
        TextButton(
          onPressed: onHome,
          child: const CustomText(
            text: 'Return Home',
            fontFamily: AppFonts.goudyOldStyle,
            fontSize: 15,
            textColor: AppColors.primary,
          ),
        ),
      ],
    );
  }

  Widget _buildCanceledState() {
    return Column(
      children: [
        Container(
          width: 76,
          height: 76,
          decoration: const BoxDecoration(
            color: Color(0xFFFFF3E0),
            shape: BoxShape.circle,
          ),
          child: const Center(
            child: Icon(
              Ionicons.alert_circle,
              color: Color(0xFFEF6C00),
              size: 52,
            ),
          ),
        ),
        const SizedBox(height: 20),
        const CustomText(
          text: 'Payment Canceled',
          fontFamily: AppFonts.goudyOldStyle,
          fontSize: 24,
          fontWeight: FontWeight.bold,
          textColor: Color(0xFFEF6C00),
        ),
        const SizedBox(height: 10),
        const CustomText(
          text:
              'You canceled the payment session before completing it. You can resume checkout anytime.',
          textColor: AppColors.textSecondary,
          fontSize: 14,
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 24),
        _buildDetailsTable(),
        const SizedBox(height: 28),
        CustomButton(
          label: 'RESUME PAYMENT',
          fontFamily: AppFonts.goudyOldStyle,
          fontSize: 16,
          fontWeight: FontWeight.bold,
          textColor: AppColors.black,
          backgroundColor: AppColors.textFieldPink,
          height: 50,
          borderRadius: BorderRadius.circular(12),
          boxShadow: const [],
          onPressed: onRetryCheckout,
        ),
        const SizedBox(height: 12),
        TextButton(
          onPressed: onHome,
          child: const CustomText(
            text: 'Return Home',
            fontFamily: AppFonts.goudyOldStyle,
            fontSize: 15,
            textColor: AppColors.primary,
          ),
        ),
      ],
    );
  }

  Widget _buildReviewState() {
    return Column(
      children: [
        Container(
          width: 76,
          height: 76,
          decoration: const BoxDecoration(
            color: Color(0xFFEDE7F6),
            shape: BoxShape.circle,
          ),
          child: const Center(
            child: Icon(
              Ionicons.shield_checkmark,
              color: Color(0xFF512DA8),
              size: 48,
            ),
          ),
        ),
        const SizedBox(height: 20),
        const CustomText(
          text: 'Payment Under Review',
          fontFamily: AppFonts.goudyOldStyle,
          fontSize: 24,
          fontWeight: FontWeight.bold,
          textColor: Color(0xFF512DA8),
        ),
        const SizedBox(height: 10),
        CustomText(
          text:
              errorMessage ??
              'The payment processor reported an uncertain outcome or dispute for this transaction. Orchid support is reviewing it to ensure your account is protected.',
          textColor: AppColors.textSecondary,
          fontSize: 14,
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 24),
        _buildDetailsTable(),
        const SizedBox(height: 28),
        CustomButton(
          label: 'VIEW IN ORDER HISTORY',
          fontFamily: AppFonts.goudyOldStyle,
          fontSize: 16,
          fontWeight: FontWeight.bold,
          textColor: AppColors.white,
          backgroundColor: AppColors.primary,
          height: 50,
          borderRadius: BorderRadius.circular(12),
          boxShadow: const [],
          onPressed: onOrderHistory,
        ),
        const SizedBox(height: 12),
        TextButton(
          onPressed: onContactSupport,
          child: const CustomText(
            text: 'Contact Orchid Support',
            fontFamily: AppFonts.goudyOldStyle,
            fontSize: 15,
            textColor: AppColors.primary,
          ),
        ),
      ],
    );
  }

  Widget _buildNetworkErrorState() {
    return Column(
      children: [
        Container(
          width: 76,
          height: 76,
          decoration: const BoxDecoration(
            color: Color(0xFFFBE9E7),
            shape: BoxShape.circle,
          ),
          child: const Center(
            child: Icon(
              Ionicons.cloud_offline,
              color: Color(0xFFD84315),
              size: 48,
            ),
          ),
        ),
        const SizedBox(height: 20),
        const CustomText(
          text: 'Connection Error',
          fontFamily: AppFonts.goudyOldStyle,
          fontSize: 24,
          fontWeight: FontWeight.bold,
          textColor: Color(0xFFD84315),
        ),
        const SizedBox(height: 10),
        CustomText(
          text:
              errorMessage ??
              'Could not reach the payment verification server. Please check your internet connection.',
          textColor: AppColors.textSecondary,
          fontSize: 14,
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 28),
        CustomButton(
          label: 'RETRY NOW',
          fontFamily: AppFonts.goudyOldStyle,
          fontSize: 16,
          fontWeight: FontWeight.bold,
          textColor: AppColors.black,
          backgroundColor: AppColors.textFieldPink,
          height: 50,
          borderRadius: BorderRadius.circular(12),
          boxShadow: const [],
          onPressed: onCheckStatus,
        ),
        const SizedBox(height: 12),
        TextButton(
          onPressed: onOrderHistory,
          child: const CustomText(
            text: 'Check Order History',
            fontFamily: AppFonts.goudyOldStyle,
            fontSize: 15,
            textColor: AppColors.primary,
          ),
        ),
      ],
    );
  }

  Widget _buildNotFoundState() {
    return Column(
      children: [
        Container(
          width: 76,
          height: 76,
          decoration: const BoxDecoration(
            color: Color(0xFFECEFF1),
            shape: BoxShape.circle,
          ),
          child: const Center(
            child: Icon(Ionicons.search, color: Color(0xFF455A64), size: 44),
          ),
        ),
        const SizedBox(height: 20),
        const CustomText(
          text: 'Order Not Found',
          fontFamily: AppFonts.goudyOldStyle,
          fontSize: 24,
          fontWeight: FontWeight.bold,
          textColor: Color(0xFF455A64),
        ),
        const SizedBox(height: 10),
        CustomText(
          text:
              errorMessage ??
              'We could not locate this order session. You can review your recent orders.',
          textColor: AppColors.textSecondary,
          fontSize: 14,
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 28),
        CustomButton(
          label: 'GO TO MY ORDERS',
          fontFamily: AppFonts.goudyOldStyle,
          fontSize: 16,
          fontWeight: FontWeight.bold,
          textColor: AppColors.black,
          backgroundColor: AppColors.textFieldPink,
          height: 50,
          borderRadius: BorderRadius.circular(12),
          boxShadow: const [],
          onPressed: onOrderHistory,
        ),
        const SizedBox(height: 12),
        TextButton(
          onPressed: onHome,
          child: const CustomText(
            text: 'Return Home',
            fontFamily: AppFonts.goudyOldStyle,
            fontSize: 15,
            textColor: AppColors.primary,
          ),
        ),
      ],
    );
  }

  Widget _buildDetailsTable() {
    final code = snapshot?.orderCode ?? resolvedOrderId ?? '—';
    final amountText = snapshot?.amountCents != null
        ? '${((snapshot!.amountCents!) / 100.0).toStringAsFixed(2)} ${snapshot?.currency ?? "EGP"}'
        : '—';
    final pStatus = snapshot?.orderPaymentStatus ?? '—';

    return Container(
      decoration: BoxDecoration(
        color: const Color(0xFFF9F9F9),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFFE8E8E8)),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Column(
        children: [
          _buildRow('Order Reference', code),
          const Divider(height: 16),
          _buildRow('Amount', amountText),
          const Divider(height: 16),
          _buildRow('Payment Status', pStatus.toUpperCase()),
        ],
      ),
    );
  }

  Widget _buildRow(String label, String value) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        CustomText(
          text: label,
          fontSize: 13,
          textColor: AppColors.textSecondary,
        ),
        CustomText(
          text: value,
          fontSize: 13,
          fontWeight: FontWeight.bold,
          textColor: AppColors.black,
        ),
      ],
    );
  }
}
