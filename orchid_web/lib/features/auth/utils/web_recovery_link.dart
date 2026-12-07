import '../../../core/router/app_routes.dart';

/// Canonical Orchid Web deployment URL.
///
/// Evidence: the GitHub repository homepage points at
/// `https://orchid-web-beta.vercel.app/`, that deployment is live, and the Web
/// payment tests use the same origin. The `orchid-orchidweb.vercel.app` URL in
/// `README.md` currently returns 404, so it cannot be used as a callback.
///
/// Override at build time when targeting a local or staging deployment:
/// `--dart-define=ORCHID_WEB_URL=http://localhost:8080`.
const String orchidWebOrigin = String.fromEnvironment(
  'ORCHID_WEB_URL',
  defaultValue: 'https://orchid-web-beta.vercel.app',
);

/// Stable Web-only callback for password-recovery emails.
///
/// Supabase appends its one-time PKCE `code` as a query parameter, producing
/// `https://.../?code=...#/reset-password`. The hash route survives both the
/// code exchange and a browser refresh, so the recovery screen stays open
/// until the user finishes or explicitly leaves it.
String get webPasswordRecoveryRedirect {
  final origin = orchidWebOrigin.endsWith('/')
      ? orchidWebOrigin.substring(0, orchidWebOrigin.length - 1)
      : orchidWebOrigin;
  return '$origin/#${AppRoutes.resetPassword}';
}

/// Recognises the Web password-recovery callback in [uri].
abstract class WebRecoveryLink {
  /// True when [uri] targets the recovery route, either directly or inside
  /// Flutter Web's hash fragment.
  static bool isRecoveryRoute(Uri uri) {
    if (_isResetPasswordPath(uri.path)) return true;
    if (uri.fragment.isEmpty) return false;
    final fragment = Uri.tryParse(uri.fragment);
    return fragment != null && _isResetPasswordPath(fragment.path);
  }

  static bool _isResetPasswordPath(String path) =>
      path == AppRoutes.resetPassword;
}
