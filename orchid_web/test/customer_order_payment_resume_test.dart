import 'package:ORCHID/features/order/models/customer_order.dart';
import 'package:flutter_test/flutter_test.dart';

CustomerOrder _order({
  String paymentMethod = 'card',
  String paymentStatus = 'unpaid',
  String status = 'PENDING',
}) => CustomerOrder(
  id: 'order-1',
  orderCode: 'ORDER1',
  status: status,
  createdAt: DateTime(2026),
  total: 100,
  items: const [],
  paymentMethod: paymentMethod,
  paymentStatus: paymentStatus,
);

void main() {
  test('allows active unpaid or pending card and wallet orders to resume', () {
    expect(_order(paymentMethod: 'card').canResumePayment, isTrue);
    expect(_order(paymentMethod: 'wallet').canResumePayment, isTrue);
    expect(
      _order(paymentMethod: 'wallet', paymentStatus: 'pending').canResumePayment,
      isTrue,
    );
  });

  test('allows failed card orders to retry when order status is PENDING', () {
    expect(
      _order(paymentMethod: 'card', paymentStatus: 'failed', status: 'PENDING')
          .canResumePayment,
      isTrue,
    );
  });

  test('allows failed wallet orders to resume when order status is PENDING', () {
    expect(
      _order(paymentMethod: 'wallet', paymentStatus: 'failed', status: 'PENDING')
          .canResumePayment,
      isTrue,
    );
  });

  test('does not offer resume for terminal or non-online order states', () {
    expect(_order(paymentStatus: 'paid').canResumePayment, isFalse);
    expect(
      _order(paymentMethod: 'card', paymentStatus: 'failed', status: 'CANCELED')
          .canResumePayment,
      isFalse,
    );
    expect(_order(status: 'CANCELED').canResumePayment, isFalse);
    expect(_order(paymentMethod: 'cash').canResumePayment, isFalse);
    expect(_order(paymentStatus: 'refunded').canResumePayment, isFalse);
    expect(_order(paymentStatus: 'refund_pending').canResumePayment, isFalse);
  });
}
