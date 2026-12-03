import 'package:supabase_flutter/supabase_flutter.dart';

import '../models/paymob_payment.dart';

class KashierPaymentRepository {
  const KashierPaymentRepository({SupabaseClient? client}) : _client = client;

  final SupabaseClient? _client;

  SupabaseClient get _supabase => _client ?? Supabase.instance.client;

  Future<PaymentCheckout> createCheckout(String orderId) async {
    try {
      final response = await _supabase.functions.invoke(
        'kashier-create-session',
        body: {'order_id': orderId},
      );

      final data = response.data;

      if (data is! Map) {
        throw const PaymentException('Invalid Kashier response.');
      }

      final json = <String, dynamic>{};
      data.forEach((key, value) {
        json[key.toString()] = value;
      });

      if (json['provider'] != 'kashier') {
        throw const PaymentException('Invalid payment provider.');
      }

      final checkout = PaymentCheckout.fromJson(json);
      final uri = Uri.tryParse(checkout.checkoutUrl);

      if (uri == null ||
          uri.scheme != 'https' ||
          !uri.hasAuthority ||
          uri.userInfo.isNotEmpty ||
          (uri.hasPort && uri.port != 443) ||
          !_isAllowedKashierHost(uri.host)) {
        throw const PaymentException('Invalid Kashier checkout URL.');
      }

      return checkout;
    } on FunctionException catch (error) {
      throw PaymentException(_functionMessage(error));
    } on PaymentException {
      rethrow;
    } catch (_) {
      throw const PaymentException(
        'Could not start the wallet payment. Please try again.',
      );
    }
  }

  static bool _isAllowedKashierHost(String host) {
    final lower = host.toLowerCase();
    if (RegExp(r'^(\d{1,3}\.){3}\d{1,3}$').hasMatch(lower) ||
        lower.startsWith('[') ||
        lower.endsWith(']')) {
      return false;
    }
    const allowed = {
      'checkout.kashier.io',
      'test-checkout.kashier.io',
      'test-api.kashier.io',
      'api.kashier.io',
      'kashier.io',
    };
    if (allowed.contains(lower)) return true;
    return lower.endsWith('.kashier.io') &&
        !lower.contains('..') &&
        !lower.startsWith('.');
  }

  String _functionMessage(FunctionException error) {
    final details = error.details;

    if (details is Map && details['error'] is String) {
      return details['error'] as String;
    }

    if (error.status == 401) {
      return 'Please sign in again to complete payment.';
    }

    if (error.status == 409) {
      return 'A previous payment is still in progress. Check your order history.';
    }

    return 'Could not start the wallet payment. Please try again.';
  }
}
