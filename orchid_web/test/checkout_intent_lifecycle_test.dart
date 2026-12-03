import 'dart:async';

import 'package:ORCHID/features/cart/cubit/cart_cubit.dart';
import 'package:ORCHID/features/cart/models/cart_item.dart';
import 'package:ORCHID/features/catalog/cubit/catalog_cubit.dart';
import 'package:ORCHID/features/catalog/cubit/catalog_state.dart';
import 'package:ORCHID/features/choose_flowers/models/flower_item.dart';
import 'package:ORCHID/features/checkout/cubit/checkout_cubit.dart';
import 'package:ORCHID/features/checkout/cubit/checkout_state.dart';
import 'package:ORCHID/features/checkout/data/checkout_intent_store.dart';
import 'package:ORCHID/core/storage/local_storage.dart';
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

PostgrestException _serverRejected() => PostgrestException(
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
    'server rejection and corrected payload preserve the intent key',
    () async {
      final keys = <String>[];
      var calls = 0;
      CheckoutCubit.debugCreateOrder = (params) async {
        calls++;
        keys.add(params['p_idempotency_key'] as String);
        if (calls == 1) throw _serverRejected();
        return <String, dynamic>{
          'order_id': 'order-2',
          'order_code': 'ORD-2',
          'total': 95,
        };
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
      await expectLater(
        checkout.submitOrder(),
        throwsA(isA<CheckoutException>()),
      );

      expect(calls, 1, reason: 'changed inputs must not trigger another RPC');
      expect(keys, hasLength(1));
    },
  );

  test('success permits a new identical checkout intent', () async {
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
  });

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

  test('checkout coordination rejects overlapping intent stores', () async {
    final firstStore = CheckoutIntentStore();
    final secondStore = CheckoutIntentStore();
    final entered = Completer<void>();
    final release = Completer<void>();
    final first = firstStore.runExclusive('web-lock-test-user', () async {
      entered.complete();
      await release.future;
      return 'first';
    });
    await entered.future;
    await expectLater(
      secondStore.runExclusive('web-lock-test-user', () async => 'second'),
      throwsA(isA<CheckoutIntentCoordinationException>()),
    );
    release.complete();
    expect(await first, 'first');
  });

  test(
    'price rejection forces catalog refresh and waits for explicit retry',
    () async {
      final keys = <String>[];
      final submittedPrices = <int>[];
      var calls = 0;
      var refreshes = 0;
      CheckoutCubit.debugCreateOrder = (params) async {
        calls++;
        keys.add(params['p_idempotency_key'] as String);
        final items = params['p_items'] as List<dynamic>;
        submittedPrices.add(items.first['price_snapshot'] as int);
        if (calls == 1) throw _serverRejected();
        return <String, dynamic>{
          'order_id': 'order-refreshed',
          'order_code': 'ORD-REFRESHED',
          'total': 110,
        };
      };
      CatalogCubit.debugFetchProducts = () async {
        refreshes++;
        return [
          {
            'id': _roseId,
            'name': 'Rose',
            'price': 70,
            'type': 'flower',
            'image_path': '',
            'categories': {'name': 'roses'},
          },
        ];
      };
      _seedRose(50);
      final checkout = CheckoutCubit();
      _prepare(checkout);
      await expectLater(
        checkout.submitOrder(),
        throwsA(
          isA<CheckoutException>().having(
            (error) => error.message,
            'message',
            contains('current prices'),
          ),
        ),
      );
      expect(calls, 1, reason: 'refresh does not resubmit');
      expect(refreshes, 1);
      expect(submittedPrices, [50]);
      await checkout.submitOrder();
      expect(calls, 2);
      expect(submittedPrices, [50, 70]);
      expect(keys[1], keys[0]);
    },
  );

  test('price refresh failure reports unavailable latest prices', () async {
    var calls = 0;
    CheckoutCubit.debugCreateOrder = (params) async {
      calls++;
      throw _serverRejected();
    };
    CatalogCubit.debugFetchProducts = () async => throw StateError('offline');
    _seedRose(50);
    final checkout = CheckoutCubit();
    _prepare(checkout);
    await expectLater(
      checkout.submitOrder(),
      throwsA(
        isA<CheckoutException>().having(
          (error) => error.message,
          'message',
          contains('latest prices could not be loaded'),
        ),
      ),
    );
    expect(calls, 1);
    expect(CatalogCubit.instance.error, isNotNull);
    expect(CartCubit.instance.items, isNotEmpty);
  });

  test(
    'failed intent retirement retries the same successful order key',
    () async {
      final prefs = _MemoryIntentPrefs();
      final keys = <String>[];
      CheckoutCubit.debugCreateOrder = (params) async {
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
      expect(keys, hasLength(2));
      expect(keys[1], keys[0]);
      expect(CartCubit.instance.items, isNotEmpty);
    },
  );

  test('ambiguous server exception retains unresolved fingerprint', () async {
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
