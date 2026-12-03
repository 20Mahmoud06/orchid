import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../../core/app_keys.dart';
import '../../../core/storage/local_storage.dart';
import '../../../features/auth/cubit/auth_cubit.dart';
import '../../../features/cart/cubit/cart_cubit.dart';
import '../../../features/cart/models/cart_item.dart';
import '../../../features/catalog/cubit/catalog_cubit.dart';
import '../../bouquet/cubit/bouquet_cubit.dart';
import '../../bouquet/utils/bouquet_naming.dart';
import '../data/custom_bouquet_pricing.dart';
import '../data/checkout_intent_store.dart';
import '../data/checkout_rpc_client.dart';
import 'checkout_state.dart';

/// Raised when an order cannot be placed; [message] is safe to show to the
/// user.
class CheckoutException implements Exception {
  CheckoutException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// One line of the order being placed, in the shape the order summary renders:
/// a photo, a name, the composition/message and the line price.
class CheckoutLineItem {
  const CheckoutLineItem({
    required this.name,
    required this.image,
    required this.description,
    required this.price,
    required this.quantity,
  });

  final String name;
  final String image;
  final String description;
  final int price;
  final int quantity;
}

/// One line of the current draft, shared by the order summary
/// ([CheckoutLineItem]) and the persisted `order_items` rows.
class _CheckoutDraftItem {
  const _CheckoutDraftItem({
    required this.name,
    required this.image,
    required this.description,
    required this.unitPrice,
    required this.quantity,
    required this.itemType,
    this.productId,
    this.customComponents,
  });

  final String name;
  final String image;
  final String description;
  final int unitPrice;
  final int quantity;
  final String itemType;
  final String? productId;
  final Map<String, dynamic>? customComponents;

  int get linePrice => unitPrice * quantity;
}

/// Shared order data collected across the checkout flow, and the single
/// place that writes an order into the same `orders` / `order_items` tables
/// the admin dashboard reads.
class CheckoutCubit extends Cubit<CheckoutState> {
  CheckoutCubit({
    CheckoutIntentStore? intentStore,
    CheckoutRpcClient? rpcClient,
    Session? Function()? sessionProvider,
    String Function()? ownerIdProvider,
  }) : _intentStore = intentStore ?? CheckoutIntentStore(),
       _rpcClient = rpcClient ?? CheckoutRpcClient(),
       _sessionProvider =
           sessionProvider ??
           (() => Supabase.instance.client.auth.currentSession),
       _ownerIdProvider =
           ownerIdProvider ??
           (() =>
               sessionProvider?.call()?.user.id ??
               Supabase.instance.client.auth.currentSession?.user.id ??
               'anonymous_checkout'),
       super(const CheckoutState()) {
    _activeOwnerId = _checkoutOwnerId;
    unawaited(_restoreInitialDraft(_activeOwnerId));
    if (sessionProvider == null && ownerIdProvider == null) {
      _authSubscription = Supabase.instance.client.auth.onAuthStateChange
          .listen(
            (event) => _activateDraftOwner(
              event.session?.user.id ?? 'anonymous_checkout',
            ),
          );
    }
  }

  static final CheckoutCubit instance = CheckoutCubit();

  @visibleForTesting
  static Future<Object?> Function(Map<String, dynamic> params)?
  debugCreateOrder;

  @visibleForTesting
  static Future<void> Function()? debugRefreshCatalog;

  final CheckoutIntentStore _intentStore;
  final CheckoutRpcClient _rpcClient;
  final Session? Function() _sessionProvider;
  final String Function() _ownerIdProvider;
  CheckoutIntent? _intent;
  Future<CheckoutIntent>? _intentFuture;
  String? _intentOwnerId;
  Future<PlacedOrder>? _submission;
  late String _activeOwnerId;
  StreamSubscription<AuthState>? _authSubscription;
  final Map<String, CheckoutState> _draftsByOwner = <String, CheckoutState>{};
  final Map<String, Future<void>> _draftWrites = <String, Future<void>>{};
  bool _draftDirtyDuringLoad = false;

  static const int deliveryFee = 30;
  static const int serviceFee = 10;

  static const List<String> _weekdays = [
    'Monday',
    'Tuesday',
    'Wednesday',
    'Thursday',
    'Friday',
    'Saturday',
    'Sunday',
  ];
  static const List<String> _months = [
    'January',
    'February',
    'March',
    'April',
    'May',
    'June',
    'July',
    'August',
    'September',
    'October',
    'November',
    'December',
  ];

  bool get hasMessage => state.hasMessage;

  String get messageText => state.messageText;

  String get fullName => state.fullName;

  String get phone => state.phone;

  String get whatsapp => state.whatsapp;

  String get location => state.location;

  String get notes => state.notes;

  CheckoutSource get source => state.source;

  String? get lastOrderCode => state.lastOrderCode;

  String? get lastOrderId => state.lastOrderId;

  /// Next-day delivery slot; the same value is stored on the order row so
  /// the admin can display it.
  static DateTime get deliverySlot {
    final now = DateTime.now();
    return DateTime(now.year, now.month, now.day + 1, 10);
  }

  String get deliveryDate {
    final slot = deliverySlot;
    return '${_weekdays[slot.weekday - 1]}, '
        '${slot.day} ${_months[slot.month - 1]} ${slot.year}';
  }

  String get deliveryTime => 'between 10 a.m. to 2 p.m.';

  String get deliveryDateTimeText => '$deliveryDate\n$deliveryTime';

  /// Subtotal of what is being checked out: the saved cart for cart
  /// checkout, the live bouquet builder for the direct flow.
  ///
  /// Read from the same draft lines that are sent to `create_order`, so a
  /// custom bouquet is shown (and confirmed on the wallet screen) at the price
  /// the backend will actually charge.
  int get bouquetPrice =>
      _draftItems.fold<int>(0, (sum, item) => sum + item.linePrice);

  int get totalPrice => bouquetPrice + deliveryFee + serviceFee;

  /// Structured checkout lines (photo, name, composition, line price) so the
  /// order summary can draw one card per item instead of a single card.
  List<CheckoutLineItem> get checkoutItems => [
    for (final item in _draftItems)
      CheckoutLineItem(
        name: item.name,
        image: item.image,
        description: item.description,
        price: item.linePrice,
        quantity: item.quantity,
      ),
  ];

  String _cartItemDescription(CartItem item) {
    final message = item.message?.trim();
    if (item.isCustomBouquet) {
      final composition = item.components!
          .map((c) => '${c.quantity} ${c.name.toLowerCase()}')
          .join(', ');
      return (message != null && message.isNotEmpty)
          ? '$composition — $message'
          : composition;
    }
    return message ?? '';
  }

  /// The current draft (saved cart or live bouquet builder) as neutral lines
  /// that both the order summary and the `order_items` rows are derived from.
  List<_CheckoutDraftItem> get _draftItems {
    if (state.source == CheckoutSource.cart) {
      final items = <_CheckoutDraftItem>[];
      for (final item in CartCubit.instance.items) {
        final message = item.message?.trim();
        // Custom bouquets are repriced from the live catalog: the stored line
        // price is only a snapshot (inspiration bouquets keep the prices that
        // were current when they were curated) and the server rejects any
        // mismatch with `price changed while you were shopping`.
        final customComponents = item.isCustomBouquet
            ? CustomBouquetPricing.atCatalogPrices(item.components!)
            : null;
        final trustedUnitPrice = customComponents == null
            ? CustomBouquetPricing.productPrice(item.id) ?? item.price
            : CustomBouquetPricing.total(customComponents) ?? item.price;
        final components = <String, dynamic>{
          if (message != null && message.isNotEmpty) 'message': message,
          if (customComponents != null)
            'description': item.components!
                .map((c) => '${c.quantity} ${c.name.toLowerCase()}')
                .join(', '),
          if (customComponents != null)
            'flowers': [
              for (final component in customComponents)
                {
                  'product_id': component.productId,
                  'name': component.name,
                  'quantity': component.quantity,
                  'unit_price': component.unitPrice,
                  if (component.imagePath != null &&
                      component.imagePath!.isNotEmpty)
                    'image_path': component.imagePath,
                },
            ],
        };
        items.add(
          _CheckoutDraftItem(
            name: item.displayName,
            image: item.displayImagePath,
            description: _cartItemDescription(item),
            unitPrice: trustedUnitPrice,
            quantity: item.quantity,
            itemType: item.isCustomBouquet
                ? _customBouquetType
                : _productType(item.id),
            productId: _uuidOrNull(item.id),
            customComponents: components.isEmpty ? null : components,
          ),
        );
      }
      return items;
    }

    final bouquet = BouquetCubit.instance;
    final items = <_CheckoutDraftItem>[];

    final flowers = bouquet.selectedFlowers;
    if (flowers.isNotEmpty) {
      final flowerSubtotal = flowers.fold<int>(
        0,
        (sum, flower) => sum + flower.price * bouquet.getQuantity(flower.id),
      );
      final totalFlowerCount = flowers.fold<int>(
        0,
        (sum, flower) => sum + bouquet.getQuantity(flower.id),
      );
      final singleFlower = BouquetNaming.singleFlower(
        flowers.map(
          (flower) => BouquetFlowerLine(
            name: flower.name,
            productId: flower.id,
            imagePath: flower.imagePath,
          ),
        ),
      );
      items.add(
        _CheckoutDraftItem(
          name: singleFlower == null
              ? 'Custom Bouquet'
              : BouquetNaming.flowerTitle(
                  singleFlower.name,
                  quantity: totalFlowerCount,
                ),
          image: singleFlower == null
              ? flowers.first.imagePath
              : BouquetNaming.singleFlowerImage(
                  productId: singleFlower.productId,
                  name: singleFlower.name,
                  storedImage: singleFlower.imagePath,
                  fallback: flowers.first.imagePath,
                ),
          description: bouquet.descriptionText,
          unitPrice: flowerSubtotal,
          quantity: 1,
          itemType: _customBouquetType,
          customComponents: {
            'description': bouquet.descriptionText,
            'flowers': [
              for (final flower in flowers)
                {
                  'product_id': flower.id,
                  'name': flower.name,
                  'quantity': bouquet.getQuantity(flower.id),
                  'unit_price': flower.price,
                  if (flower.imagePath.isNotEmpty)
                    'image_path': flower.imagePath,
                },
            ],
          },
        ),
      );
    }

    for (final ready in bouquet.selectedReadyBouquets) {
      final quantity = bouquet.getQuantity(ready.id);
      items.add(
        _CheckoutDraftItem(
          name: ready.name,
          image: ready.imagePath,
          description: '',
          unitPrice: ready.price,
          quantity: quantity,
          itemType: _bouquetType,
          productId: ready.id,
        ),
      );
    }

    return items;
  }

  void setMessage({required bool hasMessage, required String text}) {
    _syncOwner();
    _emitDraft(
      state.copyWith(hasMessage: hasMessage, messageText: text.trim()),
    );
  }

  void setDeliveryDetails({
    required String fullName,
    required String phone,
    required String whatsapp,
    required String location,
    required String notes,
  }) {
    _syncOwner();
    _emitDraft(
      state.copyWith(
        fullName: fullName.trim(),
        phone: phone.trim(),
        whatsapp: whatsapp.trim(),
        location: location.trim(),
        notes: notes.trim(),
      ),
    );
  }

  /// Marks which items the payment screen should turn into an order.
  /// Called before navigating to the payment screen.
  void beginCheckout(CheckoutSource source) {
    _syncOwner();
    _emitDraft(state.copyWith(source: source));
  }

  void setPaymentMethod(String method) {
    _syncOwner();
    _emitDraft(state.copyWith(paymentMethod: method));
  }

  /// Restores the confirmed order details after returning from Paymob.
  void restoreConfirmedOrder({
    required String orderId,
    required String orderCode,
    String? ownerId,
  }) {
    _syncOwner();
    if (ownerId != null && !ownsCurrentSession(ownerId)) return;
    _emitDraft(state.copyWith(lastOrderId: orderId, lastOrderCode: orderCode));
  }

  /// Inserts the order and its items into Supabase, then clears the draft
  /// (bouquet selection and, for cart checkout, the cart).
  ///
  /// Throws [CheckoutException] with a user-readable message on failure.
  Future<PlacedOrder> submitOrder() {
    _syncOwner();
    final current = _submission;
    if (current != null) return current;
    final userId = _checkoutOwnerId;
    late final Future<PlacedOrder> shared;
    shared = _intentStore
        .runExclusive(userId, () => _submitOrder(expectedOwnerId: userId))
        .catchError((Object error) {
          if (error is CheckoutIntentCoordinationException) {
            throw CheckoutException(
              'Another checkout is already being submitted. Check your orders before trying again.',
            );
          }
          throw error;
        })
        .whenComplete(() {
          if (identical(_submission, shared)) _submission = null;
        });
    _submission = shared;
    return shared;
  }

  String get _checkoutOwnerId => _ownerIdProvider();

  bool ownsCurrentSession(String ownerId) => _checkoutOwnerId == ownerId;

  void _syncOwner() {
    final owner = _checkoutOwnerId;
    if (owner != _activeOwnerId) unawaited(_activateDraftOwner(owner));
  }

  Future<void> _restoreInitialDraft(String owner) async {
    try {
      final raw = await AppPrefs.instance.getString(
        AppPrefKeys.checkoutDraft(owner),
      );
      if (_activeOwnerId != owner || _draftDirtyDuringLoad || raw == null)
        return;
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return;
      final restored = _decodeCheckoutDraft(decoded);
      _draftsByOwner[owner] = restored;
      emit(restored);
    } catch (_) {
      // Corrupt owner-scoped data fails closed to an empty checkout draft.
    }
  }

  Future<void> _activateDraftOwner(String owner) async {
    if (owner == _activeOwnerId) return;
    _queueDraftWrite(_activeOwnerId, state);
    _activeOwnerId = owner;
    _intent = null;
    _intentFuture = null;
    _intentOwnerId = null;
    _submission = null;
    _draftDirtyDuringLoad = false;
    emit(_draftsByOwner[owner] ?? const CheckoutState());
    try {
      final raw = await AppPrefs.instance.getString(
        AppPrefKeys.checkoutDraft(owner),
      );
      if (_activeOwnerId != owner || _draftDirtyDuringLoad || raw == null)
        return;
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return;
      final restored = _decodeCheckoutDraft(decoded);
      _draftsByOwner[owner] = restored;
      emit(restored);
    } catch (_) {
      // Corrupt owner-scoped data fails closed to an empty checkout draft.
    }
  }

  CheckoutState _decodeCheckoutDraft(Map decoded) => CheckoutState(
    hasMessage: decoded['has_message'] == true,
    messageText: decoded['message_text'] as String? ?? '',
    fullName: decoded['full_name'] as String? ?? '',
    phone: decoded['phone'] as String? ?? '',
    whatsapp: decoded['whatsapp'] as String? ?? '',
    location: decoded['location'] as String? ?? '',
    notes: decoded['notes'] as String? ?? '',
    source: decoded['source'] == 'cart'
        ? CheckoutSource.cart
        : CheckoutSource.bouquet,
    paymentMethod: decoded['payment_method'] as String? ?? 'cash',
    lastOrderCode: decoded['last_order_code'] as String?,
    lastOrderId: decoded['last_order_id'] as String?,
  );

  void _emitDraft(CheckoutState next) {
    _syncOwner();
    _draftDirtyDuringLoad = true;
    _draftsByOwner[_activeOwnerId] = next;
    emit(next);
    _queueDraftWrite(_activeOwnerId, next);
  }

  void _queueDraftWrite(String owner, CheckoutState draft) {
    final payload = jsonEncode(<String, Object?>{
      'has_message': draft.hasMessage,
      'message_text': draft.messageText,
      'full_name': draft.fullName,
      'phone': draft.phone,
      'whatsapp': draft.whatsapp,
      'location': draft.location,
      'notes': draft.notes,
      'source': draft.source.name,
      'payment_method': draft.paymentMethod,
      'last_order_code': draft.lastOrderCode,
      'last_order_id': draft.lastOrderId,
    });
    final previous = _draftWrites[owner] ?? Future<void>.value();
    _draftWrites[owner] = previous
        .then((_) async {
          await AppPrefs.instance.saveString(
            AppPrefKeys.checkoutDraft(owner),
            payload,
          );
        })
        .catchError((Object _) {});
  }

  @override
  Future<void> close() async {
    await _authSubscription?.cancel();
    return super.close();
  }

  Future<PlacedOrder> _submitOrder({required String expectedOwnerId}) async {
    if (CartCubit.instance.ownerId != expectedOwnerId) {
      throw CheckoutException(
        'Your account is still switching. Wait a moment, then review your cart again.',
      );
    }
    final rpc = debugCreateOrder;
    if (_sessionProvider() == null && rpc == null) {
      throw CheckoutException('Please sign in to place an order');
    }

    final recoveredReceipt = await _intentStore.readReceipt(expectedOwnerId);
    if (recoveredReceipt != null) {
      if (_checkoutOwnerId != expectedOwnerId) {
        throw CheckoutException(
          'Your account changed during checkout. Sign back in to recover the completed order.',
        );
      }
      if (!await _intentStore.retireReceiptIntent(recoveredReceipt)) {
        throw CheckoutException(
          'The completed order is safe, but checkout cleanup is still pending. Retry recovery before starting another order.',
        );
      }
      if (_checkoutOwnerId != expectedOwnerId) {
        throw CheckoutException(
          'Your account changed during checkout. Sign back in to recover the completed order.',
        );
      }
      restoreConfirmedOrder(
        orderId: recoveredReceipt.orderId,
        orderCode: recoveredReceipt.orderCode,
      );
      return PlacedOrder(
        id: recoveredReceipt.orderId,
        code: recoveredReceipt.orderCode,
        total: recoveredReceipt.total,
        paymentMethod: recoveredReceipt.paymentMethod,
        ownerId: recoveredReceipt.userId,
        receipt: recoveredReceipt,
        isRecovery: true,
      );
    }

    final items = buildItems();
    if (items.isEmpty) {
      throw CheckoutException(
        state.source == CheckoutSource.cart
            ? 'Your cart is empty'
            : 'Your bouquet is empty',
      );
    }

    // Ensure a delivery address exists, falling back to profile address if needed.
    var deliveryAddress = state.location.trim();
    if (deliveryAddress.isEmpty) {
      final profileAddress = AuthCubit.instance.userProfile?.address?.trim();
      if (profileAddress != null && profileAddress.isNotEmpty) {
        deliveryAddress = profileAddress;
        _emitDraft(state.copyWith(location: deliveryAddress));
      } else {
        throw CheckoutException(
          'Please provide your delivery address before placing an order.',
        );
      }
    }

    final slot = deliverySlot.toUtc();
    final source = state.source;
    final submittedPaymentMethod = state.paymentMethod;
    final params = <String, dynamic>{
      'p_message': state.hasMessage && state.messageText.isNotEmpty
          ? state.messageText
          : null,
      'p_notes': state.notes.isEmpty ? null : state.notes,
      'p_delivery_address': deliveryAddress,
      'p_delivery_date': slot.toIso8601String(),
      'p_order_time': slot.toIso8601String(),
      'p_payment_method': submittedPaymentMethod,
      'p_items': items,
    };

    try {
      if (_checkoutOwnerId != expectedOwnerId) {
        throw CheckoutException(
          'Your account changed during checkout. Check your orders before trying again.',
        );
      }
      final intent = await _ensureIntent();
      final requestFingerprint = sha256
          .convert(utf8.encode(_canonicalJson(params)))
          .toString();
      final previousRequest = intent.unresolvedRequestFingerprint;
      if (previousRequest != null && previousRequest != requestFingerprint) {
        throw CheckoutException(
          'A previous checkout attempt may still have completed. Restore the same cart and checkout details, or check order history before trying again.',
        );
      }
      final attempted = await _intentStore.markAttempted(
        intent,
        requestFingerprint,
      );
      _intent = attempted;

      // The database reprices every line from the trusted product table,
      // validates custom-bouquet components, generates the order code and
      // returns the authoritative total. The client cannot choose any of them.
      final payload = <String, dynamic>{
        ...params,
        'p_idempotency_key': attempted.key,
      };
      if (_checkoutOwnerId != expectedOwnerId ||
          attempted.userId != expectedOwnerId) {
        throw CheckoutException(
          'Your account changed during checkout. Check your orders before trying again.',
        );
      }
      final Session? capturedSession;
      if (rpc == null) {
        capturedSession = _sessionProvider();
        if (capturedSession == null ||
            capturedSession.user.id != expectedOwnerId) {
          throw CheckoutException(
            'Your account changed during checkout. Check your orders before trying again.',
          );
        }
      } else {
        capturedSession = null;
      }
      final raw = rpc != null
          ? await rpc(payload)
          : await _rpcClient.createOrder(
              session: capturedSession!,
              expectedOwnerId: attempted.userId,
              params: payload,
            );

      if (raw is! Map) {
        throw CheckoutException(
          'Could not place your order. Please try again.',
        );
      }

      final data = Map<String, dynamic>.from(raw);
      final orderId = data['order_id'] as String?;
      final code = data['order_code'] as String?;
      final total = ((data['total'] as num?) ?? 0).round();
      if (orderId == null ||
          orderId.isEmpty ||
          code == null ||
          code.isEmpty ||
          total <= 0) {
        throw CheckoutException(
          'Could not place your order. Please try again.',
        );
      }

      final placed = PlacedOrder(
        id: orderId,
        code: code,
        total: total,
        paymentMethod: submittedPaymentMethod,
        ownerId: expectedOwnerId,
      );
      final receipt = rpc == null
          ? CompletedCheckoutReceipt(
              userId: attempted.userId,
              intentId: attempted.id,
              idempotencyKey: attempted.key,
              orderId: orderId,
              orderCode: code,
              total: total,
              paymentMethod: submittedPaymentMethod,
            )
          : null;
      if (receipt != null) {
        if (!await _intentStore.saveReceipt(receipt)) {
          throw CheckoutException(
            'Your order was created, but its recovery receipt could not be saved. Check order history before trying again.',
          );
        }
        if (_checkoutOwnerId != expectedOwnerId) {
          throw CheckoutException(
            'Your order was created. Your account changed, so sign back in to recover it.',
          );
        }
      }
      if (!await _intentStore.markCompleted(attempted)) {
        throw CheckoutException(
          'Your order was created, but this browser could not safely finish checkout cleanup. Retry the same checkout to recover the order.',
        );
      }
      _intent = null;
      _intentFuture = null;
      _intentOwnerId = null;
      if (_checkoutOwnerId != expectedOwnerId) {
        if (receipt == null) {
          throw CheckoutException(
            'Your account changed during checkout. Check your orders before trying again.',
          );
        }
        throw CheckoutException(
          'Your order was created. Your account changed, so sign back in to recover it.',
        );
      }
      _resetDraft(
        lastOrderId: orderId,
        lastOrderCode: code,
        clearCart: source == CheckoutSource.cart,
      );
      return placed.copyWith(receipt: receipt);
    } on CheckoutException {
      rethrow;
    } on PostgrestException catch (error) {
      final intent = _intent;
      if (intent != null && _isDefinitiveCreateOrderRejection(error)) {
        _intent = await _intentStore.markRejected(intent);
      }
      debugPrint(
        'Checkout create_order RPC exception: [${error.code}] ${error.message}',
      );
      if (_isDefinitiveCreateOrderRejection(error) &&
          error.message.toLowerCase().contains('price changed')) {
        throw CheckoutException(await _messageAfterPriceChange());
      }
      throw CheckoutException(_checkoutMessage(error.message));
    } catch (e) {
      debugPrint('Checkout unexpected error: $e');
      throw CheckoutException(
        'Could not place your order. Check your connection and try again.',
      );
    }
  }

  Future<bool> acknowledgeOrderHandoff(PlacedOrder order) async {
    final receipt = order.receipt;
    if (receipt == null || _checkoutOwnerId != order.ownerId) return false;
    final removed = await _intentStore.removeReceipt(receipt);
    if (!ownsCurrentSession(order.ownerId)) {
      if (removed) await _intentStore.saveReceipt(receipt);
      return false;
    }
    return removed;
  }

  Future<bool> acknowledgeReceiptForOrder({
    required String ownerId,
    required String orderId,
  }) async {
    if (!ownsCurrentSession(ownerId)) return false;
    final receipt = await _intentStore.readReceipt(ownerId);
    if (receipt == null ||
        receipt.orderId != orderId ||
        !ownsCurrentSession(ownerId)) {
      return false;
    }
    final removed = await _intentStore.removeReceipt(receipt);
    if (!ownsCurrentSession(ownerId)) {
      if (removed) await _intentStore.saveReceipt(receipt);
      return false;
    }
    return removed;
  }

  Future<CheckoutIntent> _ensureIntent() {
    final ownerId = _checkoutOwnerId;
    if (_intentOwnerId != ownerId) {
      _intent = null;
      _intentFuture = null;
      _intentOwnerId = ownerId;
    }
    final cached = _intent;
    if (cached != null && cached.userId == ownerId) {
      return Future<CheckoutIntent>.value(cached);
    }
    final pending = _intentFuture;
    if (pending != null) return pending;

    final loading = _intentStore.getOrCreate(ownerId);
    late final Future<CheckoutIntent> tracked;
    tracked = loading.then(
      (intent) {
        if (_intentOwnerId == ownerId) _intent = intent;
        return intent;
      },
      onError: (Object error, StackTrace stackTrace) {
        if (identical(_intentFuture, tracked)) _intentFuture = null;
        Error.throwWithStackTrace(error, stackTrace);
      },
    );
    _intentFuture = tracked;
    return tracked;
  }

  Future<String> _messageAfterPriceChange() async {
    try {
      final refresh = debugRefreshCatalog;
      if (refresh != null) {
        await refresh();
      } else {
        await CatalogCubit.instance.load(force: true);
      }
    } catch (_) {
      return _priceChangeNotRefreshed;
    }
    if (!CatalogCubit.instance.isLoaded ||
        CatalogCubit.instance.error != null) {
      return _priceChangeNotRefreshed;
    }
    return 'Prices changed while you were shopping. Your cart now shows the '
        'current prices — check the updated total, then confirm the order '
        'again.';
  }

  static const String _priceChangeNotRefreshed =
      'Prices changed while you were shopping, but the latest prices could '
      'not be loaded. Check your connection, then review your cart and try '
      'again.';

  bool _isDefinitiveCreateOrderRejection(PostgrestException error) {
    final message = error.message.trim().toLowerCase();
    if (error.code == '42501') return message == 'authentication required';
    if (error.code == 'P0001') {
      return message == 'could not allocate an order code';
    }
    if (error.code != '22023') return false;
    return const <String>{
      'payment method is invalid',
      'delivery date is required',
      'delivery date is invalid',
      'delivery address is required',
      'order items are invalid',
      'order item is invalid',
      'order item quantity is invalid',
      'order item product is invalid',
      'item is no longer available',
      'price changed while you were shopping',
      'custom bouquet is invalid',
      'custom bouquet quantity is invalid',
      'custom bouquet component is invalid',
      'custom bouquet flower is no longer available',
      'custom bouquet has too many flowers',
    }.contains(message);
  }

  String _checkoutMessage(String rawMessage) {
    final message = rawMessage.toLowerCase();
    if (message.contains('price changed')) {
      return 'Prices changed while you were shopping. Please review your '
          'cart and place the order again.';
    }
    if (message.contains('no longer available')) {
      return 'One of the items is no longer available. Please review your '
          'cart and try again.';
    }
    if (message.contains('custom bouquet')) {
      return 'Your custom bouquet could not be validated. Please rebuild it '
          'and try again.';
    }
    if (message.contains('delivery address is required') ||
        message.contains('delivery address is invalid') ||
        message.contains('delivery_address')) {
      return 'Please enter a valid delivery address and try again.';
    }
    if (message.contains('delivery date is required') ||
        message.contains('delivery date is invalid') ||
        message.contains('delivery_date')) {
      return 'Please choose a valid delivery date and try again.';
    }
    if (message.contains('authentication') ||
        message.contains('jwt') ||
        message.contains('sign in')) {
      return 'Please sign in to place an order';
    }
    if (message.contains('permission') ||
        message.contains('policy') ||
        message.contains('42501')) {
      return 'You do not have permission to place this order. Please sign in again.';
    }
    if (message.contains('could not find the function') ||
        message.contains('schema cache')) {
      return 'Order creation service is not installed on the database. Please apply the latest database migration.';
    }
    return 'Could not place your order. Check your connection and try again.';
  }

  /// Builds the `order_items` rows for the current draft. Exposed for tests;
  /// production code goes through [submitOrder].
  ///
  /// `image_snapshot` is NOT NULL in the orders schema, so the raw path is
  /// always stored: a public URL, a bundled asset path, or '' — the admin and
  /// the app both render a floral placeholder for the latter two.
  @visibleForTesting
  List<Map<String, dynamic>> buildItems() => [
    for (final item in _draftItems)
      {
        'item_type': item.itemType,
        'product_id': item.productId,
        'name_snapshot': item.name,
        'image_snapshot': item.image,
        'price_snapshot': item.unitPrice,
        'quantity': item.quantity,
        'custom_components': item.customComponents,
      },
  ];

  /// Cart item ids only become `order_items.product_id` when they really
  /// are a product UUID — custom bouquet entries use local ids.
  static final RegExp _uuidPattern = RegExp(
    r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-'
    r'[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
  );

  String? _uuidOrNull(String id) => _uuidPattern.hasMatch(id) ? id : null;

  /// The database validates the client hint against its authoritative product
  /// data before writing it.
  static const String _bouquetType = 'ready_bouquet';
  static const String _customBouquetType = 'custom_bouquet';
  static const String _flowerType = 'flower';

  /// Canonical form is used only to protect unresolved retries from changed
  /// input. It never determines the idempotency key.
  static String _canonicalJson(Object? value) {
    if (value is Map) {
      final keys = value.keys.map((key) => key.toString()).toList()..sort();
      return '{${keys.map((key) => '${jsonEncode(key)}:${_canonicalJson(value[key])}').join(',')}}';
    }
    if (value is List) {
      return '[${value.map(_canonicalJson).join(',')}]';
    }
    return jsonEncode(value);
  }

  /// Plain cart products keep their catalog type when known, falling back to
  /// `flower` — both are valid values either way.
  String _productType(String productId) {
    final isBouquet = CatalogCubit.instance.bouquets.any(
      (bouquet) => bouquet.id == productId,
    );
    return isBouquet ? _bouquetType : _flowerType;
  }

  void _resetDraft({
    required String lastOrderId,
    required String lastOrderCode,
    required bool clearCart,
  }) {
    BouquetCubit.instance.clear();
    if (clearCart) {
      CartCubit.instance.clearCart();
    }
    _emitDraft(
      CheckoutState(lastOrderId: lastOrderId, lastOrderCode: lastOrderCode),
    );
  }
}

/// A just-created order, returned so card checkout can create its Paymob
/// attempt without rebuilding the draft (which is cleared after insertion).
class PlacedOrder {
  const PlacedOrder({
    required this.id,
    required this.code,
    required this.total,
    required this.paymentMethod,
    required this.ownerId,
    this.receipt,
    this.isRecovery = false,
  });

  final String id;
  final String code;
  final int total;
  final String paymentMethod;
  final String ownerId;
  final CompletedCheckoutReceipt? receipt;
  final bool isRecovery;

  PlacedOrder copyWith({CompletedCheckoutReceipt? receipt}) => PlacedOrder(
    id: id,
    code: code,
    total: total,
    paymentMethod: paymentMethod,
    ownerId: ownerId,
    receipt: receipt ?? this.receipt,
    isRecovery: isRecovery,
  );
}
