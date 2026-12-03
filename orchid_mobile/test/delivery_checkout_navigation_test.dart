import 'package:ORCHID/core/router/app_router.dart';
import 'package:ORCHID/features/cart/cubit/cart_cubit.dart';
import 'package:ORCHID/features/cart/models/cart_item.dart';
import 'package:ORCHID/features/checkout/cubit/checkout_cubit.dart';
import 'package:ORCHID/features/checkout/cubit/checkout_state.dart';
import 'package:ORCHID/features/delivery/view/screens/delivery_details_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/test_harness.dart';

const _productId = '11111111-1111-4111-8111-111111111111';

Widget _app(GlobalKey<NavigatorState> navigatorKey) => ScreenUtilInit(
  designSize: const Size(375, 812),
  builder: (context, _) => MaterialApp(
    navigatorKey: navigatorKey,
    home: const DeliveryDetailsScreen(),
    onGenerateRoute: AppRouter.generateRoute,
  ),
);

Future<void> _pumpRoute(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    await TestHarness.boot();
    CartCubit.instance.clearCart();
    CartCubit.instance.addItems(const [
      CartItem(id: _productId, name: 'Rose', price: 45, imagePath: ''),
    ]);
    CheckoutCubit.instance.beginCheckout(CheckoutSource.cart);
  });

  tearDown(() {
    CartCubit.instance.clearCart();
    CheckoutCubit.instance.beginCheckout(CheckoutSource.bouquet);
    TestHarness.tearDown();
  });

  testWidgets(
    'Delivery Continue reaches Order Summary and Payment without a CheckoutCubit provider',
    (tester) async {
      TestHarness.useDesignSize(tester);
      final navigatorKey = GlobalKey<NavigatorState>();
      await tester.pumpWidget(_app(navigatorKey));
      await tester.pump();

      final fields = find.byType(TextField);
      expect(fields, findsNWidgets(5));
      await tester.enterText(fields.at(0), 'Nour');
      await tester.enterText(fields.at(1), '01012345678');
      await tester.enterText(fields.at(3), 'Cairo');
      await tester.enterText(fields.at(4), 'Ring the bell');
      await tester.ensureVisible(find.text('continue'));
      await tester.tap(find.text('continue'));
      await _pumpRoute(tester);

      expect(find.text('Order Summary'), findsOneWidget);
      // The Delivery route remains beneath Order Summary in the Navigator, so
      // the note appears in both the form and the summary while that route is
      // retained for Back navigation.
      expect(find.text('Ring the bell'), findsNWidgets(2));
      expect(CheckoutCubit.instance.state.fullName, 'Nour');
      expect(CheckoutCubit.instance.state.location, 'Cairo');
      expect(CheckoutCubit.instance.state.notes, 'Ring the bell');
      expect(tester.takeException(), isNull);

      await tester.ensureVisible(find.text('CONFIRM ORDER'));
      await tester.tap(find.text('CONFIRM ORDER'));
      await _pumpRoute(tester);

      expect(find.text('cash'), findsOneWidget);
      expect(find.text('credit \\ debit card'), findsOneWidget);
      expect(find.text('wallet'), findsOneWidget);
      expect(CheckoutCubit.instance.state.notes, 'Ring the bell');
      expect(tester.takeException(), isNull);

      await tester.tap(find.text('credit \\ debit card'));
      await tester.pump();
      expect(CheckoutCubit.instance.state.paymentMethod, 'card');
      expect(tester.takeException(), isNull);

      navigatorKey.currentState!.pop();
      await _pumpRoute(tester);
      expect(find.text('CONFIRM ORDER'), findsOneWidget);
      expect(CheckoutCubit.instance.state.notes, 'Ring the bell');
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
