import 'dart:convert';

import 'package:crypto/crypto.dart';

/// Produces the stable fingerprint used to reject changed retries for an
/// unresolved checkout intent.
class CheckoutRequestFingerprint {
  const CheckoutRequestFingerprint._();

  static String forParams(Map<String, dynamic> params) {
    return sha256.convert(utf8.encode(_canonicalJson(params))).toString();
  }

  static String _canonicalJson(Object? value) {
    if (value is Map) {
      final keys = value.keys.map((key) => key.toString()).toList()..sort();
      return '{${keys.map((key) => '${jsonEncode(key)}:${_canonicalJson(value[key])}').join(',')}}';
    }
    if (value is List) {
      return '[${value.map(_canonicalJson).join(',')}]';
    }
    return jsonEncode(value);
  }
}
