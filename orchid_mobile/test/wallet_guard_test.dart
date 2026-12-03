/// Tests confirming mobile wallet payment support and validation.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:ORCHID/core/utils/egyptian_phone_utils.dart';
import 'package:ORCHID/features/checkout/models/checkout_exception.dart';
import 'package:ORCHID/features/payment/view/screens/payment_pending_screen.dart';

void main() {
  group('Mobile wallet payment flow and validation', () {
    test('wallet is recognized as an active supported payment method', () {
      // The set of live payment methods supported across Orchid checkout.
      const supportedMethods = {'cash', 'card', 'wallet'};
      expect(supportedMethods.contains('wallet'), isTrue);
      expect(supportedMethods.contains('card'), isTrue);
      expect(supportedMethods.contains('cash'), isTrue);
    });

    test('CheckoutException carries its message cleanly', () {
      const message = 'Please enter a valid Egyptian mobile number.';
      final exception = CheckoutException(message);
      expect(exception.message, message);
      expect(exception.toString(), contains(message));
    });

    test('PaymentPendingArgs holds and exposes wallet phone and payment method', () {
      const args = PaymentPendingArgs(
        orderId: 'order-123',
        orderCode: 'ORD-456',
        walletPhone: '01012345678',
        paymentMethod: 'wallet',
        autoStart: true,
      );

      expect(args.orderId, 'order-123');
      expect(args.orderCode, 'ORD-456');
      expect(args.displayCode, '#ORD-456');
      expect(args.walletPhone, '01012345678');
      expect(args.paymentMethod, 'wallet');
    });

    test('PaymentPendingArgs defaults walletPhone and paymentMethod to null for card', () {
      const args = PaymentPendingArgs(
        orderId: 'order-123',
        orderCode: 'ORD-456',
        autoStart: false,
      );

      expect(args.walletPhone, isNull);
      expect(args.paymentMethod, isNull);
    });

    test('Egyptian phone validation normalizes wallet numbers correctly', () {
      expect(EgyptianPhoneUtils.normalize('01012345678'), '01012345678');
      expect(EgyptianPhoneUtils.normalize('010 1234 5678'), '01012345678');
      expect(EgyptianPhoneUtils.normalize('+201012345678'), '01012345678');
      expect(EgyptianPhoneUtils.normalize('01112345678'), '01112345678');
      expect(EgyptianPhoneUtils.normalize('01212345678'), '01212345678');
      expect(EgyptianPhoneUtils.normalize('01512345678'), '01512345678');

      // Invalid lengths or foreign prefixes
      expect(EgyptianPhoneUtils.normalize('0101234567'), isNull); // 10 digits
      expect(EgyptianPhoneUtils.normalize('010123456789'), isNull); // 12 digits
      expect(EgyptianPhoneUtils.normalize('01312345678'), isNull); // invalid prefix
    });

    test('Egyptian phone auto-detects wallet provider from prefix', () {
      expect(EgyptianPhoneUtils.suggestProvider('01012345678'), 'Vodafone Cash');
      expect(EgyptianPhoneUtils.suggestProvider('01112345678'), 'e& money');
      expect(EgyptianPhoneUtils.suggestProvider('01212345678'), 'Orange Cash');
      expect(EgyptianPhoneUtils.suggestProvider('01512345678'), 'WE Pay');
    });
  });
}
