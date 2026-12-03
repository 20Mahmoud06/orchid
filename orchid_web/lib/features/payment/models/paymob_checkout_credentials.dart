/// Client-safe credentials needed to mount Paymob's Pixel checkout.
///
/// The backend returns a Unified Checkout URL that already carries Paymob's
/// public key and the short-lived client secret. These are safe for the browser;
/// the secret key, API key and HMAC secret never leave the backend.
class PaymobCheckoutCredentials {
  const PaymobCheckoutCredentials({
    required this.publicKey,
    required this.clientSecret,
  });

  final String publicKey;
  final String clientSecret;

  /// Paymob's supported regional checkout hosts.
  ///
  /// An unknown host is treated as "cannot embed" so the caller can fall back to
  /// the backend-provided hosted checkout instead of mounting a third-party
  /// script against an unexpected origin.
  static const Set<String> _paymobHosts = {
    'accept.paymob.com',
    'oman.paymob.com',
    'ksa.paymob.com',
    'uae.paymob.com',
  };

  /// Reads `publicKey` + `clientSecret` from a Unified Checkout URL.
  ///
  /// Returns `null` when the URL is malformed, is not an HTTPS Paymob URL, or
  /// does not contain both values. No error message ever includes the values.
  static PaymobCheckoutCredentials? tryParse(String checkoutUrl) {
    final uri = Uri.tryParse(checkoutUrl.trim());
    if (uri == null || uri.scheme != 'https') return null;
    if (!_paymobHosts.contains(uri.host.toLowerCase())) return null;

    final publicKey =
        uri.queryParameters['publicKey'] ?? uri.queryParameters['public_key'];
    final clientSecret =
        uri.queryParameters['clientSecret'] ??
        uri.queryParameters['client_secret'];

    if (publicKey == null ||
        publicKey.trim().isEmpty ||
        clientSecret == null ||
        clientSecret.trim().isEmpty) {
      return null;
    }

    return PaymobCheckoutCredentials(
      publicKey: publicKey.trim(),
      clientSecret: clientSecret.trim(),
    );
  }
}
