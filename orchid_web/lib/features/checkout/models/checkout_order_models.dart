import '../data/checkout_intent_store.dart';

/// One line of the order being placed, in the shape the order summary renders:
/// a photo, a name, the composition/message and the line price.
class CheckoutLineItem {
  const CheckoutLineItem({
    required this.name,
    required this.image,
    required this.description,
    required this.price,
    required this.quantity,
  });

  final String name;
  final String image;
  final String description;
  final int price;
  final int quantity;
}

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
