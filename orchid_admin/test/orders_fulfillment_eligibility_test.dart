import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:orchid_admin/core/time/egypt_time.dart';
import 'package:orchid_admin/features/orders/domain/models/order_model.dart';
import 'package:orchid_admin/features/orders/presentation/widgets/order_details_header_card.dart';
import 'package:orchid_admin/features/orders/presentation/widgets/order_status_actions.dart';
import 'package:orchid_admin/features/orders/presentation/widgets/payment_not_confirmed_dialog.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

Order _makeOrder({
  String paymentMethod = 'card',
  String paymentStatus = 'unpaid',
  OrderStatus status = OrderStatus.pending,
  bool? fulfillmentEligibleOverride,
}) {
  return Order(
    id: 'order-1',
    orderCode: 'ORD-100',
    status: status,
    deliveryDate: DateTime(2026, 11, 28),
    orderTime: DateTime(2026, 11, 28, 14),
    deliveryAddress: '12 Nile St, Cairo',
    deliveryFee: 30,
    serviceFee: 10,
    total: 240,
    paymentMethod: paymentMethod,
    paymentStatus: paymentStatus,
    fulfillmentEligibleOverride: fulfillmentEligibleOverride,
    userId: 'user-1',
    createdAt: DateTime(2026, 11, 28),
    updatedAt: DateTime(2026, 11, 28),
    items: const [],
  );
}

void main() {
  setUpAll(initTimeZones);

  group('Order.isFulfillmentEligible', () {
    test('excludes unpaid, pending, failed, and refunded online Card/Wallet orders', () {
      for (final method in ['card', 'wallet']) {
        for (final status in ['unpaid', 'pending', 'failed', 'refund_pending', 'refunded']) {
          expect(
            _makeOrder(paymentMethod: method, paymentStatus: status)
                .isFulfillmentEligible,
            isFalse,
            reason: '$method with $status must not be fulfillment eligible',
          );
        }
      }
    });

    test('includes settled paid online Card and Wallet orders', () {
      expect(
        _makeOrder(paymentMethod: 'card', paymentStatus: 'paid')
            .isFulfillmentEligible,
        isTrue,
      );
      expect(
        _makeOrder(paymentMethod: 'wallet', paymentStatus: 'paid')
            .isFulfillmentEligible,
        isTrue,
      );
    });

    test('includes COD orders even when unpaid', () {
      expect(
        _makeOrder(paymentMethod: 'cash', paymentStatus: 'unpaid')
            .isFulfillmentEligible,
        isTrue,
      );
    });

    test('respects authoritative backend override when unknown/disputed attempt blocks paid order', () {
      expect(
        _makeOrder(
          paymentMethod: 'card',
          paymentStatus: 'paid',
          fulfillmentEligibleOverride: false,
        ).isFulfillmentEligible,
        isFalse,
      );
    });
  });

  group('Payment not confirmed dialog', () {
    test('recognises the database trigger refusal and the repository pre-check', () {
      expect(
        isPaymentNotConfirmedError(
          const PostgrestException(
            message:
                'cannot fulfill an order whose online payment is not settled '
                'and verified',
            code: '42501',
          ),
        ),
        isTrue,
      );
      expect(
        isPaymentNotConfirmedError(
          StateError(
            'Cannot fulfill an order whose online payment is not settled and '
            'verified.',
          ),
        ),
        isTrue,
      );
    });

    test('does not claim a payment problem for unrelated failures', () {
      expect(isPaymentNotConfirmedError(null), isFalse);
      expect(isPaymentNotConfirmedError(Exception('network error')), isFalse);
      expect(
        isPaymentNotConfirmedError(
          const PostgrestException(message: 'duplicate key value', code: '23505'),
        ),
        isFalse,
      );
    });

    testWidgets('shows the friendly explanation and closes on OK', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showPaymentNotConfirmedDialog(context),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      expect(find.byType(AlertDialog), findsOneWidget);
      expect(find.text('Payment Not Confirmed'), findsOneWidget);
      expect(
        find.text(
          "This order cannot be accepted until the customer's online payment "
          'has been successfully confirmed.',
        ),
        findsOneWidget,
      );

      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();

      expect(find.byType(AlertDialog), findsNothing);
    });
  });

  group('OrderStatusActions & OrderDetailsHeaderCard fulfillment guard', () {
    testWidgets('hides Accept, Complete, and Reopen for ineligible online orders', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Column(
              children: [
                OrderStatusActions(
                  status: OrderStatus.pending,
                  isFulfillmentEligible: false,
                  onStatusChanged: (_) {},
                ),
                OrderStatusActions(
                  status: OrderStatus.preparing,
                  isFulfillmentEligible: false,
                  onStatusChanged: (_) {},
                ),
                OrderStatusActions(
                  status: OrderStatus.canceled,
                  isFulfillmentEligible: false,
                  onStatusChanged: (_) {},
                ),
              ],
            ),
          ),
        ),
      );

      expect(find.text('Accept Order'), findsNothing);
      expect(find.text('Mark Completed'), findsNothing);
      expect(find.text('Reopen Order'), findsNothing);
      expect(find.text('Cancel Order'), findsNWidgets(2));
    });

    testWidgets('shows Accept/Complete/Reopen for eligible COD and paid online orders', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Column(
              children: [
                OrderStatusActions(
                  status: OrderStatus.pending,
                  isFulfillmentEligible: true,
                  onStatusChanged: (_) {},
                ),
                OrderStatusActions(
                  status: OrderStatus.preparing,
                  isFulfillmentEligible: true,
                  onStatusChanged: (_) {},
                ),
                OrderStatusActions(
                  status: OrderStatus.canceled,
                  isFulfillmentEligible: true,
                  onStatusChanged: (_) {},
                ),
              ],
            ),
          ),
        ),
      );

      expect(find.text('Accept Order'), findsOneWidget);
      expect(find.text('Mark Completed'), findsOneWidget);
      expect(find.text('Reopen Order'), findsOneWidget);
    });

    testWidgets('OrderDetailsHeaderCard never offers fulfillment of an ineligible order', (
      tester,
    ) async {
      final order = _makeOrder(
        paymentMethod: 'wallet',
        paymentStatus: 'unpaid',
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: OrderDetailsHeaderCard(
                order: order,
                onStatusChanged: (_) {},
              ),
            ),
          ),
        ),
      );

      expect(find.text('Accept Order'), findsNothing);
      expect(find.text('Mark Completed'), findsNothing);
      expect(find.text('Reopen Order'), findsNothing);
    });
  });
}
