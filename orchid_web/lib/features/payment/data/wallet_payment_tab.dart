import 'package:flutter/foundation.dart';

import 'wallet_payment_tab_stub.dart'
    if (dart.library.js_interop) 'wallet_payment_tab_web.dart'
    as platform;
import 'wallet_payment_tab_types.dart';

export 'wallet_payment_tab_types.dart';

@visibleForTesting
WalletPaymentTab? Function()? walletPaymentTabOpenerOverride;

/// Opens one blank browser tab synchronously while the Wallet confirmation
/// click still has user activation. Returns null when blocked or unsupported.
WalletPaymentTab? openWalletPaymentTab() {
  final override = walletPaymentTabOpenerOverride;
  return override == null ? platform.openWalletPaymentTab() : override();
}
