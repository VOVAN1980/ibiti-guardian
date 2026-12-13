import 'package:flutter_test/flutter_test.dart';
import 'package:ibiti_guardian/services/localization_service.dart';

void main() {
  group('replyLang', () {
    test('app language wins when it uses the same script as the input', () {
      expect(LocalizationService.replyLang('en', 'de'), 'de');
      expect(LocalizationService.replyLang('ru', 'uk'), 'uk');
      expect(LocalizationService.replyLang('ru', 'ru'), 'ru');
      expect(LocalizationService.replyLang('en', 'en'), 'en');
    });

    test('otherwise the reply follows the script the user used', () {
      expect(LocalizationService.replyLang('ru', 'en'), 'ru');
      expect(LocalizationService.replyLang('ru', 'de'), 'ru');
      expect(LocalizationService.replyLang('en', 'ru'), 'en');
      expect(LocalizationService.replyLang('en', 'uk'), 'en');
    });
  });

  group('tIn', () {
    final l = LocalizationService.instance;

    setUp(() {
      l.debugSetStrings('de', {'hi': 'Hallo {n}'}, others: {
        'ru': {'hi': 'Привет {n}'},
      });
    });

    test('Latin input in a German app answers in German', () {
      expect(l.tIn('en', 'hi', {'n': 'Max'}), 'Hallo Max');
    });

    test('Cyrillic input answers in Russian with placeholders filled', () {
      expect(l.tIn('ru', 'hi', {'n': 'Макс'}), 'Привет Макс');
    });

    test('missing key in the other language falls back to the app text', () {
      l.debugSetStrings('de', {'only': 'Nur Deutsch'}, others: {'ru': {}});
      expect(l.tIn('ru', 'only'), 'Nur Deutsch');
    });
  });
}
