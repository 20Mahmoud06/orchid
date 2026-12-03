import 'package:ORCHID/features/bouquet/cubit/bouquet_cubit.dart';
import 'package:ORCHID/features/cart/cubit/cart_cubit.dart';
import 'package:ORCHID/features/cart/models/cart_item.dart';
import 'package:ORCHID/features/catalog/cubit/catalog_cubit.dart';
import 'package:ORCHID/features/catalog/cubit/catalog_state.dart';
import 'package:ORCHID/features/checkout/cubit/checkout_cubit.dart';
import 'package:ORCHID/features/checkout/cubit/checkout_state.dart';
import 'package:ORCHID/features/checkout/data/checkout_intent_store.dart';
import 'package:ORCHID/features/choose_bouquets/models/bouquet_item.dart';
import 'package:ORCHID/features/choose_flowers/models/flower_item.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/test_harness.dart';

void main() {
  setUp(() async {
    await TestHarness.boot();
    CartCubit.instance.clearCart();
    BouquetCubit.instance.clear();
  });

  tearDown(() {
    TestHarness.tearDown();
    CartCubit.instance.clearCart();
    BouquetCubit.instance.clear();
    CheckoutCubit.instance.beginCheckout(CheckoutSource.bouquet);
  });

  testWidgets('cart checkout stores a non-null image snapshot for every line', (
    tester,
  ) async {
    CartCubit.instance.addItems([
      const CartItem(
        id: 'custom-1',
        name: 'Custom Bouquet',
        price: 60,
        imagePath: 'assets/images/bouquet_test.png',
        components: [
          CartItemComponent(
            name: 'rose',
            quantity: 2,
            unitPrice: 30,
            productId: 'rose-1',
          ),
        ],
      ),
      const CartItem(
        id: '11111111-1111-1111-1111-111111111111',
        name: 'Lily',
        price: 25,
        imagePath: '',
      ),
    ]);
    CheckoutCubit.instance.beginCheckout(CheckoutSource.cart);

    final items = CheckoutCubit.instance.buildItems();

    expect(items, hasLength(2));
    expect(items[0]['item_type'], 'custom_bouquet');
    expect(items[1]['item_type'], 'flower');
    expect(items[0]['image_snapshot'], 'assets/images/bouquet_test.png');
    expect(items[1]['image_snapshot'], '');
  });

  testWidgets(
    'a custom bouquet in the cart is repriced from the live catalog',
    (tester) async {
      CatalogCubit.instance.seed(
        const CatalogLoaded(
          flowers: [
            FlowerItem(
              id: '11111111-1111-1111-1111-111111111111',
              name: 'Rose',
              price: 40,
              category: 'roses',
              imagePath: '',
            ),
          ],
          bouquets: [],
          popularFlowers: [],
          popularBouquets: [],
          flowerCategories: ['All flowers'],
          bouquetCategories: ['All bouquets'],
        ),
      );
      // An inspiration bouquet saved when a rose cost 30.
      CartCubit.instance.addItems([
        const CartItem(
          id: 'custom-1',
          name: 'Rose x 2',
          price: 60,
          imagePath: '',
          components: [
            CartItemComponent(
              name: 'Rose',
              quantity: 2,
              unitPrice: 30,
              productId: '11111111-1111-1111-1111-111111111111',
            ),
          ],
        ),
      ]);
      CheckoutCubit.instance.beginCheckout(CheckoutSource.cart);

      final items = CheckoutCubit.instance.buildItems();
      final components = Map<String, dynamic>.from(
        items.first['custom_components'] as Map,
      );
      final flowers = (components['flowers'] as List).cast<Map>();

      expect(items.first['price_snapshot'], 80);
      expect(flowers.first['unit_price'], 40);
      expect(
        CheckoutCubit.instance.bouquetPrice,
        80,
        reason: 'the wallet confirmation must show the price that is charged',
      );
      expect(CheckoutCubit.instance.totalPrice, 120);
    },
  );

  testWidgets(
    'a mixed cart prices every line from the catalog before submitting',
    (tester) async {
      CatalogCubit.instance.seed(
        const CatalogLoaded(
          flowers: [
            FlowerItem(
              id: '11111111-1111-1111-1111-111111111111',
              name: 'Rose',
              price: 40,
              category: 'roses',
              imagePath: '',
            ),
            FlowerItem(
              id: '33333333-3333-3333-3333-333333333333',
              name: 'Lily',
              price: 25,
              category: 'lilies',
              imagePath: '',
            ),
          ],
          bouquets: [
            BouquetItem(
              id: '22222222-2222-2222-2222-222222222222',
              name: 'Sunset',
              price: 120,
              category: 'bouquets',
              imagePath: '',
            ),
          ],
          popularFlowers: [],
          popularBouquets: [],
          flowerCategories: ['All flowers'],
          bouquetCategories: ['All bouquets'],
        ),
      );

      CartCubit.instance.addItems([
        const CartItem(
          id: 'custom-1',
          name: 'Rose x 2',
          price: 60,
          imagePath: '',
          components: [
            CartItemComponent(
              name: 'Rose',
              quantity: 2,
              unitPrice: 30,
              productId: '11111111-1111-1111-1111-111111111111',
            ),
          ],
        ),
        const CartItem(
          id: '33333333-3333-3333-3333-333333333333',
          name: 'Lily',
          price: 25,
          imagePath: '',
          quantity: 2,
        ),
        const CartItem(
          id: '22222222-2222-2222-2222-222222222222',
          name: 'Sunset',
          price: 120,
          imagePath: '',
        ),
      ]);
      CheckoutCubit.instance.beginCheckout(CheckoutSource.cart);

      final items = CheckoutCubit.instance.buildItems();

      expect(items, hasLength(3));
      expect(items[0]['item_type'], 'custom_bouquet');
      expect(items[0]['price_snapshot'], 80);
      expect(items[1]['item_type'], 'flower');
      expect(items[1]['price_snapshot'], 25);
      expect(items[1]['quantity'], 2);
      expect(items[2]['item_type'], 'ready_bouquet');
      expect(items[2]['price_snapshot'], 120);
      expect(CheckoutCubit.instance.bouquetPrice, 250);
      expect(CheckoutCubit.instance.totalPrice, 290);
    },
  );

  testWidgets('a custom bouquet cannot be given a quantity above one', (
    tester,
  ) async {
    CartCubit.instance.addItems([
      const CartItem(
        id: 'custom-1',
        name: 'Custom Bouquet',
        price: 60,
        imagePath: '',
        components: [
          CartItemComponent(name: 'rose', quantity: 2, unitPrice: 30),
        ],
      ),
    ]);

    CartCubit.instance.incrementQuantity('custom-1');

    expect(CartCubit.instance.items.single.quantity, 1);
    expect(CartCubit.instance.items.single.price, 60);
  });

  test(
    'an unresolved checkout intent survives reload and rotates after success',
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

  testWidgets(
    'direct checkout stores a non-null image snapshot for bouquet lines',
    (tester) async {
      CatalogCubit.instance.seed(
        const CatalogLoaded(
          flowers: [
            FlowerItem(
              id: '11111111-1111-1111-1111-111111111111',
              name: 'Rose',
              price: 30,
              category: 'roses',
              imagePath: '',
            ),
          ],
          bouquets: [
            BouquetItem(
              id: '22222222-2222-2222-2222-222222222222',
              name: 'Sunset',
              price: 120,
              category: 'bouquets',
              imagePath: '',
            ),
          ],
          popularFlowers: [],
          popularBouquets: [],
          flowerCategories: ['All flowers'],
          bouquetCategories: ['All bouquets'],
        ),
      );
      BouquetCubit.instance.incrementQuantity(
        '11111111-1111-1111-1111-111111111111',
      );
      BouquetCubit.instance.incrementQuantity(
        '22222222-2222-2222-2222-222222222222',
      );
      CheckoutCubit.instance.beginCheckout(CheckoutSource.bouquet);

      final items = CheckoutCubit.instance.buildItems();

      expect(items, hasLength(2));
      expect(items[0]['item_type'], 'custom_bouquet');
      expect(items[1]['item_type'], 'ready_bouquet');
      expect(items[0]['name_snapshot'], 'Rose');
      expect(items[0]['image_snapshot'], '');
      expect(items[1]['name_snapshot'], 'Sunset');
      expect(items[1]['image_snapshot'], '');
    },
  );
}
