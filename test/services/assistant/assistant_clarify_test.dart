// The assistant asks ONE precise question when a request is vague, with the
// real options from the wallet, and understands the short answer without
// asking again: a balance question without a coin, a send whose coin sits
// in several networks, a name two contacts share.
//
// Run: flutter test test/services/assistant/assistant_clarify_test.dart

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ibiti_guardian/models/app_settings.dart';
import 'package:ibiti_guardian/models/wallet_asset.dart';
import 'package:ibiti_guardian/services/assistant/guardian_assistant_service.dart';
import 'package:ibiti_guardian/services/assistant/holdings.dart';
import 'package:ibiti_guardian/services/assistant/holdings_source.dart';
import 'package:ibiti_guardian/services/security/ai_control_service.dart';
import 'package:ibiti_guardian/services/settings/settings_service.dart';
import 'package:ibiti_guardian/services/vault/ibiti_vault_service.dart';
import 'package:ibiti_guardian/services/wallet/address_book_service.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../helpers/i18n_test_strings.dart';

WalletAsset asset(String symbol, double balance, String chain) => WalletAsset(
      name: symbol,
      symbol: symbol,
      address: '',
      balance: balance,
      logoUrl: '',
      priceUsd: symbol.startsWith('USD') ? 1 : 600,
      valueUsd: symbol.startsWith('USD') ? balance : balance * 600,
      decimals: 18,
      chainId: 0,
      chainKey: chain,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => loadTestStrings());

  const vasya = '0x1111111111111111111111111111111111111111';
  const vasyaWork = '0x2222222222222222222222222222222222222222';
  final assistant = GuardianAssistantService.instance;
  final vault = IBITIVaultService.instance;

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    SettingsService.instance.settingsForTest = AppSettings(
      openaiApiKey: null,
      isNeuralOperatorEnabled: false,
    );
    await AddressBookService.instance.add('Вася', vasya);
    // The voice player is created on the way; it has no platform here.
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    for (final name in ['xyz.luan/audioplayers.global', 'xyz.luan/audioplayers']) {
      messenger.setMockMethodCallHandler(
          MethodChannel(name), (MethodCall call) async => null);
    }
  });

  setUp(() {
    vault.setVaultCreatedForTest(
        evmAddress: '0x9999999999999999999999999999999999999999');
    AiControlService.instance.setSettingsForTest(
      const AiControlSettings(
        mode: AiMode.guarded,
        allowedActions: [AiAction.openWindows, AiAction.send],
      ),
    );
    HoldingsSource.holdingsForTest = Holdings.fromAssets([
      asset('USDT', 35, 'bsc'),
      asset('USDT', 60, 'eth'),
      asset('BNB', 0.1, 'bsc'),
      asset('USDC', 20, 'base'),
    ]);
    assistant.clearFollowUpForTest();
  });

  tearDown(() async {
    HoldingsSource.holdingsForTest = null;
    assistant.clearFollowUpForTest();
    await AddressBookService.instance.remove(vasyaWork);
  });

  Future<dynamic> say(String text,
          {AssistantInputSource source = AssistantInputSource.generalChat}) =>
      assistant.process(text, languageCode: 'ru', source: source);

  group('balance', () {
    for (final source in [
      AssistantInputSource.generalChat,
      AssistantInputSource.voice,
    ]) {
      test('a vague question names the coins and asks once (${source.name})',
          () async {
        final q = await say('сколько у меня на счету?', source: source);
        expect(q.message,
            'У вас есть USDT, BNB и USDC, всего на \$175,00. '
            'По какой монете показать баланс?');

        final a = await say('USDT', source: source);
        expect(a.message,
            'У вас 95 USDT (≈ \$95,00): 60 в Ethereum и 35 в BNB Chain.');
      });
    }

    test('a named coin is answered at once, with its networks', () async {
      for (final text in ['сколько у меня USDT?', 'сколько у меня юсдт?']) {
        final r = await say(text, source: AssistantInputSource.voice);
        expect(r.message, contains('95 USDT'), reason: text);
        expect(r.message, contains('60 в Ethereum'), reason: text);
        expect(r.message, isNot(contains('По какой монете')), reason: text);
      }
    });

    test('"всего" answers the total', () async {
      await say('что у меня на счету?');
      final a = await say('всего');
      expect(a.message, 'Всего на кошельке ≈ \$175,00. Монет: 3.');
    });

    test('something else drops the question', () async {
      await say('сколько у меня на счету?');
      final r = await say('привет');
      expect(r.message, 'Привет. Чем помочь?');
      // The question is gone: "всего" is no longer read as its answer.
      final again = await say('всего');
      expect(again.message, isNot(startsWith('Всего на кошельке')));
    });
  });

  group('send to a contact', () {
    test('a coin in two networks: one question with both balances', () async {
      final q = await say('отправь Васе 20 USDT');
      expect(q.message,
          'Получатель: Вася. У вас 60 USDT в Ethereum и 35 USDT в BNB Chain. '
          'Из какой сети отправить 20 USDT?');
    });

    test('the answer picks the network and the send goes on', () async {
      await say('отправь Васе 20 USDT');
      final r = await say('из Ethereum');
      expect(vault.chainKey, 'eth');
      expect(r.message, isNot(contains('Из какой сети')));
      expect(r.message, isNot(contains('Хорошо, ничего не делаю')));
    });

    test('enough in one network only: no question, that network', () async {
      HoldingsSource.holdingsForTest = Holdings.fromAssets([
        asset('USDT', 35, 'bsc'),
        asset('USDT', 10, 'eth'),
      ]);
      final r = await say('отправь Васе 20 USDT');
      expect(r.message, isNot(contains('Из какой сети')));
      expect(vault.chainKey, 'bsc');
    });

    test('"отмена" answers the question and nothing is sent', () async {
      await say('отправь Васе 20 USDT');
      final r = await say('отмена');
      expect(r.message, 'Хорошо, ничего не делаю.');
    });

    test('a no in any app language answers the question too', () async {
      for (final no in [
        'Нет.', 'no', 'Nein!', 'いいえ', 'không', 'Hayır', 'لا', 'नहीं', '取消',
        '아니요', 'tidak', 'nie', 'non', 'não', 'ні',
      ]) {
        await say('отправь Васе 20 USDT');
        final r = await say(no);
        expect(r.message, 'Хорошо, ничего не делаю.', reason: no);
      }
    });

    test('"no problem" is not a no: the question is not dropped', () async {
      await say('отправь Васе 20 USDT');
      final r = await say('no problem');
      expect(r.message, isNot('Хорошо, ничего не делаю.'));
    });

    test('two contacts share the name: asks who, then goes on', () async {
      await AddressBookService.instance.add('Вася Работа', vasyaWork);
      // "Васе" alone matches «Вася» only: the longer label needs both words.
      final plain = await say('отправь Васе 20 USDT');
      expect(plain.message, contains('Получатель: Вася.'));
      assistant.clearFollowUpForTest();

      await AddressBookService.instance.add('Вася', vasyaWork);
      final q = await say('отправь Васе 20 USDT');
      expect(q.message, contains('несколько подходящих контактов'));
      final r = await say('первый');
      // The contact is known now; the next question is the network one.
      expect(r.message, contains('Из какой сети отправить 20 USDT?'));
    });
  });
}
