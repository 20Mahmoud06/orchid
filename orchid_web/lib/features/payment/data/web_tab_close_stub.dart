import 'package:flutter/foundation.dart';

/// Test override for [closeCurrentBrowserTab].
@visibleForTesting
bool Function()? webTabCloseOverride;

@visibleForTesting
void Function(String targetHashRoute)? returnUrlReplacementOverride;

/// Attempts to close the current browser tab. Returns `true` if the tab
/// closed, or `false` if closing is unsupported or blocked by the browser.
bool closeCurrentBrowserTab() {
  final override = webTabCloseOverride;
  if (override != null) return override();
  return false;
}

/// Removes transaction query parameters from the visible browser address bar
/// after navigation without reloading or redirecting.
void stripReturnQueryParameters(String targetHashRoute) {
  returnUrlReplacementOverride?.call(targetHashRoute);
}
