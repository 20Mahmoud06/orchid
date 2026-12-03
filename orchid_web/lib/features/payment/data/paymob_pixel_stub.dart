import 'package:flutter/material.dart';

import 'paymob_pixel_types.dart';

/// Non-web placeholder for Paymob Pixel.
///
/// The web app is the only target for the embedded card form. If this widget is
/// ever built on another platform, it reports a safe failure so the caller can
/// fall back to the backend-provided hosted checkout.
class PaymobPixelView extends StatefulWidget {
  const PaymobPixelView({
    super.key,
    required this.publicKey,
    required this.clientSecret,
    required this.onReady,
    required this.onCardValidationChanged,
    required this.onPaymentComplete,
    required this.onInitializationFailed,
  });

  final String publicKey;
  final String clientSecret;
  final PaymobPixelReadyCallback onReady;
  final PaymobPixelValidationCallback onCardValidationChanged;
  final PaymobPixelPaymentCompleteCallback onPaymentComplete;
  final PaymobPixelFailureCallback onInitializationFailed;

  @override
  State<PaymobPixelView> createState() => _PaymobPixelViewState();
}

class _PaymobPixelViewState extends State<PaymobPixelView> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      widget.onInitializationFailed(
        'Embedded card payment is only available on the web.',
      );
    });
  }

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}

/// Pixel only exists in the browser.
bool payWithPaymobPixel() => false;
