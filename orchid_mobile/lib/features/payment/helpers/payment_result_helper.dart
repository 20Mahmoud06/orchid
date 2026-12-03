import 'dart:core';

/// Helper for detecting and extracting Paymob and online payment return URLs on Flutter Web.
class PaymentResultHelper {
  PaymentResultHelper._();

  /// Pluggable URI resolver. Defaults to [Uri.base].
  /// Can be overridden in widget/unit tests to simulate browser redirection URLs deterministically.
  static Uri Function() uriGetter = () => Uri.base;

  /// Returns the current URI from [uriGetter].
  static Uri get currentUri => uriGetter();

  /// Determines whether [uri] is an online payment result return URL.
  /// Handles:
  /// - Path `/payment-result` or `payment-result`
  /// - Hash fragment `/#/payment-result` or `/#/payment-result?...`
  static bool isPaymentResultUrl(Uri uri) {
    if (uri.path == '/payment-result' || uri.path == 'payment-result') {
      return true;
    }
    final fragment = uri.fragment.trim();
    if (fragment.isNotEmpty) {
      if (fragment == '/payment-result' ||
          fragment == 'payment-result' ||
          fragment.startsWith('/payment-result?') ||
          fragment.startsWith('payment-result?') ||
          fragment.startsWith('/payment-result/') ||
          fragment.startsWith('payment-result/')) {
        return true;
      }
      final fragUri =
          Uri.tryParse(fragment.startsWith('/') ? fragment : '/$fragment');
      if (fragUri != null && fragUri.path == '/payment-result') {
        return true;
      }
    }
    return false;
  }

  /// Extracts the order ID from query parameters or hash fragment query parameters.
  /// Ignores non-authoritative parameters like `success=...` or `txn_response_code=...`.
  static String? extractOrderId(Uri uri) {
    // 1. Check direct query parameters
    String? id = uri.queryParameters['order_id'] ??
        uri.queryParameters['orderCode'] ??
        uri.queryParameters['merchant_order_id'] ??
        uri.queryParameters['merchantOrderId'] ??
        uri.queryParameters['orderReference'] ??
        uri.queryParameters['order'] ??
        uri.queryParameters['id'];
    if (id != null && id.trim().isNotEmpty) {
      return id.trim();
    }

    // 2. Check hash fragment query parameters
    final fragment = uri.fragment.trim();
    if (fragment.isNotEmpty) {
      final fragUri =
          Uri.tryParse(fragment.startsWith('/') ? fragment : '/$fragment');
      if (fragUri != null) {
        id = fragUri.queryParameters['order_id'] ??
            fragUri.queryParameters['orderCode'] ??
            fragUri.queryParameters['merchant_order_id'] ??
            fragUri.queryParameters['merchantOrderId'] ??
            fragUri.queryParameters['orderReference'] ??
            fragUri.queryParameters['order'] ??
            fragUri.queryParameters['id'];
        if (id != null && id.trim().isNotEmpty) {
          return id.trim();
        }
      }
    }
    return null;
  }

  /// Validates whether [value] is a valid UUID format.
  static bool isValidUuid(String? value) {
    if (value == null) return false;
    return RegExp(
      r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
    ).hasMatch(value.trim());
  }

  /// A reference the status lookup accepts: either an Orchid order UUID or the
  /// human readable order code the customer sees in Order History.
  ///
  /// Still only a *reference*. It is sent to Supabase, which returns the
  /// authoritative order + payment state for the signed-in customer; nothing
  /// from the reference or the return URL is ever treated as payment proof.
  static bool isValidOrderReference(String? value) {
    if (value == null) return false;
    final reference = value.trim();
    if (reference.isEmpty) return false;
    if (isValidUuid(reference)) return true;
    return RegExp(r'^[A-Za-z0-9_-]{1,64}$').hasMatch(reference);
  }
}
