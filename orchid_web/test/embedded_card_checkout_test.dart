import 'package:ORCHID/core/constants/app_colors.dart';
import 'package:ORCHID/features/payment/models/paymob_payment.dart';
import 'package:ORCHID/features/payment/view/widgets/payment_pending/embedded_card_checkout.dart';
import 'package:flutter/material.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/test_harness.dart';

const _checkout = PaymentCheckout(
  attemptId: 'attempt-1',
  orderId: 'order-1',
  checkoutUrl:
      'https://accept.paymob.com/unifiedcheckout/'
      '?publicKey=pk_dummy&clientSecret=csk_dummy',
  amountCents: 12500,
  currency: 'EGP',
  reused: false,
);

void main() {
  setUp(() async {
    await TestHarness.loadFonts();
  });

  tearDown(TestHarness.tearDown);

  Future<void> pumpPanel(
    WidgetTester tester, {
    required Size size,
    bool ready = true,
    bool cardValid = true,
    bool submitting = false,
    bool timedOut = false,
    String? message,
    VoidCallback? onPay,
    VoidCallback? onUseHostedCheckout,
  }) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = size;
    addTearDown(() {
      tester.view.resetDevicePixelRatio();
      tester.view.resetPhysicalSize();
    });

    await tester.pumpWidget(
      ScreenUtilInit(
        designSize: const Size(375, 812),
        minTextAdapt: true,
        splitScreenMode: true,
        builder: (context, child) => MaterialApp(
          theme: ThemeData(fontFamily: 'Inria Serif'),
          home: Scaffold(
            backgroundColor: AppColors.background,
            body: SingleChildScrollView(
              padding: EdgeInsets.all(size.width >= 768 ? 40 : 20),
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 820),
                  child: child,
                ),
              ),
            ),
          ),
        ),
        child: EmbeddedCardCheckout(
          checkout: _checkout,
          orderCode: '#ORD-1',
          wide: size.width >= 768,
          secureForm: const SizedBox(
            key: Key('fake-secure-form'),
            width: double.infinity,
            height: double.infinity,
          ),
          ready: ready,
          cardValid: cardValid,
          submitting: submitting,
          timedOut: timedOut,
          message: message,
          onPay: onPay ?? () {},
          onUseHostedCheckout: onUseHostedCheckout ?? () {},
        ),
      ),
    );
    await tester.pump();
  }

  testWidgets('renders the Orchid frame without local card inputs', (
    tester,
  ) async {
    await pumpPanel(tester, size: const Size(1280, 900));

    expect(find.text('Secure card payment'), findsOneWidget);
    expect(find.text('#ORD-1'), findsOneWidget);
    expect(find.textContaining('EGP 125.00'), findsWidgets);
    expect(find.byKey(const Key('paymob-card-preview')), findsOneWidget);
    expect(find.byKey(const Key('paymob-secure-form-slot')), findsOneWidget);
    expect(find.byKey(const Key('fake-secure-form')), findsOneWidget);
    expect(find.byType(TextField), findsNothing);
    expect(find.text('••••  ••••  ••••  ••••'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('uses a side-by-side layout on desktop and stacks on narrow', (
    tester,
  ) async {
    await pumpPanel(tester, size: const Size(1280, 900));
    final desktopPreview = tester.getTopLeft(
      find.byKey(const Key('paymob-card-preview')),
    );
    final desktopForm = tester.getTopLeft(
      find.byKey(const Key('paymob-secure-form-slot')),
    );
    expect(desktopForm.dx, greaterThan(desktopPreview.dx));
    expect(desktopForm.dy, greaterThanOrEqualTo(desktopPreview.dy));
    expect(desktopForm.dy - desktopPreview.dy, lessThan(80));

    await pumpPanel(tester, size: const Size(375, 812));
    final mobilePreview = tester.getTopLeft(
      find.byKey(const Key('paymob-card-preview')),
    );
    final mobileForm = tester.getTopLeft(
      find.byKey(const Key('paymob-secure-form-slot')),
    );
    expect(mobileForm.dy, greaterThan(mobilePreview.dy));
    expect(tester.takeException(), isNull);
  });

  testWidgets('keeps pay disabled until Pixel reports a valid card', (
    tester,
  ) async {
    var payCalls = 0;
    void onPay() => payCalls += 1;

    await pumpPanel(
      tester,
      size: const Size(1280, 900),
      cardValid: false,
      onPay: onPay,
    );
    await tester.tap(find.textContaining('PAY EGP 125.00'));
    await tester.pump();
    expect(payCalls, 0);

    await pumpPanel(
      tester,
      size: const Size(1280, 900),
      cardValid: true,
      onPay: onPay,
    );
    await tester.tap(find.textContaining('PAY EGP 125.00'));
    await tester.pump();
    expect(payCalls, 1);
  });

  testWidgets('processing state disables pay and hides the hosted fallback', (
    tester,
  ) async {
    var payCalls = 0;
    var hostedCalls = 0;
    void onPay() => payCalls += 1;
    void onHosted() => hostedCalls += 1;

    await pumpPanel(
      tester,
      size: const Size(1280, 900),
      submitting: true,
      onPay: onPay,
      onUseHostedCheckout: onHosted,
    );

    expect(find.text('PROCESSING PAYMENT...'), findsOneWidget);
    expect(find.textContaining('Processing payment'), findsOneWidget);
    expect(find.text("Use Paymob's secure page instead"), findsNothing);
    await tester.tap(find.text('PROCESSING PAYMENT...'));
    await tester.pump();
    expect(payCalls, 0);
    expect(hostedCalls, 0);
  });

  testWidgets('offers the hosted Paymob page before payment starts', (
    tester,
  ) async {
    var hostedCalls = 0;
    void onHosted() => hostedCalls += 1;

    await pumpPanel(
      tester,
      size: const Size(375, 812),
      onUseHostedCheckout: onHosted,
    );

    final hostedLink = find.text("Use Paymob's secure page instead");
    await tester.ensureVisible(hostedLink);
    await tester.pumpAndSettle();
    await tester.tap(hostedLink);
    await tester.pump();
    expect(hostedCalls, 1);
  });

  testWidgets('shows a timeout message without removing the secure form', (
    tester,
  ) async {
    await pumpPanel(
      tester,
      size: const Size(375, 812),
      timedOut: true,
      submitting: true,
    );

    expect(
      find.textContaining("Still waiting for Paymob's confirmation"),
      findsOneWidget,
    );
    expect(find.byKey(const Key('fake-secure-form')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
