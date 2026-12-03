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

  test('failed online orders can retry while the order is still pending', () {
    expect(_order(paymentStatus: 'failed').canResumePayment, isTrue);
    expect(
      _order(paymentMethod: 'wallet', paymentStatus: 'failed')
          .canResumePayment,
      isTrue,
    );
  });

  test('does not offer resume for settled or non-online order states', () {
    expect(_order(paymentStatus: 'paid').canResumePayment, isFalse);
    expect(_order(paymentStatus: 'refunded').canResumePayment, isFalse);
    expect(_order(status: 'CANCELED').canResumePayment, isFalse);
    expect(
      _order(status: 'COMPLETED', paymentStatus: 'failed').canResumePayment,
      isFalse,
    );
    expect(_order(paymentMethod: 'cash').canResumePayment, isFalse);
  });
}
