import 'package:ORCHID/core/app_keys.dart';
import 'package:ORCHID/features/checkout/cubit/checkout_cubit.dart';
import 'package:ORCHID/features/my_wallet/view/screens/my_wallet_screen.dart';
import 'package:ORCHID/features/my_wallet/view/widgets/wallet_provider_dropdown.dart';
import 'package:ORCHID/features/my_wallet/view/widgets/web/web_wallet_widgets.dart';
import 'package:flutter/material.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/test_harness.dart';

/// Verifies the responsive Paymob mobile-wallet checkout page. Desktop uses
/// the desktop shell at >= 768px; both layouts collect a real wallet phone
/// number and provider rather than presenting a local stored-balance card.
void main() {
  setUp(() async {
    await TestHarness.boot();
  });

  tearDown(TestHarness.tearDown);

  Future<void> pumpAt(WidgetTester tester, Size size, Widget child) async {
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
          scaffoldMessengerKey: scaffoldMessengerKey,
          theme: ThemeData(fontFamily: 'Inria Serif'),
          home: child,
        ),
        child: child,
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
  }

  Future<void> pickProvider(WidgetTester tester, String name) async {
    await tester.tap(find.byType(WalletProviderDropdown));
    await tester.pumpAndSettle();
    await tester.tap(find.text(name).last);
    await tester.pumpAndSettle();
  }

  Future<void> enterWalletPhone(WidgetTester tester, String phone) async {
    final phoneField = find.byType(TextField);
    expect(phoneField, findsOneWidget);
    await tester.enterText(phoneField, phone);
    await tester.pumpAndSettle();
  }

  const breakpoints = <String, Size>{
    'mobile': Size(375, 812),
    'tablet': Size(768, 900),
    'laptop': Size(1024, 768),
    'wide': Size(1280, 800),
    'desktop': Size(1440, 900),
    'fullHd': Size(1920, 1080),
    'short': Size(1024, 520),
  };

  for (final entry in breakpoints.entries) {
    testWidgets('My wallet renders without overflow (${entry.key})', (
      tester,
    ) async {
      await pumpAt(tester, entry.value, const MyWalletScreen());
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('desktop renders the Paymob wallet phone and provider form', (
    tester,
  ) async {
    await pumpAt(tester, const Size(1440, 900), const MyWalletScreen());

    expect(find.byType(WebWalletHeader), findsOneWidget);
    expect(find.byType(WalletProviderDropdown), findsOneWidget);
    expect(find.byType(WebWalletCard), findsNothing);
    expect(find.byType(WebWalletProviderDropdown), findsNothing);
    expect(find.text('my wallet'), findsOneWidget);
    expect(find.text('Amount to pay'), findsOneWidget);
    expect(find.text('Wallet Phone Number'), findsOneWidget);
    expect(find.text('Wallet Provider'), findsOneWidget);
    expect(find.text('PAY WITH WALLET'), findsOneWidget);
    expect(
      find.textContaining('Make sure you have access to the registered wallet SIM'),
      findsOneWidget,
    );
    expect(find.text('AVAILABLE BALANCE'), findsNothing);
    expect(find.text('WALLET OWNER'), findsNothing);
    expect(find.text('WALLET ID'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('amount is read-only and reflects the checkout total', (
    tester,
  ) async {
    await pumpAt(tester, const Size(1440, 900), const MyWalletScreen());

    expect(
      find.text('EGP ${CheckoutCubit.instance.totalPrice.toStringAsFixed(2)}'),
      findsOneWidget,
    );
    // The single editable field is the wallet phone; the amount is display-only.
    expect(find.byType(TextField), findsOneWidget);
    expect(find.text('PAY WITH WALLET'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('mobile-width layout keeps the Paymob wallet controls', (
    tester,
  ) async {
    await pumpAt(tester, const Size(375, 812), const MyWalletScreen());

    expect(find.byType(WebWalletHeader), findsNothing);
    expect(find.byType(WebWalletCard), findsNothing);
    expect(find.byType(WalletProviderDropdown), findsOneWidget);
    expect(find.text('mobile wallet'), findsOneWidget);
    expect(find.text('Wallet Phone Number'), findsOneWidget);
    expect(find.text('PAY WITH WALLET'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('wallet phone validation blocks a checkout attempt', (
    tester,
  ) async {
    await pumpAt(tester, const Size(1440, 900), const MyWalletScreen());

    await tester.tap(find.text('PAY WITH WALLET'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('Enter a valid 11-digit Egyptian number'), findsOneWidget);
    expect(
      find.text(
        'Please enter a valid Egyptian mobile number (e.g. 010 1234 5678).',
      ),
      findsOneWidget,
    );
    expect(find.byType(Dialog), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('provider is suggested from the phone and manual choice wins', (
    tester,
  ) async {
    await pumpAt(tester, const Size(1440, 900), const MyWalletScreen());

    await enterWalletPhone(tester, '010 1234 5678');
    expect(find.text('Vodafone Cash'), findsOneWidget);

    await pickProvider(tester, 'Orange Cash');
    expect(find.text('Orange Cash'), findsOneWidget);

    await enterWalletPhone(tester, '010 5555 5555');
    expect(find.text('Orange Cash'), findsOneWidget);
    expect(find.text('Vodafone Cash'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('valid wallet details open the Paymob confirmation dialog', (
    tester,
  ) async {
    await pumpAt(tester, const Size(1440, 900), const MyWalletScreen());

    await enterWalletPhone(tester, '+201012345678');
    expect(find.text('Vodafone Cash'), findsOneWidget);

    await tester.tap(find.text('PAY WITH WALLET'));
    await tester.pumpAndSettle();

    expect(find.byType(Dialog), findsOneWidget);
    expect(find.text('Confirm Vodafone Cash Payment'), findsOneWidget);
    expect(
      find.text('EGP ${CheckoutCubit.instance.totalPrice.toStringAsFixed(2)}'),
      findsNWidgets(2),
    );
    expect(find.text('from 010 1234 5678'), findsOneWidget);
    expect(
      find.textContaining('complete your wallet payment'),
      findsOneWidget,
    );
    expect(find.text('CONFIRM'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('confirmation enters the shared checkout flow', (tester) async {
    await pumpAt(tester, const Size(1440, 900), const MyWalletScreen());
    await enterWalletPhone(tester, '01012345678');

    await tester.tap(find.text('PAY WITH WALLET'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('CONFIRM'));
    await tester.pump();
    await tester.pumpAndSettle();

    // The test harness has no authenticated user, so the shared checkout
    // entry point rejects the order before any network call. The wallet-phone
    // handoff contract itself is covered by PaymentPendingArgs tests.
    expect(find.byType(Dialog), findsNothing);
    expect(find.text('Please sign in to place an order'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
