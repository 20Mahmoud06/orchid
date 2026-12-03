import 'package:flutter/material.dart';

import '../../../../core/constants/app_colors.dart';
import '../../../../core/router/app_routes.dart';
import '../../../payment/data/web_tab_close.dart';
import '../../../payment/utils/payment_return_link.dart';
import '../../cubit/auth_cubit.dart';
import '../widgets/auth_web_ui.dart';

/// Web replacement for the (mobile) splash screen: immediately resolves the
/// remembered session and routes exactly once to login / main navigation /
/// profile completion — so a returning user stays logged in after a refresh,
/// and a new visitor lands straight on the auth screen with no splash.
class WebStartupGate extends StatefulWidget {
  const WebStartupGate({
    super.key,
    this.authStateResolver,
    this.returnUri,
  });

  /// Resolves the remembered session (login / home / completeProfile / ...).
  /// Defaults to the real auth cubit; tests inject a fixed answer.
  final Future<String> Function()? authStateResolver;

  /// The browser URL the app started on. Defaults to `Uri.base`; tests inject
  /// the URL a payment provider would have redirected to.
  final Uri? returnUri;

  @override
  State<WebStartupGate> createState() => _WebStartupGateState();
}

class _WebStartupGateState extends State<WebStartupGate> {
  @override
  void initState() {
    super.initState();
    _resolveRoute();
  }

  Future<void> _resolveRoute() async {
    final resolveAuthState =
        widget.authStateResolver ?? AuthCubit.instance.checkInitialAuthState;
    String authRoute;
    try {
      authRoute = await resolveAuthState().timeout(
        const Duration(seconds: 8),
      );
    } catch (_) {
      authRoute = 'login';
    }
    if (!mounted) return;

    final route = switch (authRoute) {
      'home' => AppRoutes.mainNav,
      'completeProfile' => AppRoutes.completeProfile,
      'forgotPassword' => AppRoutes.forgotPassword,
      _ => AppRoutes.login,
    };

    // A payment provider returns the customer to the web origin with its own
    // query parameters. A signed-in customer goes straight to the verification
    // screen; nothing in those parameters is treated as payment proof.
    final returnRoute = PaymentReturnLink.routeFor(
      widget.returnUri ?? Uri.base,
      signedIn: authRoute == 'home',
    );

    Navigator.of(
      context,
    ).pushNamedAndRemoveUntil(returnRoute ?? route, (route) => false);

    if (returnRoute != null) {
      // The callback values are needed only to select and correlate the order.
      // Remove every provider query value from the address bar after the named
      // result route has been installed, retaining only its order_id.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        stripReturnQueryParameters(returnRoute);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    // Minimal Orchid-branded loading view shown only while the remembered
    // session is being resolved — never the mobile splash animation.
    return const Scaffold(
      backgroundColor: Colors.white,
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            AuthBrandHeader(),
            SizedBox(height: 30),
            SizedBox(
              width: 28,
              height: 28,
              child: CircularProgressIndicator(
                color: AppColors.primary,
                strokeWidth: 2.5,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
