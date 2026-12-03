import 'dart:async';

import 'package:flutter/material.dart';

import '../../../../core/constants/app_colors.dart';
import '../../../../core/constants/app_fonts.dart';
import '../../../../core/router/app_routes.dart';
import '../../../../shared/widgets/custom_button.dart';
import '../../../../shared/widgets/custom_text.dart';
import '../../../auth/view/widgets/web/auth_brand_header.dart';
import '../../data/web_tab_close.dart';

/// Dedicated post-checkout return page for external provider redirects
/// (Paymob Card and Kashier Wallet).
///
/// Presentation-only: never trusts redirect query parameters as payment proof,
/// never modifies orders, and never redirects to `#/main-nav`.
class WebPaymentReturnScreen extends StatefulWidget {
  const WebPaymentReturnScreen({super.key});

  @override
  State<WebPaymentReturnScreen> createState() => _WebPaymentReturnScreenState();
}

class _WebPaymentReturnScreenState extends State<WebPaymentReturnScreen> {
  static const int _initialCountdownSeconds = 5;

  Timer? _countdownTimer;
  int _secondsRemaining = _initialCountdownSeconds;
  bool _closeAttempted = false;
  bool _closeBlocked = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      stripReturnQueryParameters(AppRoutes.paymentReturn);
    });
    _startCountdown();
  }

  @override
  void dispose() {
    _countdownTimer?.cancel();
    super.dispose();
  }

  void _startCountdown() {
    _countdownTimer?.cancel();
    _countdownTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted) {
        timer.cancel();
        return;
      }
      if (_secondsRemaining <= 1) {
        timer.cancel();
        setState(() => _secondsRemaining = 0);
        _attemptCloseTab();
        return;
      }
      setState(() => _secondsRemaining -= 1);
    });
  }

  void _attemptCloseTab() {
    _countdownTimer?.cancel();
    final closed = closeCurrentBrowserTab();
    if (!mounted) return;
    setState(() {
      _secondsRemaining = 0;
      _closeAttempted = true;
      _closeBlocked = !closed;
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 28),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 460),
              child: Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(
                  horizontal: 28,
                  vertical: 34,
                ),
                decoration: BoxDecoration(
                  color: AppColors.white,
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(
                    color: AppColors.incrementButton,
                    width: 1,
                  ),
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    const AuthBrandHeader(),
                    const SizedBox(height: 28),
                    const CustomText(
                      text: 'Payment submitted',
                      fontFamily: AppFonts.goudyOldStyle,
                      fontSize: 26,
                      fontWeight: FontWeight.w700,
                      textColor: AppColors.black,
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 14),
                    const CustomText(
                      text: 'Your payment process has finished.',
                      fontFamily: AppFonts.inriaSerif,
                      fontSize: 15,
                      height: 1.5,
                      textColor: AppColors.textPrimary,
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 10),
                    const CustomText(
                      text:
                          'You can close this tab and return to Orchid. Your order status will be updated automatically.',
                      fontFamily: AppFonts.inriaSerif,
                      fontSize: 15,
                      height: 1.5,
                      textColor: AppColors.textPrimary,
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 16),
                    CustomText(
                      text: _closeBlocked
                          ? 'Your browser blocked automatic closing. Please close this tab manually.'
                          : _closeAttempted
                              ? 'Closing tab...'
                              : 'This tab will close in $_secondsRemaining seconds...',
                      fontFamily: AppFonts.inriaSerif,
                      fontSize: 14,
                      height: 1.4,
                      textColor: AppColors.textSecondary,
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 24),
                    CustomButton(
                      label: 'Close Tab',
                      fontFamily: AppFonts.goudyOldStyle,
                      fontSize: 16,
                      fontWeight: FontWeight.bold,
                      textColor: AppColors.black,
                      backgroundColor: AppColors.textFieldPink,
                      height: 48,
                      borderRadius: BorderRadius.circular(14),
                      boxShadow: const [],
                      onPressed: _attemptCloseTab,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
