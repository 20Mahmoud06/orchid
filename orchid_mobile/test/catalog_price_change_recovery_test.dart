import 'package:ORCHID/features/cart/cubit/cart_cubit.dart';
import 'package:ORCHID/features/cart/models/cart_item.dart';
import 'package:ORCHID/features/catalog/cubit/catalog_cubit.dart';
import 'package:ORCHID/features/catalog/cubit/catalog_state.dart';
import 'package:ORCHID/features/checkout/cubit/checkout_cubit.dart';
import 'package:ORCHID/features/checkout/cubit/checkout_state.dart';
import 'package:ORCHID/features/checkout/data/checkout_order_builder.dart';
import 'package:ORCHID/features/choose_flowers/models/flower_item.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'helpers/test_harness.dart';

const _tulipId = '11111111-1111-4111-8111-111111111111';
const _roseId = '22222222-2222-4222-8222-222222222222';

/// A custom bouquet whose stored snapshot price (10) differs from the catalog,
/// exactly like a cart that survived a price update on the device.
const _staleCustomBouquet = CartItem(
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

/// A plain product line whose stored price (40) is below the catalog price.
const _staleRose = CartItem(
  id: _roseId,
  name: 'Rose',
  price: 40,
  imagePath: '',
);

void _seedCatalog({
  int tulipPrice = 30,
  int rosePrice = 50,
  bool includeTulip = true,
  bool includeRose = true,
}) {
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
        if (includeRose)
          FlowerItem(
            id: _roseId,
            name: 'Rose',
            price: rosePrice,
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

/// Puts [items] in the cart and fills the minimum a submission needs.
void _prepareCart(List<CartItem> items) {
  CartCubit.instance.clearCart();
  CartCubit.instance.addItems(items);
  CheckoutCubit.instance.beginCheckout(CheckoutSource.cart);
  CheckoutCubit.instance.setDeliveryDetails(
    fullName: 'Nour',
    phone: '01012345678',
    whatsapp: '',
    location: 'Cairo',
    notes: '',
  );
}

PostgrestException _serverRejection(String message) =>
    PostgrestException(message: message, code: '22023');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    await TestHarness.boot();
    CheckoutCubit.debugCreateOrder = null;
    CheckoutCubit.debugRefreshCatalog = null;
    CatalogCubit.debugFetchProducts = null;
    CartCubit.instance.clearCart();
  });

  tearDown(() {
    CheckoutCubit.debugCreateOrder = null;
    CheckoutCubit.debugRefreshCatalog = null;
    CatalogCubit.debugFetchProducts = null;
    CartCubit.instance.clearCart();
    CheckoutCubit.instance.beginCheckout(CheckoutSource.bouquet);
    TestHarness.tearDown();
  });

  group('C6 — recovering from a stale catalog price', () {
    test('incomplete custom bouquet cannot reach create_order', () async {
      _seedCatalog();
      _prepareCart([
        _staleCustomBouquet.copyWith(
          components: const [
            CartItemComponent(
              name: 'Missing flower',
              quantity: 1,
              unitPrice: 10,
              productId: '33333333-3333-4333-8333-333333333333',
            ),
          ],
        ),
      ]);
      var rpcCalls = 0;
      CheckoutCubit.debugCreateOrder = (params) async {
        rpcCalls += 1;
        return <String, dynamic>{};
      };

      await expectLater(
        CheckoutCubit.instance.submitOrder(),
        throwsA(
          isA<CheckoutException>().having(
            (error) => error.message,
            'message',
            contains('could not be verified'),
          ),
        ),
      );
      expect(rpcCalls, 0);
      expect(CartCubit.instance.items, hasLength(1));
    });

    test(
      'a failed forced refresh retains the catalog but reports failure',
      () async {
        _seedCatalog(tulipPrice: 30);
        _prepareCart([_staleCustomBouquet]);
        var rpcCalls = 0;
        final idempotencyKeys = <String?>[];
        CheckoutCubit.debugCreateOrder = (params) async {
          rpcCalls += 1;
          idempotencyKeys.add(params['p_idempotency_key'] as String?);
          throw _serverRejection('price changed while you were shopping');
        };
        CatalogCubit.debugFetchProducts = () async =>
            throw StateError('offline');

        await expectLater(
          CheckoutCubit.instance.submitOrder(),
          throwsA(
            isA<CheckoutException>().having(
              (error) => error.message,
              'message',
              contains('could not be loaded'),
            ),
          ),
        );

        expect(CatalogCubit.instance.isLoaded, isTrue);
        expect(CatalogCubit.instance.error, isA<StateError>());
        expect(
          CatalogCubit.instance.flowers
              .firstWhere((flower) => flower.id == _tulipId)
              .price,
          30,
        );
        expect(rpcCalls, 1, reason: 'refresh failure does not resubmit');
        expect(idempotencyKeys, hasLength(1));
      },
    );

    test(
      'a successful forced refresh clears the error and reports new prices',
      () async {
        _seedCatalog(tulipPrice: 30);
        _prepareCart([_staleCustomBouquet]);
        var rpcCalls = 0;
        final idempotencyKeys = <String?>[];
        CheckoutCubit.debugCreateOrder = (params) async {
          rpcCalls += 1;
          idempotencyKeys.add(params['p_idempotency_key'] as String?);
          throw _serverRejection('price changed while you were shopping');
        };
        CatalogCubit.debugFetchProducts = () async => [
          {
            'id': _tulipId,
            'name': 'Tulip',
            'price': 35,
            'type': 'flower',
            'image_path': '',
            'categories': {'name': 'tulips'},
          },
        ];

        await expectLater(
          CheckoutCubit.instance.submitOrder(),
          throwsA(
            isA<CheckoutException>().having(
              (error) => error.message,
              'message',
              contains('current prices'),
            ),
          ),
        );

        expect(CatalogCubit.instance.error, isNull);
        expect(
          CatalogCubit.instance.flowers
              .firstWhere((flower) => flower.id == _tulipId)
              .price,
          35,
        );
        expect(
          rpcCalls,
          1,
          reason: 'success still requires customer confirmation',
        );
        expect(idempotencyKeys, hasLength(1));
      },
    );

    test('a price rejection reloads the catalog, reprices the cart and never '
        'resubmits on its own', () async {
      _seedCatalog(tulipPrice: 30);
      _prepareCart([_staleCustomBouquet]);
      expect(CheckoutCubit.instance.bouquetPrice, 60);

      var rpcCalls = 0;
      var refreshes = 0;
      CheckoutCubit.debugCreateOrder = (params) async {
        rpcCalls += 1;
        throw _serverRejection('price changed while you were shopping');
      };
      CheckoutCubit.debugRefreshCatalog = () async {
        refreshes += 1;
        // What a forced `load(force: true)` would land on: the admin's price.
        _seedCatalog(tulipPrice: 35);
      };

      await expectLater(
        CheckoutCubit.instance.submitOrder(),
        throwsA(
          isA<CheckoutException>()
              .having((error) => error.priceChanged, 'priceChanged', isTrue)
              .having(
                (error) => error.message,
                'message',
                contains('current prices'),
              ),
        ),
      );

      expect(rpcCalls, 1, reason: 'no automatic duplicate submission');
      expect(
        refreshes,
        1,
        reason: 'the catalog is reloaded after the rejection',
      );
      expect(
        CartCubit.instance.items,
        hasLength(1),
        reason: 'the draft is kept so the customer can review the new prices',
      );
      expect(
        CheckoutCubit.instance.bouquetPrice,
        70,
        reason: 'recalculated from the refreshed catalog (2 x 35)',
      );
      expect(
        CheckoutCubit.instance.totalPrice,
        70 + CheckoutCubit.deliveryFee + CheckoutCubit.serviceFee,
      );
      expect(
        CheckoutOrderBuilder.buildOrderItems(
          CheckoutSource.cart,
        ).single['price_snapshot'],
        70,
        reason: 'the next payload is built from the refreshed catalog',
      );
    });

    test(
      'a product that disappeared in the refreshed catalog is reported',
      () async {
        _seedCatalog();
        _prepareCart([_staleCustomBouquet]);

        CheckoutCubit.debugCreateOrder = (params) async =>
            throw _serverRejection('price changed while you were shopping');
        CheckoutCubit.debugRefreshCatalog = () async {
          _seedCatalog(includeTulip: false);
        };

        await expectLater(
          CheckoutCubit.instance.submitOrder(),
          throwsA(
            isA<CheckoutException>().having(
              (error) => error.message,
              'message',
              contains('no longer available'),
            ),
          ),
        );
      },
    );

    test(
      'a failed refresh fails safely instead of repeating the submission',
      () async {
        _seedCatalog();
        _prepareCart([_staleCustomBouquet]);

        var rpcCalls = 0;
        CheckoutCubit.debugCreateOrder = (params) async {
          rpcCalls += 1;
          throw _serverRejection('price changed while you were shopping');
        };
        CheckoutCubit.debugRefreshCatalog = () async {
          throw StateError('offline');
        };

        await expectLater(
          CheckoutCubit.instance.submitOrder(),
          throwsA(
            isA<CheckoutException>()
                .having(
                  (error) => error.message,
                  'message',
                  contains('could not be loaded'),
                )
                .having((error) => error.priceChanged, 'priceChanged', isTrue),
          ),
        );

        expect(rpcCalls, 1);
        expect(CartCubit.instance.items, hasLength(1));
      },
    );

    test('a stale product line is repriced from the catalog too', () {
      _seedCatalog(rosePrice: 50);
      _prepareCart([_staleRose]);

      expect(
        CheckoutOrderBuilder.buildLineItems(CheckoutSource.cart).single.price,
        50,
        reason: 'the stored 40 is replaced by the catalog price',
      );
      expect(
        CheckoutOrderBuilder.buildOrderItems(
          CheckoutSource.cart,
        ).single['price_snapshot'],
        50,
      );
      expect(CheckoutCubit.instance.totalPrice, 50 + 30 + 10);
    });
  });

  group('R3 — concurrent first submission', () {
    test('a lost idempotency record is explained without retrying', () async {
      _seedCatalog();
      _prepareCart([_staleCustomBouquet]);

      var rpcCalls = 0;
      CheckoutCubit.debugCreateOrder = (params) async {
        rpcCalls += 1;
        throw _serverRejection('checkout submission record was not found');
      };

      await expectLater(
        CheckoutCubit.instance.submitOrder(),
        throwsA(
          isA<CheckoutException>()
              .having((error) => error.priceChanged, 'priceChanged', isFalse)
              .having(
                (error) => error.message,
                'message',
                allOf(
                  contains('no new order was created'),
                  contains('order history'),
                  isNot(contains('checkout submission record')),
                ),
              ),
        ),
      );

      expect(rpcCalls, 1, reason: 'no key rotation and no blind resubmission');
    });
  });
}
