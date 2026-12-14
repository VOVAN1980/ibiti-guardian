// «Переведи на мой адрес, мой LVS, $1» by voice (2026-12-14, on the phone):
// the assistant took «LVS» for a coin to buy, asked «какой токен?», answered
// «1 USDT» in English and never started the transfer. Now:
//  * every everyday transfer verb is a transfer, with the amount anywhere in
//    the phrase; dollars are USDT (or the one dollar coin held);
//  * a transfer never goes to the exchange trade resolver;
//  * the contact is found by its name in Russian letters («ЛВС» = «LVS»),
//    with or without «мой»;
//  * an answer of only numbers and tickers keeps the conversation language.
//
// Run: flutter test test/services/assistant/voice_transfer_to_contact_test.dart

import 'package:flutter_test/flutter_test.dart';
import 'package:ibiti_guardian/models/app_settings.dart';
import 'package:ibiti_guardian/models/intent_data.dart';
import 'package:ibiti_guardian/services/assistant/contact_matcher.dart';
import 'package:ibiti_guardian/services/assistant/guardian_assistant_service.dart';
import 'package:ibiti_guardian/services/assistant/holdings.dart';
import 'package:ibiti_guardian/services/assistant/holdings_source.dart';
import 'package:ibiti_guardian/services/assistant/language_detector.dart';
import 'package:ibiti_guardian/services/intents/intent_parser.dart';
import 'package:ibiti_guardian/services/settings/settings_service.dart';
import 'package:ibiti_guardian/services/wallet/address_book_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/i18n_test_strings.dart';

const _lvs = '0x1111111111111111111111111111111111111111';
const _mex = '0x2222222222222222222222222222222222222222';
const _metamask = '0x3333333333333333333333333333333333333333';

const _book = [
  AddressEntry(label: 'Мой LVS', address: _lvs),
  AddressEntry(label: 'MEX', address: _mex),
  AddressEntry(label: 'Мой Метамаск 1', address: _metamask),
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('the parser: everyday transfers', () {
    void expectTransfer(String text, double amount, String? token,
        {String? to}) {
      final i = IntentParser.parse(text);
      expect(i.type, IntentType.sendAsset, reason: text);
      expect(i.amount, amount, reason: text);
      expect(i.tokenSymbol, token, reason: text);
      expect(i.toAddress, to, reason: text);
    }

    test('the owner\'s phrases: 1 USDT, the contact left to the book', () {
      expectTransfer('переведи на мой адрес, мой LVS, \$1', 1, 'USDT');
      expectTransfer('отправь 1 доллар на мой адрес, Мой LVS', 1, 'USDT');
      expectTransfer('Переведи на мой адрес. Мой ЛВС. 1 доллар.', 1, 'USDT');
      expectTransfer('переведи 1 USDT на Мой LVS', 1, 'USDT');
    });

    test('other verbs, dollar forms, slang and Russian tickers', () {
      expectTransfer('скинь маме сотку', 100, 'USDT');
      expectTransfer('перекинь Саше 5 баксов', 5, 'USDT');
      expectTransfer('закинь маме 10\$', 10, 'USDT');
      expectTransfer('переведите 2,5 usd Ивану', 2.5, 'USDT');
      expectTransfer('переведи 0.1 бнб Саше', 0.1, 'BNB');
      expectTransfer('скинь 0.5 BNB на MEX', 0.5, 'BNB');
      expectTransfer('переведи Саше 7', 7, null);
    });

    test('USDC said any way; a named coin beats «доллар»', () {
      for (final text in [
        'переведи 5 USDC на мой LVS',
        'переведи 5 юсдс на мой лвс',
        'переведи 5 юсдиси на мой лвс',
        'переведи 5 ю эс ди си на лвс',
        'переведи пять юсдс на мой лвс',
        'переведи 5 долларов в USDC на мой лвс',
        'отправь 5 юсдс на мой LVS',
        'отправь 5 USDC на мой LVS',
      ]) {
        expectTransfer(text, 5, 'USDC');
      }
      expectTransfer('скинь три тезера Саше', 3, 'USDT');
    });

    test('«\$5 в BNB» is five dollars of BNB, never 5 BNB: no amount', () {
      final i = IntentParser.parse('переведи \$5 в BNB на лвс');
      expect(i.type, IntentType.sendAsset);
      expect(i.tokenSymbol, 'BNB');
      expect(i.amount, isNull);
    });

    test(
        'a coin without an amount is no transfer: «переведи текст про биткоин»',
        () {
      expect(IntentParser.parse('переведи текст про биткоин').type,
          isNot(IntentType.sendAsset));
    });

    test('an address in the phrase is the recipient, never an amount', () {
      expectTransfer('переведи 3 USDT на $_mex', 3, 'USDT', to: _mex);
      expectTransfer('переведи на $_mex 4 доллара', 4, 'USDT', to: _mex);
    });

    test('«переведи на английский», history and «мой адрес» are no transfer',
        () {
      for (final text in [
        'переведи на английский',
        'переведи это на английский язык',
        'скинь фото',
      ]) {
        expect(IntentParser.parse(text).type, isNot(IntentType.sendAsset),
            reason: text);
      }
      expect(IntentParser.parse('покажи историю переводов').type,
          IntentType.showHistory);
      expect(
          IntentParser.parse('покажи мой адрес').type, IntentType.showAddress);
    });

    test('«отправь USDT» opens a USDT transfer; «отправь email» does not', () {
      final usdt = IntentParser.parse('отправь USDT');
      expect(usdt.type, IntentType.sendAsset);
      expect(usdt.tokenSymbol, 'USDT');
      expect(IntentParser.parse('отправь email').tokenSymbol, isNull);
    });

    test('older «отправь … на 0x…» phrases read as before', () {
      expectTransfer('отправь 10 USDT на $_mex', 10, 'USDT', to: _mex);
    });
  });

  group('contacts', () {
    List<String> found(String text) =>
        ContactMatcher.match(text, _book).map((e) => e.label).toList();

    test('«ЛВС» from speech recognition is the contact «LVS»', () {
      expect(found('переведи на мой адрес мой ЛВС 1 доллар'), ['Мой LVS']);
      expect(found('переведи на мой адрес, мой LVS, \$1'), ['Мой LVS']);
    });

    test('«мой» is not needed, and alone names nobody', () {
      expect(found('скинь на LVS 5 долларов'), ['Мой LVS']);
      expect(found('переведи на мой адрес 5 долларов'), isEmpty);
      expect(found('отправь на мой метамаск 1 доллар'), ['Мой Метамаск 1']);
    });
  });

  group('the assistant', () {
    final svc = GuardianAssistantService.instance;

    setUpAll(() async {
      SharedPreferences.setMockInitialValues({});
      SettingsService.instance.settingsForTest = AppSettings(
        languageCode: 'ru',
        openaiApiKey: null,
        isNeuralOperatorEnabled: false,
      );
      for (final e in _book) {
        await AddressBookService.instance.add(e.label, e.address);
      }
    });

    setUp(() => loadTestStrings(appLang: 'ru'));
    tearDown(() => HoldingsSource.holdingsForTest = null);

    TokenHolding held(String symbol, double balance) =>
        TokenHolding(symbol: symbol, networks: [
          NetworkHolding(chainKey: 'bsc', balance: balance, usd: balance)
        ]);

    test('the owner\'s phrase: 1 USDT to «Мой LVS», not a trade', () async {
      HoldingsSource.holdingsForTest = [held('USDT', 1.15), held('BNB', 0.002)];
      for (final text in [
        'переведи на мой адрес, мой LVS, \$1',
        'Переведи на мой адрес. Мой ЛВС. 1 доллар.',
      ]) {
        expect(GuardianAssistantService.isTransferCommandForTest(text), true,
            reason: text);
        final intent = await svc.sendIntentForTest(text);
        expect(intent.type, IntentType.sendAsset, reason: text);
        expect(intent.toAddress, _lvs, reason: text);
        expect(intent.tokenSymbol, 'USDT', reason: text);
        expect(intent.amount, 1, reason: text);
      }
    });

    test('trades still go to the trade resolver', () {
      expect(
          GuardianAssistantService.isTransferCommandForTest('купи BTC на 10\$'),
          false);
      expect(GuardianAssistantService.isTransferCommandForTest('продай SOL'),
          false);
    });

    test('dollars: USDT when held, else the one dollar coin held', () async {
      HoldingsSource.holdingsForTest = [held('USDC', 20)];
      final usdc = await svc.sendIntentForTest('скинь на LVS 5 долларов');
      expect(usdc.tokenSymbol, 'USDC');

      HoldingsSource.holdingsForTest = [held('USDC', 20), held('DAI', 3)];
      final two = await svc.sendIntentForTest('скинь на LVS 5 долларов');
      expect(two.tokenSymbol, 'USDT'); // two to choose from: not guessed

      // «5 USDT» said as USDT stays USDT.
      HoldingsSource.holdingsForTest = [held('USDC', 20)];
      final named = await svc.sendIntentForTest('переведи 5 USDT на LVS');
      expect(named.tokenSymbol, 'USDT');
    });
  });

  group('the reply language', () {
    setUp(() {
      loadTestStrings(appLang: 'ru');
      LanguageDetector.resetForTest();
    });

    test('«1 USDT» after Russian is answered in Russian', () {
      expect(LanguageDetector.detect('какой токен перевести?'), 'ru');
      expect(LanguageDetector.detect('1 USDT'), 'ru');
      expect(LanguageDetector.detect('\$5'), 'ru');
    });

    test('after English it stays English; with nothing said, the app language',
        () {
      expect(LanguageDetector.detect('1 USDT'), 'ru'); // app language
      expect(LanguageDetector.detect('send it to Sasha'), 'en');
      expect(LanguageDetector.detect('5 BNB'), 'en');
    });
  });
}
