// The production PostgREST dependency provides the HTTP types used for its
// controllable transport in this focused request-binding test.
// ignore_for_file: depend_on_referenced_packages

import 'dart:async';
import 'dart:convert';

import 'package:ORCHID/core/supabase_config.dart';
import 'package:ORCHID/features/cart/cubit/cart_cubit.dart';
import 'package:ORCHID/features/cart/models/cart_item.dart';
import 'package:ORCHID/features/catalog/cubit/catalog_cubit.dart';
import 'package:ORCHID/features/catalog/cubit/catalog_state.dart';
import 'package:ORCHID/features/checkout/cubit/checkout_cubit.dart';
import 'package:ORCHID/features/checkout/cubit/checkout_state.dart';
import 'package:ORCHID/features/checkout/data/checkout_intent_store.dart';
import 'package:ORCHID/features/checkout/data/checkout_rpc_client.dart';
import 'package:ORCHID/features/choose_flowers/models/flower_item.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'helpers/test_harness.dart';

const _productId = '22222222-2222-4222-8222-222222222222';
const _ownerA = 'user-a';
const _ownerB = 'user-b';

Session _session(String id, String token) => Session(
  accessToken: token,
  tokenType: 'bearer',
  expiresIn: 3600,
  user: User(
    id: id,
    appMetadata: const {},
    userMetadata: const {},
    aud: 'authenticated',
    createdAt: '2026-01-01T00:00:00Z',
  ),
);

void _seedProduct() {
  CatalogCubit.instance.seed(
    CatalogLoaded(
      flowers: const [
        FlowerItem(
          id: _productId,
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

Future<void> _prepare(CheckoutCubit checkout) async {
  await CartCubit.instance.activateOwner(_ownerA);
  CartCubit.instance.clearCart();
  CartCubit.instance.addItems(const [
    CartItem(id: _productId, name: 'Rose', price: 50, imagePath: ''),
  ]);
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

PostgrestClient _postgrestClient(http.Client httpClient) => PostgrestClient(
  'https://orchid-test.supabase.co/rest/v1',
  headers: const {'apikey': 'sb_publishable_unit_test_key'},
  schema: 'public',
  httpClient: httpClient,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    await TestHarness.boot();
    CheckoutCubit.debugCreateOrder = null;
    CartCubit.instance.clearCart();
    await CartCubit.instance.activateOwner(_ownerA);
    _seedProduct();
  });

  tearDown(() {
    CheckoutCubit.debugCreateOrder = null;
    CartCubit.instance.clearCart();
    TestHarness.tearDown();
  });

  test(
    'request remains bound to user A and persists receipt after switching to B',
    () async {
      final requestSeen = Completer<http.Request>();
      final releaseResponse = Completer<void>();
      var activeSession = _session(_ownerA, 'jwt-user-a');
      var rpcCount = 0;
      final transport = MockClient((request) async {
        rpcCount++;
        requestSeen.complete(request);
        await releaseResponse.future;
        return http.Response(
          jsonEncode({
            'order_id': 'order-a',
            'order_code': 'ORD-A',
            'total': 90,
          }),
          200,
          headers: const {'content-type': 'application/json'},
          request: request,
        );
      });
      final store = CheckoutIntentStore();
      final checkout = CheckoutCubit(
        intentStore: store,
        sessionProvider: () => activeSession,
        rpcClient: CheckoutRpcClient(
          clientFactory: () => _postgrestClient(transport),
        ),
      );
      await _prepare(checkout);

      final submission = checkout.submitOrder();
      final request = await requestSeen.future;
      activeSession = _session(_ownerB, 'jwt-user-b');
      expect(request.method, 'POST');
      expect(request.url.path, '/rest/v1/rpc/create_order');
      expect(request.headers['authorization'], 'Bearer jwt-user-a');
      expect(request.headers['apikey'], 'sb_publishable_unit_test_key');
      expect(request.headers['content-profile'], 'public');
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      expect(body['p_idempotency_key'], isA<String>());
      expect(body['p_payment_method'], 'cash');
      expect(body['p_delivery_address'], 'Cairo');
      expect(body['p_items'], hasLength(1));

      releaseResponse.complete();
      await expectLater(submission, throwsA(isA<CheckoutException>()));
      expect(
        checkout.lastOrderId,
        isNull,
        reason: 'user A response is not applied to user B',
      );
      expect(CartCubit.instance.items, isNotEmpty);
      final receipt = await store.readReceipt(_ownerA);
      expect(receipt?.orderId, 'order-a');

      activeSession = _session(_ownerA, 'jwt-user-a-new-session');
      final recovered = await checkout.submitOrder();
      expect(recovered.isRecovery, isTrue);
      expect(recovered.id, 'order-a');
      expect(
        rpcCount,
        1,
        reason: 'receipt recovery must not submit another order',
      );
      await checkout.acknowledgeOrderHandoff(recovered);
      expect(await store.readReceipt(_ownerA), isNull);

      await checkout.close();
      transport.close();
    },
  );

  test(
    'A card submission keeps its captured method when B selects Wallet in flight',
    () async {
      final requestSeen = Completer<http.Request>();
      final releaseResponse = Completer<void>();
      var activeSession = _session(_ownerA, 'jwt-user-a');
      final transport = MockClient((request) async {
        requestSeen.complete(request);
        await releaseResponse.future;
        return http.Response(
          jsonEncode({
            'order_id': 'order-a-card',
            'order_code': 'ORD-A-CARD',
            'total': 90,
          }),
          200,
          headers: const {'content-type': 'application/json'},
          request: request,
        );
      });
      final store = CheckoutIntentStore();
      final checkout = CheckoutCubit(
        intentStore: store,
        sessionProvider: () => activeSession,
        rpcClient: CheckoutRpcClient(
          clientFactory: () => _postgrestClient(transport),
        ),
      );
      await _prepare(checkout);
      checkout.setPaymentMethod('card');

      final submission = checkout.submitOrder();
      final request = await requestSeen.future;
      expect(
        (jsonDecode(request.body) as Map<String, dynamic>)['p_payment_method'],
        'card',
      );

      activeSession = _session(_ownerB, 'jwt-user-b');
      checkout.setPaymentMethod('wallet');
      expect(checkout.state.paymentMethod, 'wallet');
      releaseResponse.complete();
      await expectLater(submission, throwsA(isA<CheckoutException>()));

      final receipt = await store.readReceipt(_ownerA);
      expect(receipt?.paymentMethod, 'card');
      expect(receipt?.orderId, 'order-a-card');
      expect(checkout.state.paymentMethod, 'wallet');
      expect(checkout.state.lastOrderId, isNull);
      await checkout.close();
      transport.close();
    },
  );

  test(
    'sign-out during the request preserves the successful owner receipt',
    () async {
      final requestSeen = Completer<void>();
      final responseGate = Completer<void>();
      Session? activeSession = _session(_ownerA, 'jwt-user-a');
      final transport = MockClient((request) async {
        requestSeen.complete();
        await responseGate.future;
        return http.Response(
          jsonEncode({
            'order_id': 'order-signout',
            'order_code': 'ORD-S',
            'total': 90,
          }),
          200,
          headers: const {'content-type': 'application/json'},
          request: request,
        );
      });
      final store = CheckoutIntentStore();
      final checkout = CheckoutCubit(
        intentStore: store,
        sessionProvider: () => activeSession,
        rpcClient: CheckoutRpcClient(
          clientFactory: () => _postgrestClient(transport),
        ),
      );
      await _prepare(checkout);

      final submission = checkout.submitOrder();
      await requestSeen.future;
      activeSession = null;
      responseGate.complete();
      await expectLater(submission, throwsA(isA<CheckoutException>()));
      expect((await store.readReceipt(_ownerA))?.orderId, 'order-signout');
      expect(checkout.lastOrderId, isNull);

      await checkout.close();
      transport.close();
    },
  );

  test(
    'rejected captured token never substitutes the later user token',
    () async {
      final seen = Completer<http.Request>();
      var activeToken = 'jwt-user-a';
      final transport = MockClient((request) async {
        seen.complete(request);
        return http.Response(
          jsonEncode({'message': 'invalid JWT', 'code': 'PGRST301'}),
          401,
          headers: const {'content-type': 'application/json'},
          request: request,
        );
      });
      final rpc = CheckoutRpcClient(
        clientFactory: () => _postgrestClient(transport),
      );
      final pending = rpc.createOrder(
        session: _session(_ownerA, 'expired-jwt-a'),
        expectedOwnerId: _ownerA,
        params: const {'p_idempotency_key': 'intent-a'},
      );
      activeToken = 'jwt-user-b';
      final request = await seen.future;
      expect(request.headers['authorization'], 'Bearer expired-jwt-a');
      expect(request.headers['authorization'], isNot('Bearer $activeToken'));
      await expectLater(pending, throwsA(isA<PostgrestException>()));
      transport.close();
    },
  );

  test(
    'ambiguous timeout makes one RPC attempt and retains the intent fingerprint',
    () async {
      var calls = 0;
      var session = _session(_ownerA, 'jwt-user-a');
      final transport = MockClient((request) async {
        calls++;
        expect(request.headers['authorization'], 'Bearer jwt-user-a');
        session = _session(_ownerB, 'jwt-user-b');
        throw TimeoutException('ambiguous response');
      });
      final store = CheckoutIntentStore();
      final checkout = CheckoutCubit(
        intentStore: store,
        sessionProvider: () => session,
        rpcClient: CheckoutRpcClient(
          clientFactory: () => _postgrestClient(transport),
        ),
      );
      await _prepare(checkout);

      await expectLater(
        checkout.submitOrder(),
        throwsA(isA<CheckoutException>()),
      );
      expect(calls, 1);
      expect(
        (await store.getOrCreate(_ownerA)).unresolvedRequestFingerprint,
        isNotNull,
      );
      session = _session(_ownerB, 'jwt-user-b');
      expect(calls, 1, reason: 'no automatic retry is initiated after timeout');

      await checkout.close();
      transport.close();
    },
  );

  test('intent owner mismatch is rejected before an RPC can be sent', () async {
    var calls = 0;
    final transport = MockClient((request) async {
      calls++;
      return http.Response('{}', 200, request: request);
    });
    final rpc = CheckoutRpcClient(
      clientFactory: () => _postgrestClient(transport),
    );
    await expectLater(
      rpc.createOrder(
        session: _session(_ownerB, 'jwt-user-b'),
        expectedOwnerId: _ownerA,
        params: const {},
      ),
      throwsA(isA<CheckoutRpcIdentityException>()),
    );
    expect(calls, 0);
    transport.close();
    expect(OrchidSupabaseConfig.url, contains('supabase.co'));
  });
}
