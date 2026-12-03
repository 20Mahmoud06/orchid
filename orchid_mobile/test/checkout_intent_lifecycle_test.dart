import 'dart:async';

import 'package:ORCHID/features/cart/cubit/cart_cubit.dart';
import 'package:ORCHID/features/cart/models/cart_item.dart';
import 'package:ORCHID/features/catalog/cubit/catalog_cubit.dart';
import 'package:ORCHID/features/catalog/cubit/catalog_state.dart';
import 'package:ORCHID/features/checkout/cubit/checkout_cubit.dart';
import 'package:ORCHID/features/checkout/cubit/checkout_state.dart';
import 'package:ORCHID/features/checkout/data/checkout_intent_store.dart';
import 'package:ORCHID/core/storage/local_storage.dart';
import 'package:ORCHID/features/choose_flowers/models/flower_item.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'helpers/test_harness.dart';

const _roseId = '22222222-2222-4222-8222-222222222222';

const _rose = CartItem(id: _roseId, name: 'Rose', price: 50, imagePath: '');

void _seedRose(int price) {
  CatalogCubit.instance.seed(
    CatalogLoaded(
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
      flowerCategories: const ['All flowers'],
      bouquetCategories: const ['All bouquets'],
    ),
  );
}

void _prepare(CheckoutCubit checkout) {
  CartCubit.instance.clearCart();
  CartCubit.instance.addItems(const [_rose]);
  checkout.beginCheckout(CheckoutSource.cart);
  checkout.setPaymentMethod('cash');
  checkout.setDeliveryDetails(
    fullName: 'Nour',
    phone: '01012345678',
    whatsapp: '',
    location: 'Cairo',
    notes: '',
  );
}

PostgrestException _priceRejected() => PostgrestException(
  message: 'price changed while you were shopping',
  code: '22023',
);

class _MemoryIntentPrefs implements CheckoutIntentPreferences {
  final values = <String, String>{};

  @override
  Future<String?> getString(String key) async => values[key];

  @override
  Future<bool> saveString(String key, String value) async {
    values[key] = value;
    return true;
  }

  @override
  Future<bool> remove(String key) async => false;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    await TestHarness.boot();
    CheckoutCubit.debugCreateOrder = null;
    CheckoutCubit.debugRefreshCatalog = null;
    CatalogCubit.debugFetchProducts = null;
    CartCubit.instance.clearCart();
    _seedRose(50);
  });

  tearDown(() {
    CheckoutCubit.debugCreateOrder = null;
    CheckoutCubit.debugRefreshCatalog = null;
    CatalogCubit.debugFetchProducts = null;
    CartCubit.instance.clearCart();
    TestHarness.tearDown();
  });

  test(
    'timeout retry and reconstructed cubit reuse the persisted intent key',
    () async {
      final keys = <String>[];
      var calls = 0;
      CheckoutCubit.debugCreateOrder = (params) async {
        calls++;
        keys.add(params['p_idempotency_key'] as String);
        if (calls == 1) throw TimeoutException('response not received');
        return <String, dynamic>{
          'order_id': 'order-1',
          'order_code': 'ORD-1',
          'total': 90,
        };
      };

      final firstCubit = CheckoutCubit();
      _prepare(firstCubit);
      await expectLater(
        firstCubit.submitOrder(),
        throwsA(isA<CheckoutException>()),
      );

      final restoredCubit = CheckoutCubit();
      _prepare(restoredCubit);
      await restoredCubit.submitOrder();

      expect(keys, hasLength(2));
      expect(keys[1], keys[0]);
    },
  );

  test(
    'price rejection preserves the intent key for corrected catalog prices',
    () async {
      final keys = <String>[];
      var calls = 0;
      CheckoutCubit.debugCreateOrder = (params) async {
        calls++;
        keys.add(params['p_idempotency_key'] as String);
        if (calls == 1) throw _priceRejected();
        return <String, dynamic>{
          'order_id': 'order-2',
          'order_code': 'ORD-2',
          'total': 110,
        };
      };
      CatalogCubit.debugFetchProducts = () async => [
        {
          'id': _roseId,
          'name': 'Rose',
          'price': 70,
          'type': 'flower',
          'image_path': '',
          'categories': {'name': 'roses'},
        },
      ];
      CheckoutCubit.debugRefreshCatalog = () =>
          CatalogCubit.instance.load(force: true);

      final checkout = CheckoutCubit();
      _prepare(checkout);
      await expectLater(
        checkout.submitOrder(),
        throwsA(isA<CheckoutException>()),
      );
      await checkout.submitOrder();

      expect(keys, hasLength(2));
      expect(keys[1], keys[0]);
    },
  );

  test(
    'changed request is blocked while the previous outcome is unresolved',
    () async {
      final keys = <String>[];
      var calls = 0;
      CheckoutCubit.debugCreateOrder = (params) async {
        calls++;
        keys.add(params['p_idempotency_key'] as String);
        throw TimeoutException('outcome unknown');
      };
      final checkout = CheckoutCubit();
      _prepare(checkout);
      await expectLater(
        checkout.submitOrder(),
        throwsA(isA<CheckoutException>()),
      );

      CartCubit.instance.clearCart();
      CartCubit.instance.addItems(const [
        CartItem(id: _roseId, name: 'Rose', price: 55, imagePath: ''),
      ]);
      _seedRose(55);
      await expectLater(
        checkout.submitOrder(),
        throwsA(isA<CheckoutException>()),
      );

      expect(calls, 1, reason: 'changed inputs must not trigger another RPC');
      expect(keys, hasLength(1));
    },
  );

  test(
    'successful completion permits a new intent for identical cart contents',
    () async {
      final keys = <String>[];
      CheckoutCubit.debugCreateOrder = (params) async {
        keys.add(params['p_idempotency_key'] as String);
        return <String, dynamic>{
          'order_id': 'order-${keys.length}',
          'order_code': 'ORD-${keys.length}',
          'total': 90,
        };
      };
      final checkout = CheckoutCubit();
      _prepare(checkout);
      await checkout.submitOrder();

      _prepare(checkout);
      await checkout.submitOrder();

      expect(keys, hasLength(2));
      expect(keys[1], isNot(keys[0]));
    },
  );

  test('concurrent submit calls for one intent share one RPC', () async {
    final response = Completer<Object?>();
    final keys = <String>[];
    var calls = 0;
    CheckoutCubit.debugCreateOrder = (params) {
      calls++;
      keys.add(params['p_idempotency_key'] as String);
      return response.future;
    };
    final checkout = CheckoutCubit();
    _prepare(checkout);
    final first = checkout.submitOrder();
    final second = checkout.submitOrder();

    expect(identical(first, second), isTrue);
    await Future<void>.delayed(Duration.zero);
    expect(calls, 1);
    response.complete(<String, dynamic>{
      'order_id': 'order-3',
      'order_code': 'ORD-3',
      'total': 90,
    });
    await Future.wait([first, second]);
    expect(keys, hasLength(1));
  });

  test(
    'separate Cubits cannot submit concurrently with separate keys',
    () async {
      final response = Completer<Object?>();
      final invoked = Completer<void>();
      final keys = <String>[];
      CheckoutCubit.debugCreateOrder = (params) {
        keys.add(params['p_idempotency_key'] as String);
        invoked.complete();
        return response.future;
      };
      final first = CheckoutCubit();
      final second = CheckoutCubit();
      _prepare(first);
      _prepare(second);
      final firstAttempt = first.submitOrder();
      await invoked.future;
      await expectLater(
        second.submitOrder(),
        throwsA(isA<CheckoutException>()),
      );
      expect(keys, hasLength(1));
      response.complete(<String, dynamic>{
        'order_id': 'order-cross-cubit',
        'order_code': 'ORD-CROSS-CUBIT',
        'total': 90,
      });
      await firstAttempt;
    },
  );

  test(
    'failed intent retirement keeps the same key for order recovery',
    () async {
      final prefs = _MemoryIntentPrefs();
      var rpcCalls = 0;
      final keys = <String>[];
      CheckoutCubit.debugCreateOrder = (params) async {
        rpcCalls++;
        keys.add(params['p_idempotency_key'] as String);
        return <String, dynamic>{
          'order_id': 'order-retirement',
          'order_code': 'ORD-RETIREMENT',
          'total': 90,
        };
      };
      final checkout = CheckoutCubit(
        intentStore: CheckoutIntentStore(
          prefs: prefs,
          uuidGenerator: _fixedUuidGenerator(),
        ),
      );
      _prepare(checkout);
      await expectLater(
        checkout.submitOrder(),
        throwsA(isA<CheckoutException>()),
      );
      await expectLater(
        checkout.submitOrder(),
        throwsA(isA<CheckoutException>()),
      );
      expect(rpcCalls, 2, reason: 'the saved backend response is recovered');
      expect(keys[1], keys[0]);
      expect(CartCubit.instance.items, isNotEmpty);
    },
  );

  test('ambiguous PostgREST response retains request fingerprint', () async {
    var calls = 0;
    CheckoutCubit.debugCreateOrder = (params) async {
      calls++;
      throw PostgrestException(
        message: 'gateway returned price changed after upstream timeout',
        code: '500',
      );
    };
    final checkout = CheckoutCubit();
    _prepare(checkout);
    await expectLater(
      checkout.submitOrder(),
      throwsA(isA<CheckoutException>()),
    );
    CartCubit.instance.clearCart();
    CartCubit.instance.addItems(const [
      CartItem(id: _roseId, name: 'Rose', price: 55, imagePath: ''),
    ]);
    _seedRose(55);
    await expectLater(
      checkout.submitOrder(),
      throwsA(isA<CheckoutException>()),
    );
    expect(calls, 1);
  });
}

String Function() _fixedUuidGenerator() {
  var index = 0;
  const ids = <String>[
    '11111111-1111-4111-8111-111111111111',
    '22222222-2222-4222-8222-222222222222',
  ];
  return () => ids[index++ % ids.length];
}
