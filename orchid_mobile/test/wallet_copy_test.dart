/// Guards the provider shown to the customer per payment channel:
/// wallet -> Kashier, card/Visa -> Paymob, cash -> neither gateway.
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ORCHID/features/my_wallet/view/screens/my_wallet_screen.dart';

void main() {
  group('Wallet copy names Kashier, never Paymob', () {
    test('confirmation dialog explains Kashier Wallet checkout', () {
      expect(MyWalletScreen.confirmProviderNotice, contains('Kashier'));
      expect(MyWalletScreen.confirmProviderNotice, contains('checkout'));
      expect(MyWalletScreen.confirmProviderNotice, isNot(contains('Paymob')));
    });

    test('pre-confirm notice names Kashier and promises no Paymob OTP', () {
      expect(MyWalletScreen.walletSimNotice, contains('Kashier'));
      expect(MyWalletScreen.walletSimNotice, isNot(contains('Paymob')));
      expect(MyWalletScreen.walletSimNotice, isNot(contains('OTP')));
      expect(MyWalletScreen.walletSimNotice, isNot(contains('PIN')));
    });

    test('no misleading Paymob wallet message remains in the wallet screen', () {
      final source = File(
        'lib/features/my_wallet/view/screens/my_wallet_screen.dart',
      ).readAsStringSync();

      expect(source, isNot(contains('Paymob will send')));
      expect(source, isNot(contains('PAYMOB_WALLET_INTEGRATION_ID')));
    });

    test('card/Visa checkout still identifies Paymob', () {
      final source = File(
        'lib/features/payment/view/screens/payment_screen.dart',
      ).readAsStringSync();

      expect(source, contains('Paymob'));
    });
  });
}
