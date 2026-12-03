import 'package:flutter_test/flutter_test.dart';
import 'package:ORCHID/core/router/app_routes.dart';
import 'package:ORCHID/features/payment/utils/payment_return_link.dart';

const _orderId = '6f1a2b3c-4d5e-4f60-8a9b-0c1d2e3f4a5b';
const _origin = 'https://orchid-web-beta.vercel.app';

void main() {
  group('payment return URL', () {
    test('our own order id on the web origin becomes the result route', () {
      final uri = Uri.parse('$_origin/?order_id=$_orderId');

      expect(PaymentReturnLink.isPaymentReturn(uri), isTrue);
      expect(PaymentReturnLink.orderReferenceFrom(uri), _orderId);

      final route = PaymentReturnLink.routeFor(uri, signedIn: true);
      expect(route, '${AppRoutes.paymentResult}?order_id=$_orderId');

      // The named route the router receives must keep the id as a query value.
      final parsed = Uri.parse(route!);
      expect(parsed.path, AppRoutes.paymentResult);
      expect(parsed.queryParameters['order_id'], _orderId);
    });

    test('Kashier parameters appended with & keep the order id', () {
      final uri = Uri.parse(
        '$_origin/?order_id=$_orderId'
        '&paymentStatus=SUCCESS&merchantOrderId=$_orderId'
        '&signature=abc&transactionId=TX-1',
      );

      expect(PaymentReturnLink.orderReferenceFrom(uri), _orderId);
      expect(
        PaymentReturnLink.routeFor(uri, signedIn: true),
        '${AppRoutes.paymentResult}?order_id=$_orderId',
      );
    });

    test('Paymob merchant_order_id is recognized as the Orchid order id', () {
      final uri = Uri.parse(
        '$_origin/?merchant_order_id=$_orderId'
        '&success=true&amount_cents=64000&transaction_id=TX-2&hmac=callback',
      );

      expect(PaymentReturnLink.isPaymentReturn(uri), isTrue);
      expect(PaymentReturnLink.orderReferenceFrom(uri), _orderId);
      expect(
        PaymentReturnLink.routeFor(uri, signedIn: true),
        '${AppRoutes.paymentResult}?order_id=$_orderId',
      );
    });

    test('a second ? from the provider does not corrupt the order id', () {
      // Some Kashier redirect examples join with `?` instead of `&`, which
      // leaves the appended parameters inside the order_id value.
      final uri = Uri.parse(
        '$_origin/?order_id=$_orderId?paymentStatus=SUCCESS&orderReference=$_orderId',
      );

      expect(PaymentReturnLink.orderReferenceFrom(uri), _orderId);
    });

    test('provider-only redirect falls back to merchantOrderId', () {
      final uri = Uri.parse(
        '$_origin/?paymentStatus=SUCCESS&merchantOrderId=$_orderId&signature=x',
      );

      expect(PaymentReturnLink.isPaymentReturn(uri), isTrue);
      expect(PaymentReturnLink.orderReferenceFrom(uri), _orderId);
    });

    test('provider-only redirect falls back to orderReference', () {
      final uri = Uri.parse('$_origin/?paymentStatus=FAILED&orderReference=$_orderId');

      expect(PaymentReturnLink.orderReferenceFrom(uri), _orderId);
    });

    test('the hash form is still understood', () {
      final uri = Uri.parse('$_origin/#/payment-result?order_id=$_orderId');

      expect(PaymentReturnLink.orderReferenceFrom(uri), _orderId);
    });

    test('an ordinary visit is not treated as a payment return', () {
      final uri = Uri.parse('$_origin/?utm_source=newsletter');

      expect(PaymentReturnLink.isPaymentReturn(uri), isFalse);
      expect(PaymentReturnLink.orderReferenceFrom(uri), isNull);
      expect(PaymentReturnLink.routeFor(uri, signedIn: true), isNull);
    });

    test('a signed-out customer keeps the normal startup routing', () {
      final uri = Uri.parse('$_origin/?order_id=$_orderId');

      expect(PaymentReturnLink.routeFor(uri, signedIn: false), isNull);
    });

    test('an unsafe reference is rejected', () {
      for (final raw in [
        '$_origin/?order_id=javascript:alert(1)',
        '$_origin/?order_id=%3Cscript%3E',
        '$_origin/?order_id=../etc/passwd',
        '$_origin/?order_id=',
      ]) {
        expect(
          PaymentReturnLink.orderReferenceFrom(Uri.parse(raw)),
          isNull,
          reason: raw,
        );
      }
      expect(
        PaymentReturnLink.routeFor(
          Uri.parse('$_origin/?order_id=../etc/passwd'),
          signedIn: true,
        ),
        isNull,
      );
    });
  });
}
