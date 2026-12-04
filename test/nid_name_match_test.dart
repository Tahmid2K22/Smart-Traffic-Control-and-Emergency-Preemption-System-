import 'package:e_ambulance/services/nid_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('NidService.namesMatch', () {
    test('accepts the same name with different case, dots and spacing', () {
      expect(NidService.namesMatch('Md. Rahim Uddin', 'MD RAHIM UDDIN'), isTrue);
      expect(
        NidService.namesMatch('Mst. Fatema  Begum', 'mst fatema begum'),
        isTrue,
      );
      expect(NidService.namesMatch("O'Brien Ahmed", 'o brien ahmed'), isTrue);
      expect(NidService.namesMatch('রহিম উদ্দিন', 'রহিম উদ্দিন'), isTrue);
    });

    test('requires every word, including honorifics', () {
      expect(NidService.namesMatch('Md. Rahim Uddin', 'Rahim Uddin'), isFalse);
      expect(NidService.namesMatch('Rahim Uddin', 'Md. Rahim Uddin'), isFalse);
      expect(NidService.namesMatch('Rahim Uddin', 'Rahim Uddin Ahmed'), isFalse);
      expect(NidService.namesMatch('Abdul Karim', 'Abdul Kader'), isFalse);
      expect(NidService.namesMatch('রহিম উদ্দিন', 'রহিম'), isFalse);
    });

    test('rejects empty or missing names', () {
      expect(NidService.namesMatch('', ''), isFalse);
      expect(NidService.namesMatch('Rahim Uddin', '   '), isFalse);
    });
  });

  group('NidService.isValidNidFormat', () {
    test('accepts 10, 13 and 17 digit numbers', () {
      expect(NidService.isValidNidFormat('1234567890'), isTrue);
      expect(NidService.isValidNidFormat('1990123456789'), isTrue);
      expect(NidService.isValidNidFormat('19901234567890123'), isTrue);
    });

    test('rejects other lengths and non-digits', () {
      expect(NidService.isValidNidFormat('12345'), isFalse);
      expect(NidService.isValidNidFormat('12345678901'), isFalse);
      expect(NidService.isValidNidFormat('12345678901a'), isFalse);
      expect(NidService.isValidNidFormat(''), isFalse);
    });
  });
}
