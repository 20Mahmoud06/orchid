import 'package:flutter_test/flutter_test.dart';
import 'package:ORCHID/core/utils/egyptian_phone_utils.dart';

void main() {
  group('EgyptianPhoneUtils', () {
    test('normalizes valid Egyptian phone numbers', () {
      expect(EgyptianPhoneUtils.normalize('01012345678'), '01012345678');
      expect(EgyptianPhoneUtils.normalize('+201012345678'), '01012345678');
      expect(EgyptianPhoneUtils.normalize('00201012345678'), '01012345678');
      expect(EgyptianPhoneUtils.normalize('201012345678'), '01012345678');
      expect(EgyptianPhoneUtils.normalize('011 2345 6789'), '01123456789');
      expect(EgyptianPhoneUtils.normalize('+20 (12) 3456-7890'), '01234567890');
      expect(EgyptianPhoneUtils.normalize('01555555555'), '01555555555');
    });

    test('rejects invalid Egyptian phone numbers', () {
      expect(EgyptianPhoneUtils.normalize(null), isNull);
      expect(EgyptianPhoneUtils.normalize(''), isNull);
      expect(EgyptianPhoneUtils.normalize('12345678'), isNull);
      expect(EgyptianPhoneUtils.normalize('01312345678'), isNull); // 013 is not a mobile prefix
      expect(EgyptianPhoneUtils.normalize('01412345678'), isNull); // 014 does not exist
      expect(EgyptianPhoneUtils.normalize('0101234567'), isNull); // only 10 digits
      expect(EgyptianPhoneUtils.normalize('010123456789'), isNull); // 12 digits
      expect(EgyptianPhoneUtils.isValid('01012345678'), isTrue);
      expect(EgyptianPhoneUtils.isValid('01312345678'), isFalse);
    });

    test('suggests provider based on prefix', () {
      expect(EgyptianPhoneUtils.suggestProvider('01012345678'), 'Vodafone Cash');
      expect(EgyptianPhoneUtils.suggestProvider('+201112345678'), 'e& money');
      expect(EgyptianPhoneUtils.suggestProvider('01212345678'), 'Orange Cash');
      expect(EgyptianPhoneUtils.suggestProvider('01512345678'), 'WE Pay');
      expect(EgyptianPhoneUtils.suggestProvider('010'), 'Vodafone Cash');
      expect(EgyptianPhoneUtils.suggestProvider('011'), 'e& money');
      expect(EgyptianPhoneUtils.suggestProvider('012'), 'Orange Cash');
      expect(EgyptianPhoneUtils.suggestProvider('015'), 'WE Pay');
      expect(EgyptianPhoneUtils.suggestProvider('019'), isNull);
    });

    test('formats numbers for display', () {
      expect(EgyptianPhoneUtils.formatDisplay('01012345678'), '010 1234 5678');
      expect(EgyptianPhoneUtils.formatDisplay('+201012345678'), '010 1234 5678');
      expect(EgyptianPhoneUtils.formatDisplay('123'), '123');
    });
  });
}
