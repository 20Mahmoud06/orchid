import 'dart:convert';
import 'dart:math';

import '../../../core/app_keys.dart';
import '../../../core/storage/local_storage.dart';

/// Durable identity for one logical checkout, independent of its request body.
class CheckoutIntent {
  const CheckoutIntent({
    required this.id,
    required this.key,
    required this.userId,
    this.unresolvedRequestFingerprint,
  });

  final String id;
  final String key;
  final String userId;

  /// A request already sent when its outcome was not authoritative. Keeping
  /// it prevents a changed cart/details form from reusing an unresolved key.
  final String? unresolvedRequestFingerprint;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'key': key,
    'user_id': userId,
    if (unresolvedRequestFingerprint != null)
      'unresolved_request_fingerprint': unresolvedRequestFingerprint,
  };

  factory CheckoutIntent.fromJson(Map<String, dynamic> json) {
    final id = json['id'];
    final key = json['key'];
    final userId = json['user_id'];
    final requestFingerprint = json['unresolved_request_fingerprint'];
    if (id is! String || key is! String || userId is! String) {
      throw const FormatException('Invalid checkout intent record');
    }
    if (requestFingerprint != null && requestFingerprint is! String) {
      throw const FormatException('Invalid checkout request fingerprint');
    }
    return CheckoutIntent(
      id: id,
      key: key,
      userId: userId,
      unresolvedRequestFingerprint: requestFingerprint as String?,
    );
  }

  CheckoutIntent withUnresolvedRequestFingerprint(String? fingerprint) =>
      CheckoutIntent(
        id: id,
        key: key,
        userId: userId,
        unresolvedRequestFingerprint: fingerprint,
      );
}

/// Minimal durable handle for an order whose create_order response was
/// validated. It lets the original user recover after an account switch or a
/// local intent-cleanup failure without submitting another order.
class CompletedCheckoutReceipt {
  const CompletedCheckoutReceipt({
    required this.userId,
    required this.intentId,
    required this.idempotencyKey,
    required this.orderId,
    required this.orderCode,
    required this.total,
    required this.paymentMethod,
  });

  final String userId;
  final String intentId;
  final String idempotencyKey;
  final String orderId;
  final String orderCode;
  final int total;
  final String paymentMethod;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'user_id': userId,
    'intent_id': intentId,
    'idempotency_key': idempotencyKey,
    'order_id': orderId,
    'order_code': orderCode,
    'total': total,
    'payment_method': paymentMethod,
  };

  factory CompletedCheckoutReceipt.fromJson(Map<String, dynamic> json) {
    final userId = json['user_id'];
    final intentId = json['intent_id'];
    final key = json['idempotency_key'];
    final orderId = json['order_id'];
    final orderCode = json['order_code'];
    final total = json['total'];
    final paymentMethod = json['payment_method'];
    if (userId is! String ||
        intentId is! String ||
        key is! String ||
        orderId is! String ||
        orderCode is! String ||
        total is! int ||
        paymentMethod is! String ||
        userId.isEmpty ||
        intentId.isEmpty ||
        key.isEmpty ||
        orderId.isEmpty ||
        orderCode.isEmpty ||
        total <= 0) {
      throw const FormatException('Invalid completed checkout receipt');
    }
    return CompletedCheckoutReceipt(
      userId: userId,
      intentId: intentId,
      idempotencyKey: key,
      orderId: orderId,
      orderCode: orderCode,
      total: total,
      paymentMethod: paymentMethod,
    );
  }
}

/// Persists the active intent per signed-in user. A malformed record fails
/// closed rather than silently minting a replacement key.
class CheckoutIntentStore {
  CheckoutIntentStore({
    CheckoutIntentPreferences? prefs,
    String Function()? uuidGenerator,
  }) : _prefs = prefs ?? AppPrefs.instance,
       _uuidGenerator = uuidGenerator ?? _newUuid;

  final CheckoutIntentPreferences _prefs;
  final String Function() _uuidGenerator;

  // Shared by every CheckoutIntentStore/CheckoutCubit in this app isolate.
  // Native checkout has one application process; refusing overlap avoids
  // non-atomic SharedPreferences read/modify/write races across Cubits.
  static final Set<String> _activeUsers = <String>{};

  Future<T> runExclusive<T>(String userId, Future<T> Function() action) async {
    if (!_activeUsers.add(userId)) {
      throw const CheckoutIntentCoordinationException();
    }
    try {
      return await action();
    } finally {
      _activeUsers.remove(userId);
    }
  }

  Future<CheckoutIntent> getOrCreate(String userId) async {
    final preferenceKey = AppPrefKeys.checkoutIntent(userId);
    final raw = await _prefs.getString(preferenceKey);
    if (raw != null) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is! Map) throw const FormatException();
        final intent = CheckoutIntent.fromJson(
          Map<String, dynamic>.from(decoded),
        );
        if (intent.userId != userId ||
            !_isUuid(intent.id) ||
            !_isUuid(intent.key)) {
          throw const FormatException('Invalid checkout intent identity');
        }
        return intent;
      } catch (_) {
        throw const CheckoutIntentStorageException(
          'The previous checkout could not be safely restored. Check order history before starting another checkout.',
        );
      }
    }

    final intent = CheckoutIntent(
      id: _uuidGenerator(),
      key: _uuidGenerator(),
      userId: userId,
    );
    await _write(intent);
    return intent;
  }

  Future<CheckoutIntent> markAttempted(
    CheckoutIntent intent,
    String requestFingerprint,
  ) async {
    final updated = intent.withUnresolvedRequestFingerprint(requestFingerprint);
    await _writeIfCurrent(updated);
    return updated;
  }

  /// An RPC exception is an authoritative server rejection: the database
  /// transaction (including its idempotency row) rolled back. Keep the intent
  /// key, but permit corrected request data such as refreshed prices.
  Future<CheckoutIntent> markRejected(CheckoutIntent intent) async {
    final updated = intent.withUnresolvedRequestFingerprint(null);
    await _writeIfCurrent(updated);
    return updated;
  }

  /// Only a validated successful RPC response completes an intent.
  Future<bool> markCompleted(CheckoutIntent intent) async {
    final preferenceKey = AppPrefKeys.checkoutIntent(intent.userId);
    final raw = await _prefs.getString(preferenceKey);
    if (raw == null) return true;
    final decoded = jsonDecode(raw);
    if (decoded is Map && decoded['id'] == intent.id) {
      final removed = await _prefs.remove(preferenceKey);
      final remaining = await _prefs.getString(preferenceKey);
      return removed || remaining == null;
    }
    return false;
  }

  Future<CompletedCheckoutReceipt?> readReceipt(String userId) async {
    final raw = await _prefs.getString(AppPrefKeys.checkoutReceipt(userId));
    if (raw == null) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) throw const FormatException();
      final receipt = CompletedCheckoutReceipt.fromJson(
        Map<String, dynamic>.from(decoded),
      );
      if (receipt.userId != userId ||
          !_isUuid(receipt.intentId) ||
          !_isUuid(receipt.idempotencyKey)) {
        throw const FormatException();
      }
      return receipt;
    } catch (_) {
      throw const CheckoutIntentStorageException(
        'A completed order could not be safely restored. Check order history before continuing.',
      );
    }
  }

  Future<bool> saveReceipt(CompletedCheckoutReceipt receipt) async {
    final current = await readReceipt(receipt.userId);
    if (current != null &&
        (current.intentId != receipt.intentId ||
            current.orderId != receipt.orderId)) {
      throw const CheckoutIntentStorageException(
        'A completed order is awaiting recovery. Restore it before starting another checkout.',
      );
    }
    final stored = await _prefs.saveString(
      AppPrefKeys.checkoutReceipt(receipt.userId),
      jsonEncode(receipt.toJson()),
    );
    if (!stored) return false;
    final verified = await readReceipt(receipt.userId);
    return verified != null &&
        verified.userId == receipt.userId &&
        verified.intentId == receipt.intentId &&
        verified.idempotencyKey == receipt.idempotencyKey &&
        verified.orderId == receipt.orderId &&
        verified.orderCode == receipt.orderCode &&
        verified.total == receipt.total &&
        verified.paymentMethod == receipt.paymentMethod;
  }

  Future<bool> removeReceipt(CompletedCheckoutReceipt receipt) async {
    final key = AppPrefKeys.checkoutReceipt(receipt.userId);
    final current = await readReceipt(receipt.userId);
    if (current == null) {
      return true;
    }
    if (current.intentId != receipt.intentId ||
        current.orderId != receipt.orderId) {
      return false;
    }
    final removed = await _prefs.remove(key);
    return removed || await _prefs.getString(key) == null;
  }

  /// Removes only the intent represented by a persisted completion receipt.
  /// A missing intent is already clean; a different current intent is left
  /// untouched.
  Future<bool> retireReceiptIntent(CompletedCheckoutReceipt receipt) async {
    final key = AppPrefKeys.checkoutIntent(receipt.userId);
    final raw = await _prefs.getString(key);
    if (raw == null) return true;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map ||
          decoded['id'] != receipt.intentId ||
          decoded['key'] != receipt.idempotencyKey ||
          decoded['user_id'] != receipt.userId) {
        return false;
      }
    } catch (_) {
      return false;
    }
    final removed = await _prefs.remove(key);
    return removed || await _prefs.getString(key) == null;
  }

  Future<void> _writeIfCurrent(CheckoutIntent intent) async {
    final preferenceKey = AppPrefKeys.checkoutIntent(intent.userId);
    final raw = await _prefs.getString(preferenceKey);
    if (raw != null) {
      final current = await getOrCreate(intent.userId);
      if (current.id != intent.id || current.key != intent.key) {
        throw const CheckoutIntentStorageException(
          'The active checkout changed. Check order history before trying again.',
        );
      }
    }
    if (raw == null) {
      // The caller already owns this in-memory identity. Persist that same
      // identity if local test harnesses or OS preference restoration cleared
      // the record while the process remained alive.
      await _write(intent);
      return;
    }
    if (raw.isEmpty) {
      throw const CheckoutIntentStorageException(
        'The previous checkout could not be safely restored. Check order history before trying again.',
      );
    }
    await _write(intent);
  }

  Future<void> _write(CheckoutIntent intent) async {
    final key = AppPrefKeys.checkoutIntent(intent.userId);
    final payload = jsonEncode(intent.toJson());
    if (!await _prefs.saveString(key, payload) ||
        await _prefs.getString(key) != payload) {
      throw const CheckoutIntentStorageException(
        'Checkout could not be saved safely. Check your order history before trying again.',
      );
    }
  }

  static bool _isUuid(String value) => RegExp(
    r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-4[0-9a-fA-F]{3}-[89abAB][0-9a-fA-F]{3}-[0-9a-fA-F]{12}$',
  ).hasMatch(value);

  static String _newUuid() {
    final random = Random.secure();
    final bytes = List<int>.generate(16, (_) => random.nextInt(256));
    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;
    final hex = bytes.map((byte) => byte.toRadixString(16).padLeft(2, '0'));
    final value = hex.join();
    return '${value.substring(0, 8)}-${value.substring(8, 12)}-'
        '${value.substring(12, 16)}-${value.substring(16, 20)}-'
        '${value.substring(20)}';
  }
}

class CheckoutIntentStorageException implements Exception {
  const CheckoutIntentStorageException(this.message);

  final String message;

  @override
  String toString() => message;
}

class CheckoutIntentCoordinationException implements Exception {
  const CheckoutIntentCoordinationException();
}
