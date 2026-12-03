import 'dart:async';
import 'dart:convert';

import 'package:ORCHID/core/app_keys.dart';
import 'package:ORCHID/core/storage/local_storage.dart';
import 'package:ORCHID/features/bouquet/cubit/bouquet_cubit.dart';
import 'package:ORCHID/features/cart/cubit/cart_cubit.dart';
import 'package:ORCHID/features/cart/models/cart_item.dart';
import 'package:ORCHID/features/checkout/cubit/checkout_cubit.dart';
import 'package:ORCHID/features/checkout/cubit/checkout_state.dart';
import 'package:ORCHID/features/checkout/data/checkout_intent_store.dart';
import 'package:flutter_test/flutter_test.dart';

import 'helpers/test_harness.dart';

const _itemA = CartItem(
  id: 'item-a',
  name: 'A bouquet',
  price: 10,
  imagePath: '',
);
const _itemB = CartItem(
  id: 'item-b',
  name: 'B bouquet',
  price: 20,
  imagePath: '',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async => TestHarness.boot());

  tearDown(TestHarness.tearDown);

  test(
    'cart contents remain private across owner changes and sign-out',
    () async {
      var owner = 'A';
      final cart = CartCubit(ownerProvider: () => owner);
      await cart.init();
      cart.addItems(const [_itemA]);
      await Future<void>.delayed(Duration.zero);

      owner = 'B';
      await cart.activateOwner(owner);
      expect(cart.items, isEmpty);
      cart.addItems(const [_itemB]);
      await Future<void>.delayed(Duration.zero);

      owner = 'A';
      await cart.activateOwner(owner);
      expect(cart.items.map((item) => item.id), ['item-a']);
      owner = 'anonymous_checkout';
      await cart.activateOwner(owner);
      expect(cart.items, isEmpty);
      owner = 'B';
      await cart.activateOwner(owner);
      expect(cart.items.map((item) => item.id), ['item-b']);
      await cart.close();
    },
  );

  test(
    'unowned legacy cart is quarantined and never loaded for an account',
    () async {
      TestHarness.seedPreferences({
        AppPrefKeys.cartItems: jsonEncode([_itemA.toJson()]),
      });
      final cart = CartCubit(ownerProvider: () => 'A');
      await cart.init();
      expect(cart.items, isEmpty);
      expect(
        await AppPrefs.instance.getString(
          AppPrefKeys.quarantinedLegacyCartItems,
        ),
        isNotNull,
      );
      expect(await AppPrefs.instance.getString(AppPrefKeys.cartItems), isNull);
      await cart.close();
    },
  );

  test('checkout draft fields restore only for their owner', () async {
    var owner = 'A';
    final checkout = CheckoutCubit(
      sessionProvider: () => null,
      ownerIdProvider: () => owner,
    );
    checkout.setDeliveryDetails(
      fullName: 'Alice',
      phone: '01000000001',
      whatsapp: '',
      location: 'A address',
      notes: 'A notes',
    );
    await Future<void>.delayed(const Duration(milliseconds: 5));

    owner = 'B';
    checkout.beginCheckout(CheckoutSource.cart);
    expect(checkout.state.fullName, isEmpty);
    expect(checkout.state.location, isEmpty);
    checkout.setDeliveryDetails(
      fullName: 'Bob',
      phone: '01000000002',
      whatsapp: '',
      location: 'B address',
      notes: 'B notes',
    );
    checkout.restoreConfirmedOrder(
      orderId: 'order-a',
      orderCode: 'A-1',
      ownerId: 'A',
    );
    expect(checkout.state.lastOrderId, isNull);
    await Future<void>.delayed(const Duration(milliseconds: 5));

    owner = 'A';
    checkout.beginCheckout(CheckoutSource.bouquet);
    expect(checkout.state.fullName, 'Alice');
    expect(checkout.state.location, 'A address');
    expect(checkout.state.notes, 'A notes');
    await checkout.close();
  });

  test('custom bouquet selection is scoped to the owner', () async {
    var owner = 'A';
    final bouquet = BouquetCubit(ownerProvider: () => owner);
    await bouquet.init();
    bouquet.incrementQuantity('flower-a');
    await Future<void>.delayed(Duration.zero);
    owner = 'B';
    await bouquet.activateOwner(owner);
    expect(bouquet.state.quantities, isEmpty);
    bouquet.incrementQuantity('flower-b');
    owner = 'A';
    await bouquet.activateOwner(owner);
    expect(bouquet.state.quantities, {'flower-a': 1});
    await bouquet.close();
  });

  test('legacy unowned bouquet selection is quarantined', () async {
    TestHarness.seedPreferences({AppPrefKeys.bouquetQuantities: '{"f1":2}'});
    final bouquet = BouquetCubit(ownerProvider: () => 'A');
    await bouquet.init();
    expect(bouquet.state.quantities, isEmpty);
    expect(
      await AppPrefs.instance.getString(
        AppPrefKeys.quarantinedLegacyBouquetQuantities,
      ),
      '{"f1":2}',
    );
    await bouquet.close();
  });

  test(
    'verified receipt write permits retirement; failures retain fingerprint',
    () async {
      final prefs = _IntentPrefs();
      final store = CheckoutIntentStore(
        prefs: prefs,
        uuidGenerator: () => '11111111-1111-4111-8111-111111111111',
      );
      var intent = await store.getOrCreate('A');
      intent = await store.markAttempted(intent, 'request-fingerprint');
      final receipt = CompletedCheckoutReceipt(
        userId: 'A',
        intentId: intent.id,
        idempotencyKey: intent.key,
        orderId: 'order-a',
        orderCode: 'A-1',
        total: 100,
        paymentMethod: 'card',
      );

      prefs.failReceiptWrite = true;
      expect(await store.saveReceipt(receipt), isFalse);
      final unresolved = await store.getOrCreate('A');
      expect(unresolved.unresolvedRequestFingerprint, 'request-fingerprint');

      prefs.failReceiptWrite = false;
      prefs.mismatchReceiptRead = true;
      expect(await store.saveReceipt(receipt), isFalse);
      prefs.mismatchReceiptRead = false;
      expect(await store.saveReceipt(receipt), isTrue);
      expect(await store.readReceipt('A'), isNotNull);
      expect(await store.markCompleted(intent), isTrue);
      expect(
        (await store.getOrCreate('A')).unresolvedRequestFingerprint,
        isNull,
      );
    },
  );
}

class _IntentPrefs implements CheckoutIntentPreferences {
  final Map<String, String> values = <String, String>{};
  bool failReceiptWrite = false;
  bool mismatchReceiptRead = false;

  @override
  Future<String?> getString(String key) async {
    final value = values[key];
    if (mismatchReceiptRead &&
        key.contains('checkout_receipt_') &&
        value != null) {
      final decoded = jsonDecode(value) as Map<String, dynamic>;
      decoded['order_code'] = 'OTHER';
      return jsonEncode(decoded);
    }
    return value;
  }

  @override
  Future<bool> saveString(String key, String value) async {
    if (failReceiptWrite && key.contains('checkout_receipt_')) return false;
    values[key] = value;
    return true;
  }

  @override
  Future<bool> remove(String key) async => values.remove(key) != null;
}
