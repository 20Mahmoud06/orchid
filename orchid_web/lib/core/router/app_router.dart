import 'package:flutter/material.dart';

import 'package:ORCHID/features/my_bank_cart/view/screens/my_bank_cart_screen.dart';
import 'package:ORCHID/features/my_wallet/view/screens/my_wallet_screen.dart';
import 'package:ORCHID/features/payment/models/existing_order_payment_args.dart';
import 'package:ORCHID/features/payment/view/widgets/payment_pending/payment_pending_args.dart';
import '../../features/account/view/screens/about_screen.dart';
import '../../features/account/view/screens/privacy_policy_screen.dart';
import '../../features/account/view/screens/terms_conditions_screen.dart';
import '../../features/add_message/view/screens/add_message_screen.dart';
import '../../features/auth/view/screens/forgot_password_screen.dart';
import '../../features/auth/view/screens/login_screen.dart';
import '../../features/auth/view/screens/sign_up_screen.dart';
import '../../features/auth/view/screens/web_startup_gate.dart';
import '../../features/bouquet/view/screens/view_bouquet_screen.dart';
import '../../features/cart/view/screens/cart_screen.dart';
import '../../features/choose_bouquets/view/screens/choose_bouquets_screen.dart';
import '../../features/choose_flowers/view/screens/choose_flowers_screen.dart';
import '../../features/confirm/view/screens/confirm_screen.dart';
import '../../features/delivery/view/screens/delivery_details_screen.dart';
import '../../features/favorites/view/screens/favorites_screen.dart';
import '../../features/inspiration/models/inspiration_item.dart';
import '../../features/inspiration/view/screens/inspiration_screen.dart';
import '../../features/order/models/customer_order.dart';
import '../../features/order/view/screens/order_details_screen.dart';
import '../../features/order/view/screens/order_history_screen.dart';
import '../../features/order/view/screens/order_summary_screen.dart';
import '../../features/payment/view/screens/payment_pending_screen.dart';
import '../../features/payment/view/screens/payment_screen.dart';
import '../../features/payment/view/screens/web_payment_result_screen.dart';
import '../../features/payment/view/screens/web_payment_return_screen.dart';
import '../../features/profile/view/screens/complete_profile_screen.dart';
import '../../features/profile/view/screens/contact_us_screen.dart';
import '../../features/profile/view/screens/edit_profile_screen.dart';
import '../../features/profile/view/screens/main_navigation_screen.dart';
import '../../shared/widgets/selected_item_highlight.dart';
import 'app_routes.dart';

/// Centralized route generator for Orchid application navigation.
abstract class AppRouter {
  static Route<dynamic> generateRoute(RouteSettings settings) {
    var settingsUri = Uri.tryParse(settings.name ?? '') ??
        Uri(path: settings.name ?? '');
    var routePath =
        settingsUri.path.isNotEmpty ? settingsUri.path : (settings.name ?? '');

    // Support Flutter Web hash-based URLs (e.g. /#/payment-result?...)
    if (settingsUri.fragment.isNotEmpty && settingsUri.fragment.startsWith('/')) {
      final fragUri = Uri.tryParse(settingsUri.fragment);
      if (fragUri != null && fragUri.path.isNotEmpty) {
        routePath = fragUri.path;
        settingsUri = fragUri;
      }
    }

    switch (routePath) {
      case AppRoutes.splash:
        // Resolve the remembered session and route straight to the right
        // screen (login / home / complete profile).
        return MaterialPageRoute(
          settings: settings,
          builder: (_) => const WebStartupGate(),
        );

      case AppRoutes.login:
        return MaterialPageRoute(
          settings: settings,
          builder: (context) => LoginScreen(
            onNavigateToSignup: () => _navigateToSignUp(context),
            onNavigateToForgotPassword: () =>
                _navigateToForgotPassword(context),
          ),
        );

      case AppRoutes.signup:
        return MaterialPageRoute(
          settings: settings,
          builder: (context) => SignUpScreen(
            onNavigateToLogin: () => _navigateToLogin(context),
            onBackPressed: () => Navigator.maybePop(context),
          ),
        );

      case AppRoutes.completeProfile:
        final completeProfileArgs = settings.arguments;
        final fromSignUp =
            completeProfileArgs is CompleteProfileArgs &&
            completeProfileArgs.fromSignUp;
        return MaterialPageRoute(
          settings: settings,
          builder: (context) => CompleteProfileScreen(fromSignUp: fromSignUp),
        );

      case AppRoutes.forgotPassword:
        final forgotPasswordArgs = settings.arguments;
        final recoveryMode =
            forgotPasswordArgs is ForgotPasswordScreenArgs &&
            forgotPasswordArgs.recoveryMode;
        return MaterialPageRoute(
          settings: settings,
          builder: (context) => ForgotPasswordScreen(
            recoveryMode: recoveryMode,
            onBackPressed: () => Navigator.maybePop(context),
          ),
        );

      case AppRoutes.resetPassword:
        // Dedicated Web recovery route: initial route arguments are not
        // available from a browser refresh, so recovery mode is implicit.
        return MaterialPageRoute(
          settings: settings,
          builder: (context) => ForgotPasswordScreen(
            recoveryMode: true,
            onBackPressed: () => Navigator.maybePop(context),
          ),
        );

      case AppRoutes.mainNav:
        return MaterialPageRoute(
          settings: settings,
          builder: (context) => const MainNavigationScreen(),
        );

      case AppRoutes.profile:
        return MaterialPageRoute(
          settings: settings,
          builder: (context) => const MainNavigationScreen(initialIndex: 3),
        );

      case AppRoutes.editProfile:
        return MaterialPageRoute(
          settings: settings,
          builder: (context) => EditProfileScreen(
            onBackPressed: () => Navigator.maybePop(context),
          ),
        );

      case AppRoutes.contactUs:
        return MaterialPageRoute(
          settings: settings,
          builder: (context) =>
              ContactUsScreen(onBackPressed: () => Navigator.maybePop(context)),
        );

      case AppRoutes.chooseFlowers:
        return MaterialPageRoute(
          settings: settings,
          builder: (context) => ChooseFlowersScreen(
            onBackPressed: () => Navigator.maybePop(context),
            highlightId: highlightIdFromArguments(settings.arguments),
          ),
        );

      case AppRoutes.myCard:
        return MaterialPageRoute(
          settings: settings,
          builder: (context) => MyBankCartScreen(
            onBackPressed: () => Navigator.maybePop(context),
          ),
        );

      case AppRoutes.chooseBouquets:
        return MaterialPageRoute(
          settings: settings,
          builder: (context) => ChooseBouquetScreen(
            onBackPressed: () => Navigator.maybePop(context),
            highlightId: highlightIdFromArguments(settings.arguments),
          ),
        );

      case AppRoutes.cart:
        return MaterialPageRoute(
          settings: settings,
          builder: (context) =>
              CartScreen(onBackPressed: () => Navigator.maybePop(context)),
        );

      case AppRoutes.favorites:
        return MaterialPageRoute(
          settings: settings,
          builder: (context) =>
              FavoritesScreen(onBackPressed: () => Navigator.maybePop(context)),
        );

      case AppRoutes.addMessage:
        return MaterialPageRoute(
          settings: settings,
          builder: (context) => AddMessageScreen(
            onBackPressed: () => Navigator.maybePop(context),
            cartItemId: settings.arguments is String
                ? settings.arguments as String
                : null,
          ),
        );

      case AppRoutes.deliveryDetails:
        return MaterialPageRoute(
          settings: settings,
          builder: (context) => DeliveryDetailsScreen(
            onBackPressed: () => Navigator.maybePop(context),
          ),
        );

      case AppRoutes.orderSummary:
        return MaterialPageRoute(
          settings: settings,
          builder: (context) => OrderSummaryScreen(
            onBackPressed: () => Navigator.maybePop(context),
          ),
        );

      case AppRoutes.orderHistory:
        return MaterialPageRoute(
          settings: settings,
          builder: (context) => OrderHistoryScreen(
            onBackPressed: () => Navigator.maybePop(context),
          ),
        );

      case AppRoutes.orderDetails:
        final orderArgs = settings.arguments;
        if (orderArgs is CustomerOrder) {
          return MaterialPageRoute(
            settings: settings,
            builder: (_) => OrderDetailsScreen(order: orderArgs),
          );
        }
        return MaterialPageRoute(
          settings: settings,
          builder: (context) => OrderHistoryScreen(
            onBackPressed: () => Navigator.maybePop(context),
          ),
        );

      case AppRoutes.inspiration:
        return MaterialPageRoute(
          settings: settings,
          builder: (context) => InspirationScreen(
            onBackPressed: () => Navigator.maybePop(context),
          ),
        );

      case AppRoutes.viewBouquet:
        final args = settings.arguments;
        return MaterialPageRoute(
          settings: settings,
          builder: (context) => ViewBouquetScreen(
            onBackPressed: () => Navigator.maybePop(context),
            bouquet: args is InspirationItem ? args : null,
          ),
        );

      case AppRoutes.myWallet:
        final walletArgs = settings.arguments;
        return MaterialPageRoute(
          settings: settings,
          builder: (context) => MyWalletScreen(
            onBackPressed: () => Navigator.maybePop(context),
            existingOrder: walletArgs is ExistingOrderPaymentArgs
                ? walletArgs
                : null,
          ),
        );

      case AppRoutes.payment:
        final paymentMethodArgs = settings.arguments;
        return MaterialPageRoute(
          settings: settings,
          builder: (context) => PaymentScreen(
            onBackPressed: () => Navigator.maybePop(context),
            existingOrder: paymentMethodArgs is ExistingOrderPaymentArgs
                ? paymentMethodArgs
                : null,
          ),
        );

      case AppRoutes.paymentPending:
        final paymentArgs = settings.arguments;
        if (paymentArgs is PaymentPendingArgs) {
          return MaterialPageRoute(
            settings: settings,
            builder: (_) => PaymentPendingScreen(args: paymentArgs),
          );
        }
        return MaterialPageRoute(
          settings: settings,
          builder: (context) =>
              PaymentScreen(onBackPressed: () => Navigator.maybePop(context)),
        );

      case AppRoutes.paymentResult:
        final orderId = _extractOrderId(settings, settingsUri);
        final attemptId = _extractAttemptId(settings, settingsUri);
        return MaterialPageRoute(
          settings: settings,
          builder: (_) => WebPaymentResultScreen(
            orderId: orderId,
            attemptId: attemptId,
          ),
        );

      case AppRoutes.paymentReturn:
        return MaterialPageRoute(
          settings: settings,
          builder: (_) => const WebPaymentReturnScreen(),
        );

      case AppRoutes.confirm:
        String? orderCode;
        if (settings.arguments is String) {
          orderCode = settings.arguments as String;
        } else if (settings.arguments is Map) {
          final map = settings.arguments as Map;
          orderCode = (map['orderCode'] ?? map['order_code'])?.toString();
        }
        orderCode ??= settingsUri.queryParameters['order_code'] ??
            settingsUri.queryParameters['orderCode'];

        return MaterialPageRoute(
          settings: settings,
          builder: (_) => ConfirmScreen(orderCode: orderCode),
        );

      case AppRoutes.privacyPolicy:
        return MaterialPageRoute(
          settings: settings,
          builder: (context) => PrivacyPolicyScreen(
            onBackPressed: () => Navigator.maybePop(context),
          ),
        );

      case AppRoutes.termsConditions:
        return MaterialPageRoute(
          settings: settings,
          builder: (context) => TermsConditionsScreen(
            onBackPressed: () => Navigator.maybePop(context),
          ),
        );

      case AppRoutes.aboutApp:
        return MaterialPageRoute(
          settings: settings,
          builder: (context) =>
              AboutScreen(onBackPressed: () => Navigator.maybePop(context)),
        );

      default:
        return MaterialPageRoute(
          settings: settings,
          builder: (context) => const MainNavigationScreen(initialIndex: 0),
        );
    }
  }

  static String? _extractOrderId(RouteSettings settings, Uri uri) {
    final args = settings.arguments;
    if (args is String && args.isNotEmpty) return args;
    if (args is PaymentPendingArgs) return args.orderId;
    if (args is Map) {
      final id = args['order_id'] ??
          args['orderCode'] ??
          args['order'] ??
          args['id'];
      if (id is String && id.isNotEmpty) return id;
    }
    final qId = uri.queryParameters['order_id'] ??
        uri.queryParameters['orderCode'] ??
        uri.queryParameters['order'] ??
        uri.queryParameters['id'];
    if (qId != null && qId.isNotEmpty) return qId;

    if (uri.fragment.isNotEmpty) {
      final fragUri = Uri.tryParse(uri.fragment);
      if (fragUri != null) {
        final fId = fragUri.queryParameters['order_id'] ??
            fragUri.queryParameters['orderCode'] ??
            fragUri.queryParameters['order'] ??
            fragUri.queryParameters['id'];
        if (fId != null && fId.isNotEmpty) return fId;
      }
    }
    return null;
  }

  static String? _extractAttemptId(RouteSettings settings, Uri uri) {
    final args = settings.arguments;
    if (args is Map) {
      final id = args['merchant_order_id'] ??
          args['merchantOrderId'] ??
          args['orderReference'];
      if (id is String && id.isNotEmpty) return id;
    }
    final qId = uri.queryParameters['merchant_order_id'] ??
        uri.queryParameters['merchantOrderId'] ??
        uri.queryParameters['orderReference'];
    if (qId != null && qId.isNotEmpty) return qId;

    if (uri.fragment.isNotEmpty) {
      final fragUri = Uri.tryParse(uri.fragment);
      if (fragUri != null) {
        final fId = fragUri.queryParameters['merchant_order_id'] ??
            fragUri.queryParameters['merchantOrderId'] ??
            fragUri.queryParameters['orderReference'];
        if (fId != null && fId.isNotEmpty) return fId;
      }
    }
    return null;
  }

  static void _navigateToSignUp(BuildContext context) {
    Navigator.pushNamed(context, AppRoutes.signup);
  }

  static void _navigateToLogin(BuildContext context) {
    Navigator.pushNamedAndRemoveUntil(
      context,
      AppRoutes.login,
      (route) => false,
    );
  }

  static void _navigateToForgotPassword(BuildContext context) {
    Navigator.pushNamed(context, AppRoutes.forgotPassword);
  }
}
