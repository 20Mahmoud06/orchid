import 'dart:async';

import 'package:web/web.dart' as web;

import 'wallet_payment_tab_types.dart';

const _blankTabLifetime = Duration(minutes: 1);

WalletPaymentTab? openWalletPaymentTab() {
  web.Window? window;
  try {
    window = web.window.open('about:blank', '_blank');
    if (window == null) return null;
    // Keep the app tab isolated from the external checkout page.
    try {
      window.opener = null;
    } catch (_) {
      // Opening and controlling the tab remains useful if opener isolation is
      // unavailable in a restricted browser context.
    }
    return _BrowserWalletPaymentTab(window);
  } catch (_) {
    try {
      window?.close();
    } catch (_) {
      // Best-effort cleanup for a browser that blocks script-initiated close.
    }
    return null;
  }
}

class _BrowserWalletPaymentTab implements WalletPaymentTab {
  _BrowserWalletPaymentTab(this._window) {
    _expiry = Timer(_blankTabLifetime, close);
  }

  final web.Window _window;
  late final Timer _expiry;
  bool _closed = false;

  @override
  bool navigateTo(String checkoutUrl) {
    final uri = Uri.tryParse(checkoutUrl);
    if (_closed || !isTrustedKashierCheckoutUrl(checkoutUrl)) return false;
    try {
      if (_window.closed) return false;
      _expiry.cancel();
      // Assigning location is permitted across origins and reuses this exact
      // WindowProxy rather than requesting a second popup.
      _window.location.href = uri.toString();
      return true;
    } catch (_) {
      return false;
    }
  }

  @override
  void close() {
    if (_closed) return;
    _closed = true;
    _expiry.cancel();
    try {
      if (!_window.closed) _window.close();
    } catch (_) {
      // Browsers may block closing a tab after user/browser intervention.
    }
  }
}
