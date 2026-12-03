import 'package:ORCHID/features/checkout/checkout_submission_guard.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('checkout submission guard rejects overlaps and releases for a retry', () {
    final guard = CheckoutSubmissionGuard();

    expect(guard.tryAcquire(), isTrue);
    expect(guard.tryAcquire(), isFalse);

    guard.release();

    expect(guard.tryAcquire(), isTrue);
  });
}
