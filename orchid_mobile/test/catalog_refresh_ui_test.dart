import 'package:ORCHID/features/cart/cubit/cart_cubit.dart';
import 'package:ORCHID/features/cart/models/cart_item.dart';
import 'package:ORCHID/features/cart/view/screens/cart_screen.dart';
import 'package:ORCHID/features/catalog/cubit/catalog_cubit.dart';
import 'package:ORCHID/features/catalog/cubit/catalog_state.dart';
import 'package:ORCHID/features/checkout/cubit/checkout_cubit.dart';
import 'package:ORCHID/features/checkout/cubit/checkout_state.dart';
import 'package:ORCHID/features/choose_flowers/models/flower_item.dart';
import 'package:ORCHID/features/choose_flowers/view/screens/choose_flowers_screen.dart';
import 'package:ORCHID/features/order/view/screens/order_summary_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/test_harness.dart';

const _roseId = '22222222-2222-4222-8222-222222222222';

CatalogLoaded _catalog(int price) => CatalogLoaded(
  flowers: [
    FlowerItem(
      id: _roseId,
      name: 'Rose',
      price: price,
      category: 'roses',
      imagePath: '',
    ),
  ],
  bouquets: const [],
  popularFlowers: const [],
  popularBouquets: const [],
  flowerCategories: const ['All flowers', 'roses'],
  bouquetCategories: const ['All bouquets'],
);

List<Map<String, dynamic>> _rows(int price) => [
  {
    'id': _roseId,
    'name': 'Rose',
    'price': price,
    'type': 'flower',
    'image_path': '',
    'categories': {'name': 'roses'},
  },
];

List<Map<String, dynamic>> _mixedRows() => [
  ..._rows(55),
  {
    'id': '11111111-1111-4111-8111-111111111111',
    'name': 'Tulip',
    'price': 30,
    'type': 'flower',
    'image_path': '',
    'categories': {'name': 'tulips'},
  },
];

Widget _app(Widget child) => ScreenUtilInit(
  designSize: const Size(375, 812),
  builder: (context, _) => BlocProvider<CheckoutCubit>.value(
    value: CheckoutCubit.instance,
    child: MaterialApp(home: child),
  ),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    await TestHarness.boot();
    CartCubit.instance.clearCart();
    CartCubit.instance.addItems(const [
      CartItem(id: _roseId, name: 'Rose', price: 40, imagePath: ''),
    ]);
    CheckoutCubit.instance.beginCheckout(CheckoutSource.cart);
    CatalogCubit.instance.seed(_catalog(40));
  });

  tearDown(() {
    CatalogCubit.debugFetchProducts = null;
    CartCubit.instance.clearCart();
    CheckoutCubit.instance.beginCheckout(CheckoutSource.bouquet);
    TestHarness.tearDown();
  });

  test('initial catalog failure remains an initial failure', () async {
    final catalog = CatalogCubit();
    CatalogCubit.debugFetchProducts = () async => throw StateError('offline');
    await catalog.load();
    expect(catalog.state, isA<CatalogFailure>());
    expect(catalog.error, isA<StateError>());
    await catalog.close();
  });

  test(
    'forced refresh keeps old data on failure and replaces it on success',
    () async {
      final catalog = CatalogCubit();
      catalog.seed(_catalog(40));
      CatalogCubit.debugFetchProducts = () async => throw StateError('offline');
      await catalog.load(force: true);
      expect(catalog.state, isA<CatalogLoaded>());
      expect(catalog.flowers.single.price, 40);
      expect(catalog.error, isA<StateError>());
      expect((catalog.state as CatalogLoaded).isRefreshing, isFalse);

      CatalogCubit.debugFetchProducts = () async => _rows(55);
      await catalog.load(force: true);
      expect(catalog.flowers.single.price, 55);
      expect(catalog.error, isNull);
      await catalog.close();
    },
  );

  testWidgets('Cart observes catalog state and updates line and subtotal', (
    tester,
  ) async {
    TestHarness.useDesignSize(tester);
    await tester.pumpWidget(_app(const CartScreen()));
    expect(find.text('40 EGP'), findsNWidgets(2));

    CatalogCubit.debugFetchProducts = () async => _rows(55);
    await CatalogCubit.instance.load(force: true);
    await tester.pump();

    expect(find.text('55 EGP'), findsNWidgets(2));
    expect(find.text('40 EGP'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('custom bouquet total follows refreshed component prices', (
    tester,
  ) async {
    TestHarness.useDesignSize(tester);
    CartCubit.instance.clearCart();
    CartCubit.instance.addItems(const [
      CartItem(
        id: 'custom-rose',
        name: 'Custom Bouquet',
        price: 10,
        imagePath: '',
        components: [
          CartItemComponent(
            name: 'Rose',
            quantity: 2,
            unitPrice: 5,
            productId: _roseId,
          ),
        ],
      ),
    ]);
    await tester.pumpWidget(_app(const CartScreen()));
    expect(find.text('80 EGP'), findsNWidgets(2));
    CatalogCubit.debugFetchProducts = () async => _rows(55);
    await CatalogCubit.instance.load(force: true);
    await tester.pump();
    expect(find.text('110 EGP'), findsNWidgets(2));
    expect(find.text('10 EGP'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'incomplete custom bouquet hides snapshot total, blocks checkout, then recovers',
    (tester) async {
      TestHarness.useDesignSize(tester);
      CartCubit.instance.clearCart();
      CartCubit.instance.addItems(const [
        CartItem(
          id: 'custom-mixed',
          name: 'Custom Bouquet',
          price: 20,
          imagePath: '',
          components: [
            CartItemComponent(
              name: 'Rose',
              quantity: 1,
              unitPrice: 10,
              productId: _roseId,
            ),
            CartItemComponent(
              name: 'Tulip',
              quantity: 1,
              unitPrice: 10,
              productId: '11111111-1111-4111-8111-111111111111',
            ),
          ],
        ),
      ]);
      var confirmations = 0;
      await tester.pumpWidget(
        _app(CartScreen(onConfirmOrder: () => confirmations++)),
      );

      expect(find.text('Price unavailable'), findsOneWidget);
      expect(find.text('Total unavailable'), findsOneWidget);
      expect(find.text('20 EGP'), findsNothing);
      await tester.ensureVisible(find.text('CONFIRM ORDER'));
      await tester.tap(find.text('CONFIRM ORDER'));
      await tester.pump();
      expect(confirmations, 0);

      CatalogCubit.debugFetchProducts = () async => _mixedRows();
      await CatalogCubit.instance.load(force: true);
      await tester.pump();
      expect(find.text('85 EGP'), findsNWidgets(2));
      expect(find.text('Price unavailable'), findsNothing);
      await tester.tap(find.text('CONFIRM ORDER'));
      await tester.pump();
      expect(confirmations, 1);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'Order Summary observes refreshed prices and keeps them on return',
    (tester) async {
      TestHarness.useDesignSize(tester);
      await tester.pumpWidget(
        _app(
          Navigator(
            onGenerateRoute: (_) => MaterialPageRoute<void>(
              builder: (routeContext) => OrderSummaryScreen(
                onBackPressed: () {},
                onContinue: () => Navigator.of(routeContext).push(
                  MaterialPageRoute<void>(builder: (_) => const Scaffold()),
                ),
              ),
            ),
          ),
        ),
      );
      expect(find.text('80 EGP'), findsOneWidget);
      CatalogCubit.debugFetchProducts = () async => _rows(55);
      await CatalogCubit.instance.load(force: true);
      await tester.pump();
      expect(find.text('95 EGP'), findsOneWidget);

      await tester.ensureVisible(find.text('CONFIRM ORDER'));
      await tester.tap(find.text('CONFIRM ORDER'));
      await tester.pump(const Duration(milliseconds: 500));
      Navigator.of(tester.element(find.byType(Scaffold).last)).pop();
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('95 EGP'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'Order Summary blocks incomplete custom bouquet until refresh succeeds',
    (tester) async {
      TestHarness.useDesignSize(tester);
      CartCubit.instance.clearCart();
      CartCubit.instance.addItems(const [
        CartItem(
          id: 'custom-summary',
          name: 'Custom Bouquet',
          price: 20,
          imagePath: '',
          components: [
            CartItemComponent(
              name: 'Rose',
              quantity: 1,
              unitPrice: 10,
              productId: _roseId,
            ),
            CartItemComponent(
              name: 'Tulip',
              quantity: 1,
              unitPrice: 10,
              productId: '11111111-1111-4111-8111-111111111111',
            ),
          ],
        ),
      ]);
      var confirmations = 0;
      await tester.pumpWidget(
        _app(OrderSummaryScreen(onContinue: () => confirmations++)),
      );
      expect(find.text('Price unavailable'), findsOneWidget);
      expect(find.text('Total unavailable'), findsOneWidget);
      await tester.ensureVisible(find.text('CONFIRM ORDER'));
      await tester.tap(find.text('CONFIRM ORDER'));
      await tester.pump();
      expect(confirmations, 0);

      CatalogCubit.debugFetchProducts = () async => _mixedRows();
      await CatalogCubit.instance.load(force: true);
      await tester.pump();
      expect(find.text('85 EGP'), findsOneWidget);
      expect(find.text('125 EGP'), findsOneWidget);
      await tester.tap(find.text('CONFIRM ORDER'));
      await tester.pump();
      expect(confirmations, 1);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'Cart keeps rendering retained catalog data after refresh failure',
    (tester) async {
      TestHarness.useDesignSize(tester);
      await tester.pumpWidget(_app(const CartScreen()));
      CatalogCubit.debugFetchProducts = () async => throw StateError('offline');
      await CatalogCubit.instance.load(force: true);
      await tester.pump();
      expect(find.text('40 EGP'), findsNWidgets(2));
      expect(CatalogCubit.instance.error, isA<StateError>());
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'catalog listing keeps rendering products after refresh failure',
    (tester) async {
      TestHarness.useDesignSize(tester);
      await tester.pumpWidget(_app(const ChooseFlowersScreen()));
      CatalogCubit.debugFetchProducts = () async => throw StateError('offline');
      await CatalogCubit.instance.load(force: true);
      await tester.pump();
      expect(find.text('Rose'), findsOneWidget);
      expect(find.textContaining('offline'), findsNothing);
      expect(CatalogCubit.instance.error, isA<StateError>());
      await tester.pumpWidget(const SizedBox());
    },
  );
}
