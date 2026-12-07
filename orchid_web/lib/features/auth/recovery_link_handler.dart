import 'dart:async';

import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/app_keys.dart';
import '../../core/router/app_routes.dart';
import '../../shared/widgets/app_snack_bar.dart';
import 'recovery_flow_state.dart';
import 'utils/web_recovery_link.dart';

/// App-lifetime handler for password reset links.
///
/// Initialized once from `main()` so the app keeps reacting to
/// `passwordRecovery` auth events no matter which screen is on top. Navigation
/// happens through the global [navigatorKey].
class RecoveryLinkHandler {
  RecoveryLinkHandler._();

  static final RecoveryLinkHandler instance = RecoveryLinkHandler._();

  StreamSubscription<AuthState>? _subscription;

  /// Starts listening for auth events. Safe to call multiple times.
  void init() {
    // A recovery link opened directly already lands on /reset-password because
    // Flutter Web uses the URL hash as the initial route. Mark the flow before
    // subscribing so the replayed passwordRecovery event does not push a
    // second recovery screen on top of the one the router is about to build.
    if (WebRecoveryLink.isRecoveryRoute(Uri.base)) {
      RecoveryFlowState.instance.begin();
    }

    _subscription ??= Supabase.instance.client.auth.onAuthStateChange.listen(
      _onAuthStateChange,
      onError: _onAuthError,
    );
  }

  void _onAuthStateChange(AuthState state) {
    if (state.event == AuthChangeEvent.signedOut) {
      // Recovery (or any other) flow is finished; allow the next link to work.
      RecoveryFlowState.instance.exit();
      return;
    }

    if (state.event != AuthChangeEvent.passwordRecovery) return;
    if (RecoveryFlowState.instance.isActive) return;

    RecoveryFlowState.instance.begin();
    _pushRecoveryScreen();
  }

  @visibleForTesting
  void debugHandlePasswordRecovery() {
    _onAuthStateChange(AuthState(AuthChangeEvent.passwordRecovery, null));
  }

  @visibleForTesting
  void debugHandleSignedOut() {
    _onAuthStateChange(AuthState(AuthChangeEvent.signedOut, null));
  }

  void _onAuthError(Object error, StackTrace stackTrace) {
    if (error is AuthException && error is! AuthRetryableFetchException) {
      _showMessage(
        'this reset link is invalid or has expired, please request a new one',
        isError: true,
      );
      return;
    }
  }

  void _pushRecoveryScreen() {
    if (RecoveryFlowState.instance.isScreenVisible) return;

    final navigator = navigatorKey.currentState;
    if (navigator == null) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _pushRecoveryScreen(),
      );
      return;
    }

    // Recovery owns the whole stack: startup may still be resolving its
    // remembered-session route underneath, and must not be able to pop the
    // recovery screen once it has opened.
    RecoveryFlowState.instance.screenShown();
    navigator.pushNamedAndRemoveUntil(
      AppRoutes.resetPassword,
      (route) => false,
    );
  }

  void _showMessage(String message, {bool isError = false}) {
    final messenger = scaffoldMessengerKey.currentState;
    if (messenger == null) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _showMessage(message, isError: isError),
      );
      return;
    }
    showAppSnackBarWith(messenger, message, isError: isError);
  }
}
