/// A browser tab opened synchronously from the customer's Wallet confirmation.
///
/// The tab is navigated only after the backend returns a trusted Kashier
/// checkout URL. Native platforms do not create this handle.
abstract interface class WalletPaymentTab {
  bool navigateTo(String checkoutUrl);

  void close();
}

/// Validates the provider URL before a pre-opened tab can be navigated.
bool isTrustedKashierCheckoutUrl(String checkoutUrl) {
  final uri = Uri.tryParse(checkoutUrl);
  if (uri == null ||
      uri.scheme != 'https' ||
      !uri.hasAuthority ||
      uri.userInfo.isNotEmpty ||
      (uri.hasPort && uri.port != 443)) {
    return false;
  }
  final host = uri.host.toLowerCase();
  if (RegExp(r'^(\d{1,3}\.){3}\d{1,3}$').hasMatch(host) ||
      host.startsWith('[') ||
      host.endsWith(']')) {
    return false;
  }
  const allowed = {
    'checkout.kashier.io',
    'test-checkout.kashier.io',
    'test-api.kashier.io',
    'api.kashier.io',
    'kashier.io',
  };
  return allowed.contains(host) ||
      (host.endsWith('.kashier.io') &&
          !host.contains('..') &&
          !host.startsWith('.'));
}
