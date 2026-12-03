import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../models/customer_order.dart';
import 'orders_state.dart';

/// Live order history for the signed-in customer, backed by the same
/// `orders` / `order_items` tables the admin dashboard manages.
class OrdersCubit extends Cubit<OrdersState> {
  OrdersCubit() : super(const OrdersInitial());

  static final OrdersCubit instance = OrdersCubit();
  String? _activeOwnerId;
  StreamSubscription<AuthState>? _authSubscription;

  void init() {
    _activeOwnerId = Supabase.instance.client.auth.currentUser?.id;
    _authSubscription ??= Supabase.instance.client.auth.onAuthStateChange
        .listen((event) {
          final nextOwner = event.session?.user.id;
          if (nextOwner == _activeOwnerId) return;
          _activeOwnerId = nextOwner;
          emit(const OrdersInitial());
        });
  }

  /// Replaces the list without a network fetch — used by widget tests to
  /// render history-backed screens deterministically.
  @visibleForTesting
  void seed(OrdersLoaded state) => emit(state);

  /// Test seam: replaces the Supabase query (and the sign-in check) so refresh
  /// behaviour can be exercised without a backend. Never set outside tests.
  @visibleForTesting
  static Future<List<CustomerOrder>> Function()? debugFetchOrders;

  List<CustomerOrder> get orders => state is OrdersLoaded
      ? (state as OrdersLoaded).orders
      : const <CustomerOrder>[];

  bool get isLoading => state is OrdersLoading;

  bool get isLoaded => state is OrdersLoaded;

  Object? get error =>
      state is OrdersFailure ? (state as OrdersFailure).error : null;

  /// Fetches this customer's orders, newest first. Safe to call from every
  /// screen: the first call fetches, later calls are no-ops unless [force]
  /// re-fetches.
  Future<void> load({bool force = false}) async {
    final requestOwner = Supabase.instance.client.auth.currentUser?.id;
    if (_activeOwnerId != requestOwner) {
      _activeOwnerId = requestOwner;
      emit(const OrdersInitial());
    }
    if (state is OrdersLoading || (state is OrdersLoaded && !force)) return;
    // Deferred so calls made from `initState` never emit in the middle of a
    // build.
    await Future<void>.microtask(() {});
    if (state is OrdersLoading || (state is OrdersLoaded && !force)) return;

    emit(const OrdersLoading());
    try {
      final fetch = debugFetchOrders;
      final user = Supabase.instance.client.auth.currentUser;
      if (fetch == null && user == null) {
        emit(const OrdersLoaded(<CustomerOrder>[]));
        return;
      }

      final orders = fetch != null ? await fetch() : await _fetchOrders(user!);
      if (Supabase.instance.client.auth.currentUser?.id != requestOwner) return;
      emit(OrdersLoaded(orders));
    } catch (e) {
      if (Supabase.instance.client.auth.currentUser?.id != requestOwner) return;
      emit(OrdersFailure(e));
    }
  }

  Future<List<CustomerOrder>> _fetchOrders(User user) async {
    final rows = await Supabase.instance.client
        .from('orders')
        .select('*, order_items(*)')
        .eq('user_id', user.id)
        .order('created_at', ascending: false);

    return rows
        .map((row) {
          final items =
              (row['order_items'] as List?)
                  ?.whereType<Map<String, dynamic>>()
                  .map(CustomerOrderItem.fromRow)
                  .toList() ??
              <CustomerOrderItem>[];
          return CustomerOrder.fromRow(row, items: items);
        })
        .where((order) => order.id.isNotEmpty)
        .toList();
  }

  /// Marks a single order as canceled. The row is kept (never deleted) so the
  /// admin dashboard still sees it, just with a CANCELED status.
  Future<void> cancelOrder(CustomerOrder order) async {
    final ownerId = Supabase.instance.client.auth.currentUser?.id;
    final client = Supabase.instance.client;
    await client
        .from('orders')
        .update({
          'status': 'CANCELED',
          'updated_at': DateTime.now().toUtc().toIso8601String(),
        })
        .eq('id', order.id);
    if (Supabase.instance.client.auth.currentUser?.id != ownerId) return;
    emit(
      OrdersLoaded([
        for (final o in orders)
          if (o.id == order.id) o.copyWith(status: 'CANCELED') else o,
      ]),
    );
  }

  /// Deletes an order permanently from this customer's account so it is removed
  /// from history.
  Future<void> deleteOrder(CustomerOrder order) async {
    final ownerId = Supabase.instance.client.auth.currentUser?.id;
    final client = Supabase.instance.client;
    await client.from('orders').delete().eq('id', order.id);
    if (Supabase.instance.client.auth.currentUser?.id != ownerId) return;
    emit(
      OrdersLoaded([
        for (final o in orders)
          if (o.id != order.id) o,
      ]),
    );
  }

  /// Alias for [deleteOrder] to remove a completed order from history.
  Future<void> removeFromHistory(CustomerOrder order) => deleteOrder(order);

  /// Cancels every order in the list, keeping all rows in the dashboard.
  Future<void> cancelAll() async {
    if (orders.isEmpty) return;
    final ownerId = Supabase.instance.client.auth.currentUser?.id;
    final client = Supabase.instance.client;
    final ids = orders.map((order) => order.id).toList();
    await client
        .from('orders')
        .update({
          'status': 'CANCELED',
          'updated_at': DateTime.now().toUtc().toIso8601String(),
        })
        .inFilter('id', ids);
    if (Supabase.instance.client.auth.currentUser?.id != ownerId) return;
    emit(
      OrdersLoaded([
        for (final order in orders) order.copyWith(status: 'CANCELED'),
      ]),
    );
  }

  @override
  Future<void> close() async {
    await _authSubscription?.cancel();
    return super.close();
  }
}
