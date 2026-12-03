import 'package:flutter/foundation.dart';
import 'package:url_launcher/url_launcher.dart';

@visibleForTesting
Future<bool> Function(String checkoutUrl)? paymobCheckoutLauncherOverride;

/// Whether the hosted checkout page must be opened from a real user gesture.
///
/// On web `launchUrl(..., externalApplication)` is a `window.open` call. A
/// browser only allows it while the click that started the flow still has
/// transient activation; the wallet flow first creates the order and then asks
/// the backend for a Kashier session (two round trips plus Kashier's own API),
/// which routinely outlives it. The popup is then blocked, the app reports
/// "payment page could not be opened", and the wallet gateway never appears.
/// Native builds use an in-app browser and keep the automatic launch.
bool hostedCheckoutNeedsUserGesture = kIsWeb;

/// Opens Paymob's Unified Checkout page.
///
/// Mobile uses an in-app browser (Custom Tabs / SFSafariViewController) and
/// falls back to the external browser. Web opens a new tab so the Flutter app
/// stays alive and can poll the backend when the customer returns.
Future<bool> launchPaymobCheckout(String checkoutUrl) async {
  if (paymobCheckoutLauncherOverride != null) {
    return paymobCheckoutLauncherOverride!(checkoutUrl);
  }

  final uri = Uri.tryParse(checkoutUrl);
  if (uri == null || uri.scheme != 'https') return false;

  try {
    if (kIsWeb) {
      return await launchUrl(
        uri,
        mode: LaunchMode.externalApplication,
        webOnlyWindowName: '_blank',
      );
    }

    final opened = await launchUrl(uri, mode: LaunchMode.inAppBrowserView);
    if (opened) return true;
    return await launchUrl(uri, mode: LaunchMode.externalApplication);
  } catch (_) {
    try {
      return await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {
      return false;
    }
  }
}
