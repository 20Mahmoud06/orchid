import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../core/app_keys.dart';
import '../../../core/storage/local_storage.dart';
import '../../../features/auth/cubit/auth_cubit.dart';
import '../../bouquet/cubit/bouquet_cubit.dart';
import '../../cart/cubit/cart_cubit.dart';
import '../../catalog/cubit/catalog_cubit.dart';
import '../data/checkout_order_builder.dart';
import '../data/checkout_intent_store.dart';
import '../data/checkout_rpc_client.dart';
import '../data/custom_bouquet_pricing.dart';
import '../models/checkout_exception.dart';
import '../models/checkout_line_item.dart';
import '../utils/checkout_delivery.dart';
import 'checkout_state.dart';

export '../models/checkout_exception.dart';
export '../models/checkout_line_item.dart';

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

  /// Test seam: replaces the `create_order` round trip (and the sign-in guard)
  /// so the price-change and idempotency failure paths can be exercised
  /// without a backend. Never set outside tests.
  @visibleForTesting
  static Future<Object?> Function(Map<String, dynamic> params)?
  debugCreateOrder;

  /// Test seam: replaces the catalog reload performed after a price rejection.
  /// Never set outside tests.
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
  static DateTime get deliverySlot => CheckoutDelivery.slot;

  String get deliveryDate => CheckoutDelivery.date;

  String get deliveryTime => CheckoutDelivery.time;

  String get deliveryDateTimeText => CheckoutDelivery.dateTimeText;

  /// Subtotal of what is being checked out: the saved cart for cart
  /// checkout, the live bouquet builder for the direct flow.
  ///
  /// Read from the same draft lines that are sent to `create_order`, so a
  /// custom bouquet is shown (and confirmed on the wallet screen) at the price
  /// the backend will actually charge.
  int? get bouquetPrice {
    if (state.source != CheckoutSource.cart) {
      return BouquetCubit.instance.totalPrice;
    }
    final prices = CheckoutOrderBuilder.buildLineItems(
      CheckoutSource.cart,
    ).map((item) => item.price).toList();
    if (prices.any((price) => price == null)) return null;
    return prices.fold<int>(0, (sum, price) => sum + price!);
  }

  int? get totalPrice {
    final subtotal = bouquetPrice;
    return subtotal == null ? null : subtotal + deliveryFee + serviceFee;
  }

  bool get hasCompletePricing =>
      state.source != CheckoutSource.cart ||
      CheckoutOrderBuilder.hasCompletePricing(CartCubit.instance.items);

  String get bouquetDescription => BouquetCubit.instance.descriptionText;

  /// Items being purchased, in the shape the order summary displays.
  List<String> get checkoutLines =>
      CheckoutOrderBuilder.buildLines(state.source);

  /// Structured checkout lines (photo, name, composition, line price) so the
  /// order summary can draw one card per item instead of a single card.
  List<CheckoutLineItem> get checkoutItems =>
      CheckoutOrderBuilder.buildLineItems(state.source);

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
            throw const CheckoutException(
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
      throw const CheckoutException(
        'Your account is still switching. Wait a moment, then review your cart again.',
      );
    }
    final rpc = debugCreateOrder;
    if (_sessionProvider() == null && rpc == null) {
      throw const CheckoutException('Please sign in to place an order');
    }

    final recoveredReceipt = await _intentStore.readReceipt(expectedOwnerId);
    if (recoveredReceipt != null) {
      if (_checkoutOwnerId != expectedOwnerId) {
        throw const CheckoutException(
          'Your account changed during checkout. Sign back in to recover the completed order.',
        );
      }
      if (!await _intentStore.retireReceiptIntent(recoveredReceipt)) {
        throw const CheckoutException(
          'The completed order is safe, but checkout cleanup is still pending. Retry recovery before starting another order.',
        );
      }
      if (_checkoutOwnerId != expectedOwnerId) {
        throw const CheckoutException(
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

    // Custom bouquet lines are priced from the same live catalog the backend
    // reads. Make sure it is loaded before the payload is built so the
    // submitted prices are current. A failed load is harmless: the server
    // still reprices every line and rejects a stale snapshot with "price
    // changed while you were shopping" instead of charging it.
    if (!CatalogCubit.instance.isLoaded) {
      await CatalogCubit.instance.load();
    }

    if (!hasCompletePricing) {
      throw const CheckoutException(
        'A custom bouquet price could not be verified. Refresh the catalog or remove that bouquet before continuing.',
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
        throw const CheckoutException(
          'Your account changed during checkout. Check your orders before trying again.',
        );
      }
      final intent = await _ensureIntent();
      final requestFingerprint = sha256
          .convert(utf8.encode(_canonicalJson(params)))
          .toString();
      final previousRequest = intent.unresolvedRequestFingerprint;
      if (previousRequest != null && previousRequest != requestFingerprint) {
        throw const CheckoutException(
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
        throw const CheckoutException(
          'Your account changed during checkout. Check your orders before trying again.',
        );
      }
      // This snapshot supplies both identity and JWT. The request-scoped
      // PostgREST client below never consults the shared session again.
      final Session? capturedSession;
      if (rpc == null) {
        capturedSession = _sessionProvider();
        if (capturedSession == null ||
            capturedSession.user.id != expectedOwnerId) {
          throw const CheckoutException(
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
          throw const CheckoutException(
            'Your order was created, but its recovery receipt could not be saved. Check order history before trying again.',
          );
        }
        if (_checkoutOwnerId != expectedOwnerId) {
          throw const CheckoutException(
            'Your order was created. Your account changed, so sign back in to recover it.',
          );
        }
      }
      if (!await _intentStore.markCompleted(attempted)) {
        throw const CheckoutException(
          'Your order was created, but this device could not safely finish checkout cleanup. Retry the same checkout to recover the order.',
        );
      }
      _intent = null;
      _intentFuture = null;
      _intentOwnerId = null;
      if (_checkoutOwnerId != expectedOwnerId) {
        if (receipt == null) {
          throw const CheckoutException(
            'Your account changed during checkout. Check your orders before trying again.',
          );
        }
        throw const CheckoutException(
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
      // A moved price is recoverable locally: reload the catalog so the cart,
      // the displayed totals and the next payload are built from the current
      // prices. Nothing is resubmitted here — the customer reviews the new
      // total and confirms again. The rejected RPC rolled back, so the same
      // checkout intent key can safely be reused with its corrected payload.
      if (_isDefinitiveCreateOrderRejection(error) &&
          error.message.toLowerCase().contains('price changed')) {
        throw CheckoutException(
          await _messageAfterPriceChange(),
          priceChanged: true,
        );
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
    if (!_ownsCurrentSession(order.ownerId)) {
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

  bool _ownsCurrentSession(String ownerId) => _checkoutOwnerId == ownerId;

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

  /// Reloads the catalog after `create_order` rejected a submission for a
  /// moved price and returns the message to show the customer.
  ///
  /// The refresh is forced: a session-long cached catalog is exactly what made
  /// the submission stale, so a non-forcing load would be a no-op. When the
  /// reload fails or an item is gone, the customer is told so instead of being
  /// sent back to the same failing submission.
  Future<String> _messageAfterPriceChange() async {
    final reload = debugRefreshCatalog;
    try {
      if (reload != null) {
        await reload();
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
    if (_hasUnavailableItems) {
      return 'Prices changed while you were shopping and one of your items is '
          'no longer available. Please review your cart and remove it before '
          'ordering again.';
    }
    return 'Prices changed while you were shopping. Your cart now shows the '
        'current prices — check the updated total, then confirm the order '
        'again.';
  }

  static const String _priceChangeNotRefreshed =
      'Prices changed while you were shopping, but the latest prices could '
      'not be loaded. Check your connection, then review your cart and try '
      'again.';

  /// True when a cart line can no longer be priced from the refreshed catalog,
  /// so resubmitting would only be rejected again.
  bool get _hasUnavailableItems {
    if (state.source != CheckoutSource.cart) return false;
    for (final item in CartCubit.instance.items) {
      if (item.isCustomBouquet) {
        for (final component in item.components!) {
          final id = component.productId;
          if (id != null &&
              id.isNotEmpty &&
              CustomBouquetPricing.flowerPrice(id) == null) {
            return true;
          }
        }
      } else if (_productIdPattern.hasMatch(item.id) &&
          CustomBouquetPricing.productPrice(item.id) == null) {
        return true;
      }
    }
    return false;
  }

  static final RegExp _productIdPattern = RegExp(
    r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-'
    r'[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
  );

  String _checkoutMessage(String rawMessage) {
    final message = rawMessage.toLowerCase();
    // Two identical first submissions can race: the loser waits on the
    // idempotency primary key and then finds no stored response when the
    // winner's transaction rolled back. Nothing was ordered or charged, but
    // the raw SQL message is meaningless to a customer.
    if (message.contains('checkout submission record was not found')) {
      return 'An earlier attempt for this exact order did not complete, so no '
          'new order was created. Check your order history before trying '
          'again.';
    }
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
  @visibleForTesting
  List<Map<String, dynamic>> buildItems() =>
      CheckoutOrderBuilder.buildOrderItems(state.source);

  /// Canonical form is used only to ensure an unresolved intent is retried
  /// with its original request. It never determines the idempotency key.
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
