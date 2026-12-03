/// Optional existing-order context when resuming an eligible unpaid order from
/// Order History rather than creating a new order from the cart/bouquet draft.
class ExistingOrderPaymentArgs {
  const ExistingOrderPaymentArgs({
    required this.orderId,
    required this.orderCode,
    this.initialMethod,
    this.totalAmount,
    this.ownerId,
  });

  final String orderId;
  final String orderCode;
  final String? initialMethod;
  final int? totalAmount;
  final String? ownerId;
}
