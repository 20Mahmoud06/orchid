import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../../core/supabase/supabase.dart';
import '../../domain/models/order_model.dart';

class OrdersRepository {
  OrdersRepository({SupabaseClient? client}) : _client = client;

  final SupabaseClient? _client;

  SupabaseClient get _supabase => _client ?? supabase;

  static const String _fulfillmentFilter =
      'payment_method.eq.cash,payment_status.eq.paid';

  /// Returns fulfillment-eligible orders inside the supplied date boundaries.
  ///
  /// [startUtc] is inclusive and [endUtc] is exclusive. Pass `null` for either
  /// boundary to leave that side unbounded (for example, All Time).
  Future<List<Order>> getAllOrders({
    DateTime? startUtc,
    DateTime? endUtc,
  }) async {
    var query = _supabase
        .from('orders')
        .select('*, order_items(*)')
        .or(_fulfillmentFilter);
    if (startUtc != null) {
      query = query.gte('created_at', startUtc.toIso8601String());
    }
    if (endUtc != null) {
      query = query.lt('created_at', endUtc.toIso8601String());
    }

    final rows = await query.order('created_at', ascending: false);
    final profiles = await _fetchProfiles(rows);
    final mapped = rows.map((row) => _mapOrder(row, profiles)).toList();
    return _filterEligibleOrders(mapped);
  }

  /// Returns a page of fulfillment-eligible orders for the dashboard without
  /// joining order items.
  ///
  /// Date boundaries are passed as UTC [startUtc] (inclusive) and [endUtc]
  /// (exclusive) so the filtering happens in Supabase, not in Dart.
  Future<List<Order>> getRecentOrders({
    DateTime? startUtc,
    DateTime? endUtc,
    int limit = 5,
    int offset = 0,
  }) async {
    assert(limit > 0, 'limit must be greater than zero');
    assert(offset >= 0, 'offset must not be negative');

    var query = _supabase
        .from('orders')
        .select(
          'id,order_code,status,delivery_date,order_time,delivery_address,'
          'delivery_fee,service_fee,total,payment_method,payment_status,'
          'user_id,message,additional_notes,created_at,updated_at',
        )
        .or(_fulfillmentFilter);
    if (startUtc != null) {
      query = query.gte('created_at', startUtc.toIso8601String());
    }
    if (endUtc != null) {
      query = query.lt('created_at', endUtc.toIso8601String());
    }

    final rows = await query
        .order('created_at', ascending: false)
        .range(offset, offset + limit - 1);
    final profiles = await _fetchProfiles(rows);
    final mapped = rows.map((row) => _mapOrder(row, profiles)).toList();
    return _filterEligibleOrders(mapped);
  }

  /// Fetches a single order by code for support/detail inspection.
  ///
  /// Applies the same visibility rule as the Admin lists: an unverified online
  /// Card/Wallet order is not an Admin order and is reported as not found
  /// (the row itself is untouched and stays visible to its customer). The
  /// database enforces the same rule through its admin SELECT policy.
  Future<Order?> getOrderByCode(String orderCode) async {
    final row = await _supabase
        .from('orders')
        .select('*, order_items(*)')
        .eq('order_code', orderCode)
        .maybeSingle();
    if (row == null) return null;

    final profiles = await _fetchProfiles([row]);
    final order = _mapOrder(row, profiles);
    if (!order.isFulfillmentEligible) return null;

    final eligible = await isOrderFulfillmentEligible(order);
    if (!eligible) return null;
    return order.copyWith(fulfillmentEligibleOverride: true);
  }

  /// Checks authoritative backend fulfillment eligibility for [order].
  Future<bool> isOrderFulfillmentEligible(Order order) async {
    if (!order.isFulfillmentEligible) return false;
    final eligibleIds = await _fetchEligibleOrderIds([order.id]);
    if (eligibleIds == null) return order.isFulfillmentEligible;
    return eligibleIds.contains(order.id);
  }

  Future<void> updateOrderStatus(String id, OrderStatus status) async {
    if (status == OrderStatus.preparing || status == OrderStatus.completed) {
      final eligibleIds = await _fetchEligibleOrderIds([id]);
      if (eligibleIds != null && !eligibleIds.contains(id)) {
        throw StateError(
          'Cannot fulfill an order whose online payment is not settled and verified.',
        );
      }
    }
    await _supabase
        .from('orders')
        .update({
          'status': status.dbValue,
          'updated_at': DateTime.now().toUtc().toIso8601String(),
        })
        .eq('id', id);
  }

  Future<List<Order>> _filterEligibleOrders(List<Order> orders) async {
    final preFiltered = orders.where((o) => o.isFulfillmentEligible).toList();
    if (preFiltered.isEmpty) return const <Order>[];

    final eligibleIds = await _fetchEligibleOrderIds(
      preFiltered.map((o) => o.id).toList(),
    );
    if (eligibleIds == null) return preFiltered;

    return preFiltered
        .where((o) => eligibleIds.contains(o.id))
        .map((o) => o.copyWith(fulfillmentEligibleOverride: true))
        .toList();
  }

  Future<Set<String>?> _fetchEligibleOrderIds(List<String> orderIds) async {
    if (orderIds.isEmpty) return const <String>{};
    try {
      final response = await _supabase.rpc(
        'admin_filter_fulfillment_order_ids',
        params: {'p_order_ids': orderIds},
      );
      if (response is List) {
        return response.map((e) => e.toString()).toSet();
      }
      return const <String>{};
    } on PostgrestException catch (error) {
      // Allow pre-migration fallback only if the RPC is not yet installed.
      if (error.code == 'PGRST202' || error.code == '42883') {
        return null;
      }
      rethrow;
    }
  }

  /// profiles has no FK link from orders, so customer names are resolved in a
  /// second query and mapped client-side.
  Future<Map<String, Map<String, dynamic>>> _fetchProfiles(
    List<Map<String, dynamic>> rows,
  ) async {
    final userIds = rows
        .map((row) => row['user_id'] as String?)
        .whereType<String>()
        .toSet()
        .toList();
    if (userIds.isEmpty) return const {};

    final profiles = await _supabase
        .from('profiles')
        .select('id, username, phone')
        .inFilter('id', userIds);

    return {
      for (final profile in profiles)
        if (profile['id'] is String)
          profile['id'] as String: Map<String, dynamic>.from(profile),
    };
  }

  Order _mapOrder(
    Map<String, dynamic> row,
    Map<String, Map<String, dynamic>> profiles,
  ) {
    final items =
        (row['order_items'] as List?)
            ?.whereType<Map<String, dynamic>>()
            .map(OrderItem.fromRow)
            .toList() ??
        <OrderItem>[];

    final profile = profiles[row['user_id'] as String?];
    return Order.fromRow(
      row,
      items: items,
      customerName: profile?['username'] as String?,
      customerPhone: profile?['phone'] as String?,
    );
  }
}
