import 'package:ORCHID/features/cart/cubit/cart_cubit.dart';
import 'package:ORCHID/features/cart/models/cart_item.dart';
import 'package:ORCHID/features/cart/view/widgets/cart_item_card.dart';
import 'package:ORCHID/features/catalog/cubit/catalog_cubit.dart';
import 'package:ORCHID/features/catalog/cubit/catalog_state.dart';
import 'package:ORCHID/features/checkout/cubit/checkout_cubit.dart';
import 'package:ORCHID/features/checkout/cubit/checkout_state.dart';
import 'package:ORCHID/features/checkout/data/checkout_order_builder.dart';
import 'package:ORCHID/features/checkout/data/custom_bouquet_pricing.dart';
import 'package:ORCHID/features/checkout/data/checkout_intent_store.dart';
import 'package:ORCHID/features/choose_flowers/models/flower_item.dart';
import 'package:flutter/material.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/test_harness.dart';

const _tulipId = '11111111-1111-4111-8111-111111111111';
const _roseId = '22222222-2222-4222-8222-222222222222';

/// A custom bouquet whose stored snapshot price (10) is deliberately stale:
/// the catalog prices it at 30 a flower.
const _customBouquet = CartItem(
  id: 'custom-1',
  name: 'Custom Bouquet',
  price: 10,
  imagePath: '',
  components: [
    CartItemComponent(
      name: 'Tulip',
      quantity: 2,
      unitPrice: 10,
      productId: _tulipId,
    ),
  ],
);

const _plainRose = CartItem(
  id: _roseId,
  name: 'Rose',
  price: 50,
  imagePath: '',
);

void _seedCatalog({int tulipPrice = 30, bool includeTulip = true}) {
  CatalogCubit.instance.seed(
    CatalogLoaded(
      flowers: [
        if (includeTulip)
          FlowerItem(
            id: _tulipId,
            name: 'Tulip',
            price: tulipPrice,
            category: 'tulips',
            imagePath: '',
          ),
        const FlowerItem(
          id: _roseId,
          name: 'Rose',
          price: 50,
          category: 'roses',
          imagePath: '',
        ),
      ],
      bouquets: const [],
      popularFlowers: const [],
      popularBouquets: const [],
      flowerCategories: const ['All flowers'],
      bouquetCategories: const ['All bouquets'],
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    await TestHarness.boot();
    CartCubit.instance.clearCart();
    _seedCatalog();
  });

  tearDown(() {
    CartCubit.instance.clearCart();
    CheckoutCubit.instance.beginCheckout(CheckoutSource.bouquet);
    TestHarness.tearDown();
  });

  group('C5 — custom bouquet quantity guard', () {
    test('a custom bouquet cannot be incremented past its single quantity', () {
      CartCubit.instance.addItems([_customBouquet]);

      CartCubit.instance.incrementQuantity(_customBouquet.id);
      CartCubit.instance.incrementQuantity(_customBouquet.id);

      expect(CartCubit.instance.items.single.quantity, 1);
    });

    test('regular products still increment, including in a mixed cart', () {
      CartCubit.instance.addItems([_customBouquet, _plainRose]);

      CartCubit.instance.incrementQuantity(_plainRose.id);

      final items = CartCubit.instance.items;
      expect(
        items.firstWhere((item) => item.id == _customBouquet.id).quantity,
        1,
      );
      expect(items.firstWhere((item) => item.id == _plainRose.id).quantity, 2);
    });

    test('decrementing a custom bouquet still removes the line', () {
      CartCubit.instance.addItems([_customBouquet]);

      CartCubit.instance.decrementQuantity(_customBouquet.id);

      expect(CartCubit.instance.items, isEmpty);
    });

    testWidgets('the cart stepper does not offer an increment for a custom '
        'bouquet but still does for a product', (tester) async {
      TestHarness.useDesignSize(tester);

      var customIncrements = 0;
      var productIncrements = 0;

      await tester.pumpWidget(
        ScreenUtilInit(
          designSize: const Size(375, 812),
          builder: (context, child) => MaterialApp(
            home: Scaffold(
              body: Column(
                children: [
                  CartItemCard(
                    item: _customBouquet,
                    onRemove: () {},
                    onIncrement: () => customIncrements++,
                    onDecrement: () {},
                  ),
                  CartItemCard(
                    item: _plainRose,
                    onRemove: () {},
                    onIncrement: () => productIncrements++,
                    onDecrement: () {},
                  ),
                ],
              ),
            ),
          ),
        ),
      );

      final addIcons = find.byIcon(Icons.add);
      expect(addIcons, findsNWidgets(2));

      await tester.tap(addIcons.first);
      await tester.pump();
      expect(customIncrements, 0);

      await tester.tap(addIcons.last);
      await tester.pump();
      expect(productIncrements, 1);
    });
  });

  group('C6 — custom bouquet pricing comes from the catalog', () {
    test('a composition is priced from the live catalog, not the cart', () {
      expect(
        CustomBouquetPricing.total(_customBouquet.components!),
        60,
        reason: '2 tulips at the current catalog price of 30',
      );
    });

    test('an unknown product resolves to null so the caller can fall back', () {
      const unknown = [
        CartItemComponent(name: 'Lily', quantity: 1, unitPrice: 5),
      ];

      expect(CustomBouquetPricing.total(unknown), isNull);
      expect(
        CustomBouquetPricing.atCatalogPrices(unknown).single.unitPrice,
        5,
        reason: 'the stored snapshot price is kept when it cannot be resolved',
      );
    });

    test('the checkout line shows the catalog price of a custom bouquet', () {
      CartCubit.instance.addItems([_customBouquet, _plainRose]);

      final lines = CheckoutOrderBuilder.buildLineItems(CheckoutSource.cart);

      expect(lines, hasLength(2));
      expect(
        lines.first.price,
        60,
        reason: 'stored snapshot of 10 is replaced by 2 x 30 from the catalog',
      );
      expect(lines.last.price, 50);
    });

    test('the submitted order line carries the catalog unit price', () {
      CartCubit.instance.addItems([_customBouquet]);

      final rows = CheckoutOrderBuilder.buildOrderItems(CheckoutSource.cart);
      final custom = rows.single;

      expect(custom['item_type'], 'custom_bouquet');
      expect(custom['price_snapshot'], 60);
      final flowers =
          (custom['custom_components'] as Map)['flowers'] as List<dynamic>;
      expect((flowers.single as Map)['unit_price'], 30);
    });

    test('a catalog price change is picked up instead of the stale cart', () {
      CartCubit.instance.addItems([_customBouquet]);
      _seedCatalog(tulipPrice: 35);

      expect(
        CheckoutOrderBuilder.buildLineItems(CheckoutSource.cart).single.price,
        70,
      );
      expect(
        CheckoutOrderBuilder.buildOrderItems(
          CheckoutSource.cart,
        ).single['price_snapshot'],
        70,
      );
    });

    test('an unavailable product keeps the snapshot and lets the server '
        'reject the order', () {
      CartCubit.instance.addItems([_customBouquet]);
      _seedCatalog(includeTulip: false);

      expect(
        CheckoutOrderBuilder.buildOrderItems(
          CheckoutSource.cart,
        ).single['price_snapshot'],
        10,
      );
    });

    test('the displayed checkout total matches the submitted lines', () {
      CartCubit.instance.addItems([_customBouquet, _plainRose]);
      CheckoutCubit.instance.beginCheckout(CheckoutSource.cart);

      // 60 (repriced custom bouquet) + 50 (rose) + 30 delivery + 10 service.
      expect(CheckoutCubit.instance.bouquetPrice, 110);
      expect(CheckoutCubit.instance.totalPrice, 150);
    });

    test('regular products keep their own catalog price and quantity', () {
      CartCubit.instance.addItems([_plainRose]);
      CartCubit.instance.incrementQuantity(_plainRose.id);
      CheckoutCubit.instance.beginCheckout(CheckoutSource.cart);

      expect(CheckoutCubit.instance.bouquetPrice, 100);
    });
  });

  test(
    'checkout intent survives reconstruction and changes after success',
    () async {
      final store = CheckoutIntentStore();
      final first = await store.getOrCreate('intent-test-user');
      final attempted = await store.markAttempted(first, 'sha256-request-a');
      final restored = await CheckoutIntentStore().getOrCreate(
        'intent-test-user',
      );

      expect(restored.id, first.id);
      expect(restored.key, first.key);
      expect(
        restored.unresolvedRequestFingerprint,
        attempted.unresolvedRequestFingerprint,
      );

      await store.markCompleted(restored);
      final next = await store.getOrCreate('intent-test-user');
      expect(next.id, isNot(first.id));
      expect(next.key, isNot(first.key));
    },
  );
}
