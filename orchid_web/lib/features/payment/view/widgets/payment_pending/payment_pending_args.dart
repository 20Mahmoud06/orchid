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
  });

  final String orderId;
  final String orderCode;
  final String? walletPhone;
  final String? paymentMethod;
  final bool autoStart;
  final bool recoveredOrder;
  final bool returnToPaymentSelection;
  final String? ownerId;

  String get displayCode => orderCode.isEmpty ? '' : '#$orderCode';
}
