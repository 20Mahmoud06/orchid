import 'package:ORCHID/features/payment/models/paymob_checkout_credentials.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('PaymobCheckoutCredentials', () {
    test('reads publicKey and clientSecret from the unified checkout URL', () {
      final credentials = PaymobCheckoutCredentials.tryParse(
        'https://accept.paymob.com/unifiedcheckout/'
        '?publicKey=egy_pk_test_dummy'
        '&clientSecret=egy_csk_test_dummy',
      );

      expect(credentials, isNotNull);
      expect(credentials!.publicKey, 'egy_pk_test_dummy');
      expect(credentials.clientSecret, 'egy_csk_test_dummy');
    });

    test('accepts snake_case query parameter names', () {
      final credentials = PaymobCheckoutCredentials.tryParse(
        'https://accept.paymob.com/unifiedcheckout/'
        '?public_key=pk_dummy&client_secret=csk_dummy',
      );

      expect(credentials, isNotNull);
      expect(credentials!.publicKey, 'pk_dummy');
      expect(credentials.clientSecret, 'csk_dummy');
    });

    test('rejects a URL without both credentials', () {
      expect(
        PaymobCheckoutCredentials.tryParse(
          'https://accept.paymob.com/unifiedcheckout/?publicKey=pk_dummy',
        ),
        isNull,
      );
      expect(
        PaymobCheckoutCredentials.tryParse(
          'https://accept.paymob.com/unifiedcheckout/?clientSecret=csk_dummy',
        ),
        isNull,
      );
      expect(
        PaymobCheckoutCredentials.tryParse(
          'https://accept.paymob.com/unifiedcheckout/'
          '?publicKey=&clientSecret=csk_dummy',
        ),
        isNull,
      );
    });

    test('rejects non-HTTPS URLs', () {
      expect(
        PaymobCheckoutCredentials.tryParse(
          'http://accept.paymob.com/unifiedcheckout/'
          '?publicKey=pk_dummy&clientSecret=csk_dummy',
        ),
        isNull,
      );
    });

    test('rejects a non-Paymob host', () {
      expect(
        PaymobCheckoutCredentials.tryParse(
          'https://example.com/unifiedcheckout/'
          '?publicKey=pk_dummy&clientSecret=csk_dummy',
        ),
        isNull,
      );
    });

    test('rejects malformed input', () {
      expect(PaymobCheckoutCredentials.tryParse(''), isNull);
      expect(PaymobCheckoutCredentials.tryParse('not a url'), isNull);
    });
  });
}
