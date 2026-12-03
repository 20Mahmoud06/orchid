import 'dart:async';

import 'package:flutter/material.dart';

/// A progress dialog handle that removes only the route it created.
class OwnedLoadingDialog {
  OwnedLoadingDialog._(this._navigator, this._route);

  final NavigatorState _navigator;
  final Route<void> _route;
  bool _dismissed = false;

  factory OwnedLoadingDialog.show(BuildContext context) {
    final navigator = Navigator.of(context, rootNavigator: true);
    final route = DialogRoute<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => const Center(child: CircularProgressIndicator()),
    );
    unawaited(navigator.push<void>(route).then<void>((_) {}));
    return OwnedLoadingDialog._(navigator, route);
  }

  void dismiss() {
    if (_dismissed) return;
    _dismissed = true;
    if (_route.isActive && _navigator.mounted) {
      _navigator.removeRoute(_route);
    }
  }
}
