import 'package:flutter/foundation.dart';

/// App-lifetime state of the Web password-recovery flow.
///
/// [RecoveryLinkHandler], [WebStartupGate] and [ForgotPasswordScreen] share
/// this single state so startup routing can never tear down a recovery screen
/// that the link handler (or the initial `/reset-password` URL) just opened.
///
/// Each mounted recovery screen claims a generation token. Only that owner —
/// or an unscoped sign-out — may clear the flow, so disposing an older screen
/// cannot cancel a newer one.
class RecoveryFlowState {
  RecoveryFlowState._();

  static final RecoveryFlowState instance = RecoveryFlowState._();

  int _generation = 0;
  bool _active = false;
  bool _screenVisible = false;

  /// True from the moment a recovery link is recognised until the user
  /// finishes or leaves the recovery flow.
  bool get isActive => _active;

  /// True once a recovery route has been installed on the navigation stack.
  bool get isScreenVisible => _screenVisible;

  /// Identity of the current flow. A screen may clear state only when this
  /// still matches the token it received from [claimScreen].
  int get generation => _generation;

  /// Marks a recovery link as recognised, before its screen is pushed.
  ///
  /// Repeated calls while the flow is already active reuse the current
  /// generation so a replayed auth callback does not start a competing flow.
  int begin() {
    if (!_active) {
      _generation++;
      _active = true;
    }
    return _generation;
  }

  /// Marks the recovery route as visible on the navigation stack without
  /// taking ownership. Used by the link handler and startup gate before the
  /// screen itself claims the flow.
  void screenShown() {
    _active = true;
    _screenVisible = true;
  }

  /// Takes ownership of the visible recovery flow. Each mounted recovery
  /// screen must call this so a later [exit] from an older screen is ignored.
  int claimScreen() {
    _generation++;
    _active = true;
    _screenVisible = true;
    return _generation;
  }

  /// Clears the flow after completion, explicit exit, or sign-out.
  ///
  /// When [ownerGeneration] is supplied, the flow is cleared only if that
  /// caller still owns it. An unscoped call (sign-out) always clears.
  void exit([int? ownerGeneration]) {
    if (ownerGeneration != null && ownerGeneration != _generation) {
      return;
    }
    _active = false;
    _screenVisible = false;
  }

  @visibleForTesting
  void reset() {
    _generation = 0;
    _active = false;
    _screenVisible = false;
  }
}
