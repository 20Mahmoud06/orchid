import 'package:flutter/foundation.dart';
import 'package:web/web.dart' as web;

/// Test override for [closeCurrentBrowserTab].
@visibleForTesting
bool Function()? webTabCloseOverride;

@visibleForTesting
void Function(String targetHashRoute)? returnUrlReplacementOverride;

/// Attempts to close the current browser tab via `window.close()`.
/// Returns `true` if `window.closed` is true, or `false` if the browser blocked
/// script-initiated closing.
bool closeCurrentBrowserTab() {
  final override = webTabCloseOverride;
  if (override != null) return override();
  try {
    web.window.close();
    return web.window.closed;
  } catch (_) {
    return false;
  }
}

/// Removes transaction query parameters from the visible browser address bar
/// while preserving the Flutter Web hash route.
void stripReturnQueryParameters(String targetHashRoute) {
  final override = returnUrlReplacementOverride;
  if (override != null) {
    override(targetHashRoute);
    return;
  }
  try {
    final cleanHash =
        targetHashRoute.startsWith('#') ? targetHashRoute : '#$targetHashRoute';
    final cleanUrl = '${web.window.location.pathname}$cleanHash';
    web.window.history.replaceState(null, '', cleanUrl);
  } catch (_) {
    // Ignore history API errors in restricted contexts.
  }
}
