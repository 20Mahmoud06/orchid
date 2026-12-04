import '../data/checkout_intent_store.dart';

/// A just-created order, returned so card checkout can create its Paymob
/// attempt without rebuilding the draft (which is cleared after insertion).
class PlacedOrder {
  const PlacedOrder({
    required this.id,
    required this.code,
    required this.total,
    required this.paymentMethod,
    required this.ownerId,
    this.receipt,
    this.isRecovery = false,
  });

  final String id;
  final String code;
  final int total;
  final String paymentMethod;
  final String ownerId;
  final CompletedCheckoutReceipt? receipt;
  final bool isRecovery;

  PlacedOrder copyWith({CompletedCheckoutReceipt? receipt}) => PlacedOrder(
    id: id,
    code: code,
    total: total,
    paymentMethod: paymentMethod,
    ownerId: ownerId,
    receipt: receipt ?? this.receipt,
    isRecovery: isRecovery,
  );
}
