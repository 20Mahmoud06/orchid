import 'package:supabase_flutter/supabase_flutter.dart';

import '../models/paymob_payment.dart';

/// Talks to the Paymob Edge Function and reads the authoritative payment state
/// that the webhook writes.
class PaymobPaymentRepository {
  const PaymobPaymentRepository({SupabaseClient? client}) : _client = client;

  final SupabaseClient? _client;

  SupabaseClient get _supabase => _client ?? Supabase.instance.client;

  Future<PaymentCheckout> createCheckout(
    String orderId, {
    String? walletPhone,
  }) async {
    try {
      final body = <String, dynamic>{'order_id': orderId};
      if (walletPhone != null && walletPhone.trim().isNotEmpty) {
        body['wallet_phone'] = walletPhone.trim();
      }
      final response = await _supabase.functions.invoke(
        'paymob-create-intention',
        body: body,
      );
      final data = response.data;
      if (data is! Map) {
        throw const PaymentException(
          'The payment service returned an invalid response.',
        );
      }
      final json = <String, dynamic>{};
      data.forEach((key, value) => json[key.toString()] = value);
      final checkout = PaymentCheckout.fromJson(json);
      final uri = Uri.tryParse(checkout.checkoutUrl);
      if (uri == null || uri.scheme != 'https') {
        throw const PaymentException(
          'The payment service returned an unsafe checkout URL.',
        );
      }
      return checkout;
    } on FunctionException catch (error) {
      throw PaymentException(_functionMessage(error));
    } on PaymentException {
      rethrow;
    } catch (_) {
      throw const PaymentException(
        'Could not start the payment. Check your connection and try again.',
      );
    }
  }

  Future<PaymentSnapshot> fetchStatus(String orderId) async {
    try {
      final isUuid = RegExp(
        r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
      ).hasMatch(orderId.trim());

      final query = _supabase
          .from('orders')
          .select('id, order_code, status, payment_status, total');

      var order = await (isUuid
          ? query.eq('id', orderId.trim()).maybeSingle()
          : query.eq('order_code', orderId.trim()).maybeSingle());

      if (order == null && isUuid) {
        // If the client received a payment attempt ID / orderReference from
        // the provider redirect, look up the parent order ID via payment_attempts.
        final attemptRow = await _supabase
            .from('payment_attempts')
            .select('order_id')
            .eq('id', orderId.trim())
            .maybeSingle();
        if (attemptRow != null && attemptRow['order_id'] is String) {
          final parentOrderId = attemptRow['order_id'] as String;
          order = await _supabase
              .from('orders')
              .select('id, order_code, status, payment_status, total')
              .eq('id', parentOrderId)
              .maybeSingle();
        }
      }

      if (order == null) {
        throw const PaymentException('This order is no longer available.');
      }

      final resolvedId = order['id'] as String;
      final rows = await _supabase
          .from('payment_attempts')
          .select('id, provider, status, amount_cents, currency, created_at')
          .eq('order_id', resolvedId)
          .order('created_at', ascending: false)
          .order('id', ascending: false)
          .limit(50);

      final attempts = <Map<String, dynamic>>[
        for (final row in rows) Map<String, dynamic>.from(row),
      ];

      return PaymentSnapshot.fromRows(order: order, attempts: attempts);
    } on PaymentException {
      rethrow;
    } on PostgrestException catch (error) {
      throw PaymentException(
        error.code == '42501' || error.code == 'PGRST116'
            ? 'You do not have access to this payment.'
            : 'Could not check the payment status. Please try again.',
      );
    } catch (_) {
      throw const PaymentException(
        'Could not check the payment status. Check your connection and try again.',
      );
    }
  }

  /// Calls the `change_order_payment_method` RPC to safely switch
  /// `orders.payment_method` for an eligible unpaid PENDING order owned by the
  /// authenticated customer when no active/unresolved attempt exists.
  Future<void> changeOrderPaymentMethod({
    required String orderId,
    required String paymentMethod,
  }) async {
    try {
      await _supabase.rpc(
        'change_order_payment_method',
        params: {
          'p_order_id': orderId,
          'p_payment_method': paymentMethod,
        },
      );
    } on PostgrestException catch (error) {
      throw PaymentException(
        error.message.isNotEmpty
            ? error.message
            : 'Could not update the payment method for this order.',
      );
    } catch (_) {
      throw const PaymentException(
        'Could not update the payment method. Check your connection and try again.',
      );
    }
  }

  String _functionMessage(FunctionException error) {
    final details = error.details;
    if (details is Map) {
      final message = details['error'];
      if (message is String && message.trim().isNotEmpty) {
        return message;
      }
    }
    if (error.status == 401) {
      return 'Please sign in again to pay by card.';
    }
    if (error.status == 409) {
      return 'A payment is already in progress for this order.';
    }
    if (error.status == 503) {
      return 'Card payments are not configured yet.';
    }
    return 'Could not start the card payment. Please try again.';
  }
}
