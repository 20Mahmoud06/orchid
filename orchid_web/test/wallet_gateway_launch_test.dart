import 'package:flutter/material.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ORCHID/features/payment/cubit/paymob_payment_cubit.dart';
import 'package:ORCHID/features/payment/data/kashier_payment_repository.dart';
import 'package:ORCHID/features/payment/data/paymob_checkout_launcher.dart';
import 'package:ORCHID/features/payment/data/wallet_payment_tab.dart';
import 'package:ORCHID/features/payment/data/paymob_payment_repository.dart';
import 'package:ORCHID/features/payment/models/paymob_payment.dart';
import 'package:ORCHID/features/payment/view/screens/payment_pending_screen.dart';
import 'package:ORCHID/features/payment/view/widgets/payment_pending/payment_pending_args.dart';

import 'helpers/test_harness.dart';

const _walletUrl = 'https://test-checkout.kashier.io/pay?session=abc';
const _orderId = '00000000-0000-0000-0000-000000000001';

class _FakePaymobRepository extends PaymobPaymentRepository {
  _FakePaymobRepository(this.snapshot);

  PaymentSnapshot snapshot;
  int statusCalls = 0;

  @override
  Future<PaymentSnapshot> fetchStatus(String orderId) async {
    statusCalls += 1;
    return snapshot;
  }

  @override
  Future<PaymentCheckout> createCheckout(
    String orderId, {
    String? walletPhone,
  }) async {
    throw StateError('a wallet order must never create a Paymob intention');
  }
}

class _FakeKashierRepository extends KashierPaymentRepository {
  _FakeKashierRepository({this.checkoutUrl = _walletUrl});

  final String checkoutUrl;
  int createCalls = 0;
  bool fail = false;

  @override
  Future<PaymentCheckout> createCheckout(String orderId) async {
    createCalls += 1;
    if (fail) throw const PaymentException('session failed');
    return PaymentCheckout(
      attemptId: 'kashier-attempt-1',
      orderId: orderId,
      checkoutUrl: checkoutUrl,
      amountCents: 12000,
      currency: 'EGP',
      reused: createCalls > 1,
    );
  }
}

class _FakeWalletPaymentTab implements WalletPaymentTab {
  final navigatedUrls = <String>[];
  int closeCalls = 0;
  bool navigationSucceeds = true;

  @override
  bool navigateTo(String checkoutUrl) {
    navigatedUrls.add(checkoutUrl);
    return navigationSucceeds;
  }

  @override
  void close() => closeCalls++;
}

PaymentSnapshot _snapshot({
  String orderPaymentStatus = 'unpaid',
  String? attemptStatus,
  String? provider,
}) => PaymentSnapshot(
  orderStatus: 'PENDING',
  orderPaymentStatus: orderPaymentStatus,
  latestAttemptStatus: attemptStatus,
  latestAttemptProvider: provider,
  orderCode: 'ORD-100',
  amountCents: 12000,
  currency: 'EGP',
);

void main() {
  setUp(() async {
    await TestHarness.boot();
  });

  tearDown(() {
    paymobCheckoutLauncherOverride = null;
    walletPaymentTabOpenerOverride = null;
    hostedCheckoutNeedsUserGesture = false;
    TestHarness.tearDown();
  });

  Future<void> pumpScreen(
    WidgetTester tester, {
    required PaymobPaymentCubit cubit,
    required PaymentPendingArgs args,
  }) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(1280, 900);
    addTearDown(() {
      tester.view.resetDevicePixelRatio();
      tester.view.resetPhysicalSize();
    });

    await tester.pumpWidget(
      ScreenUtilInit(
        designSize: const Size(375, 812),
        minTextAdapt: true,
        splitScreenMode: true,
        builder: (context, child) => MaterialApp(home: child),
        child: PaymentPendingScreen(args: args, cubit: cubit),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
  }

  testWidgets(
    'a new wallet order prepares the session and waits for a tap instead of '
    'firing a blocked popup',
    (tester) async {
      hostedCheckoutNeedsUserGesture = true;
      final launched = <String>[];
      paymobCheckoutLauncherOverride = (url) async {
        launched.add(url);
        return true;
      };

      final paymob = _FakePaymobRepository(_snapshot());
      final kashier = _FakeKashierRepository();
      final cubit = PaymobPaymentCubit(
        repository: paymob,
        kashierRepository: kashier,
      );
      addTearDown(cubit.close);

      await pumpScreen(
        tester,
        cubit: cubit,
        args: const PaymentPendingArgs(
          orderId: _orderId,
          orderCode: 'ORD-100',
          paymentMethod: 'wallet',
          autoStart: true,
        ),
      );

      // The Kashier session is created exactly once, but the browser is not
      // asked to open it from an async callback.
      expect(kashier.createCalls, 1);
      expect(launched, isEmpty);
      expect(find.text('Wallet payment ready'), findsOneWidget);
      expect(find.text('OPEN WALLET PAGE'), findsOneWidget);

      await tester.tap(find.text('OPEN WALLET PAGE'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      // The tap is the user gesture the browser needs.
      expect(launched, [_walletUrl]);
      expect(find.text('OPEN WALLET PAGE'), findsNothing);
    },
  );

  testWidgets(
    'a prepared synchronous Wallet tab is reused for the trusted session URL',
    (tester) async {
      hostedCheckoutNeedsUserGesture = true;
      final tab = _FakeWalletPaymentTab();
      final launches = <String>[];
      paymobCheckoutLauncherOverride = (url) async {
        launches.add(url);
        return true;
      };

      final cubit = PaymobPaymentCubit(
        repository: _FakePaymobRepository(_snapshot()),
        kashierRepository: _FakeKashierRepository(),
      );
      addTearDown(cubit.close);

      await pumpScreen(
        tester,
        cubit: cubit,
        args: PaymentPendingArgs(
          orderId: _orderId,
          orderCode: 'ORD-100',
          paymentMethod: 'wallet',
          autoStart: true,
          walletPaymentTab: tab,
        ),
      );

      expect(tab.navigatedUrls, [_walletUrl]);
      expect(tab.closeCalls, 0);
      expect(launches, isEmpty, reason: 'must reuse the one opened tab');
      expect(find.text('OPEN WALLET PAGE'), findsNothing);
    },
  );

  testWidgets('invalid or absent Kashier URL never navigates the tab', (
    tester,
  ) async {
    hostedCheckoutNeedsUserGesture = true;
    final tab = _FakeWalletPaymentTab();
    final paymob = _FakePaymobRepository(_snapshot());
    final kashier = _FakeKashierRepository(checkoutUrl: '');
    final cubit = PaymobPaymentCubit(
      repository: paymob,
      kashierRepository: kashier,
    );
    addTearDown(cubit.close);

    await pumpScreen(
      tester,
      cubit: cubit,
      args: PaymentPendingArgs(
        orderId: _orderId,
        orderCode: 'ORD-100',
        paymentMethod: 'wallet',
        autoStart: true,
        walletPaymentTab: tab,
      ),
    );

    expect(tab.navigatedUrls, isEmpty);
    expect(tab.closeCalls, 1);
    expect(find.text('OPEN WALLET PAGE'), findsOneWidget);
  });

  testWidgets('Kashier session failure closes the unused Wallet tab', (
    tester,
  ) async {
    hostedCheckoutNeedsUserGesture = true;
    final tab = _FakeWalletPaymentTab();
    final kashier = _FakeKashierRepository()..fail = true;
    final cubit = PaymobPaymentCubit(
      repository: _FakePaymobRepository(_snapshot()),
      kashierRepository: kashier,
    );
    addTearDown(cubit.close);

    await pumpScreen(
      tester,
      cubit: cubit,
      args: PaymentPendingArgs(
        orderId: _orderId,
        orderCode: 'ORD-100',
        paymentMethod: 'wallet',
        autoStart: true,
        walletPaymentTab: tab,
      ),
    );

    expect(tab.navigatedUrls, isEmpty);
    expect(tab.closeCalls, 1);
  });

  testWidgets(
    'resuming an order whose Kashier session is still open asks the backend '
    'for it instead of polling forever',
    (tester) async {
      hostedCheckoutNeedsUserGesture = true;
      final launched = <String>[];
      paymobCheckoutLauncherOverride = (url) async {
        launched.add(url);
        return true;
      };

      final paymob = _FakePaymobRepository(
        _snapshot(
          orderPaymentStatus: 'pending',
          attemptStatus: 'pending',
          provider: 'kashier',
        ),
      );
      final kashier = _FakeKashierRepository();
      final cubit = PaymobPaymentCubit(
        repository: paymob,
        kashierRepository: kashier,
      );
      addTearDown(cubit.close);

      await pumpScreen(
        tester,
        cubit: cubit,
        args: const PaymentPendingArgs(
          orderId: _orderId,
          orderCode: 'ORD-100',
          paymentMethod: 'wallet',
        ),
      );

      expect(kashier.createCalls, 1);
      expect(launched, isEmpty);
      expect(find.text('OPEN WALLET PAGE'), findsOneWidget);
    },
  );

  testWidgets('native builds still open the wallet page automatically', (
    tester,
  ) async {
    hostedCheckoutNeedsUserGesture = false;
    final launched = <String>[];
    paymobCheckoutLauncherOverride = (url) async {
      launched.add(url);
      return true;
    };

    final paymob = _FakePaymobRepository(_snapshot());
    final kashier = _FakeKashierRepository();
    final cubit = PaymobPaymentCubit(
      repository: paymob,
      kashierRepository: kashier,
    );
    addTearDown(cubit.close);

    await pumpScreen(
      tester,
      cubit: cubit,
      args: const PaymentPendingArgs(
        orderId: _orderId,
        orderCode: 'ORD-100',
        paymentMethod: 'wallet',
        autoStart: true,
      ),
    );

    expect(kashier.createCalls, 1);
    expect(launched, [_walletUrl]);
    expect(find.text('OPEN WALLET PAGE'), findsNothing);
  });
}
