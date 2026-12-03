import '../../../data/wallet_payment_tab.dart';

/// Arguments for the online-payment status screen.
class PaymentPendingArgs {
  const PaymentPendingArgs({
    required this.orderId,
    required this.orderCode,
    this.walletPhone,
    this.paymentMethod,
    this.autoStart = false,
    this.recoveredOrder = false,
    this.returnToPaymentSelection = false,
    this.ownerId,
    this.walletPaymentTab,
  });

  final String orderId;
  final String orderCode;
  final String? walletPhone;
  final String? paymentMethod;
  final bool autoStart;
  final bool recoveredOrder;
  final bool returnToPaymentSelection;
  final String? ownerId;
  final WalletPaymentTab? walletPaymentTab;

  String get displayCode => orderCode.isEmpty ? '' : '#$orderCode';
}
