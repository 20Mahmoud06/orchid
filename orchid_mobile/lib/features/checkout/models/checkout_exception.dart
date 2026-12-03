/// Raised when an order cannot be placed; [message] is safe to show to the
/// user.
class CheckoutException implements Exception {
  const CheckoutException(this.message, {this.priceChanged = false});

  final String message;

  /// True when `create_order` rejected the submission because a price moved.
  /// The catalog has been reloaded so the customer can review the new prices
  /// before submitting again; nothing was ordered or charged.
  final bool priceChanged;

  @override
  String toString() => message;
}
