import 'package:supabase_flutter/supabase_flutter.dart';

/// Keeps the existing checkout RPC rejection classification and customer-facing
/// fallback copy separate from submission orchestration.
class CheckoutRpcErrorMapper {
  const CheckoutRpcErrorMapper._();

  static bool isDefinitiveCreateOrderRejection(PostgrestException error) {
    final message = error.message.trim().toLowerCase();
    if (error.code == '42501') return message == 'authentication required';
    if (error.code == 'P0001') {
      return message == 'could not allocate an order code';
    }
    if (error.code != '22023') return false;
    return const <String>{
      'payment method is invalid',
      'delivery date is required',
      'delivery date is invalid',
      'delivery address is required',
      'order items are invalid',
      'order item is invalid',
      'order item quantity is invalid',
      'order item product is invalid',
      'item is no longer available',
      'price changed while you were shopping',
      'custom bouquet is invalid',
      'custom bouquet quantity is invalid',
      'custom bouquet component is invalid',
      'custom bouquet flower is no longer available',
      'custom bouquet has too many flowers',
    }.contains(message);
  }

  static String customerMessage(String rawMessage) {
    final message = rawMessage.toLowerCase();
    // Two identical first submissions can race: the loser waits on the
    // idempotency primary key and then finds no stored response when the
    // winner's transaction rolled back. Nothing was ordered or charged, but
    // the raw SQL message is meaningless to a customer.
    if (message.contains('checkout submission record was not found')) {
      return 'An earlier attempt for this exact order did not complete, so no '
          'new order was created. Check your order history before trying '
          'again.';
    }
    if (message.contains('price changed')) {
      return 'Prices changed while you were shopping. Please review your '
          'cart and place the order again.';
    }
    if (message.contains('no longer available')) {
      return 'One of the items is no longer available. Please review your '
          'cart and try again.';
    }
    if (message.contains('custom bouquet')) {
      return 'Your custom bouquet could not be validated. Please rebuild it '
          'and try again.';
    }
    if (message.contains('delivery address is required') ||
        message.contains('delivery address is invalid') ||
        message.contains('delivery_address')) {
      return 'Please enter a valid delivery address and try again.';
    }
    if (message.contains('delivery date is required') ||
        message.contains('delivery date is invalid') ||
        message.contains('delivery_date')) {
      return 'Please choose a valid delivery date and try again.';
    }
    if (message.contains('authentication') ||
        message.contains('jwt') ||
        message.contains('sign in')) {
      return 'Please sign in to place an order';
    }
    if (message.contains('permission') ||
        message.contains('policy') ||
        message.contains('42501')) {
      return 'You do not have permission to place this order. Please sign in again.';
    }
    if (message.contains('could not find the function') ||
        message.contains('schema cache')) {
      return 'Order creation service is not installed on the database. Please apply the latest database migration.';
    }
    return 'Could not place your order. Check your connection and try again.';
  }
}
