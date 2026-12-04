import 'dart:convert';

/// Canonical JSON representation used to compare retries of one unresolved
/// checkout intent. It does not generate or select the idempotency key.
class CheckoutRequestFingerprint {
  const CheckoutRequestFingerprint._();

  static String canonicalJson(Object? value) {
    if (value is Map) {
      final keys = value.keys.map((key) => key.toString()).toList()..sort();
      return '{${keys.map((key) => '${jsonEncode(key)}:${canonicalJson(value[key])}').join(',')}}';
    }
    if (value is List) {
      return '[${value.map(canonicalJson).join(',')}]';
    }
    return jsonEncode(value);
  }
}
