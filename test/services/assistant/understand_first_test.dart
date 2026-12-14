// «Обменяй USDT на USDC, но чтобы в итоге я получил 1 USDC» (2026-12-14, on
// the phone, «Автономный»): the rules read the message before the model and
// put 1 USDC on the paying side; the chat understood the wish but could not
// carry it out; the swap the owner then made himself was blocked as «a scam
// address» (the feed flags the 0x AllowanceHolder). Now:
//  * the model reads the whole message first and returns one command; the
//    app takes a transfer / swap / buy / sell from it, and runs any other
//    request as the plain command it wrote;
//  * «to receive exactly N» becomes the amount to pay from live quotes;
//  * a story or a question never becomes a money action;
//  * the wallet's own swap routers are never flagged as scams.
//
// No real network: the model and the quotes are mocked.
//
// Run: flutter test test/services/assistant/understand_first_test.dart

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:ibiti_guardian/config/official_swap_routers.dart';
import 'package:ibiti_guardian/models/app_settings.dart';
import 'package:ibiti_guardian/models/assistant_directive.dart';
import 'package:ibiti_guardian/models/intent_data.dart';
import 'package:ibiti_guardian/models/transaction_request.dart';
import 'package:ibiti_guardian/services/assistant/command_understanding.dart';
import 'package:ibiti_guardian/services/assistant/guardian_assistant_service.dart';
import 'package:ibiti_guardian/services/assistant/holdings.dart';
import 'package:ibiti_guardian/services/assistant/holdings_source.dart';
import 'package:ibiti_guardian/services/assistant/openai_chat_service.dart';
import 'package:ibiti_guardian/services/assistant/screen_context_service.dart';
import 'package:ibiti_guardian/services/assistant/ui_command_bus.dart';
import 'package:ibiti_guardian/services/execution/guardian_execution_controller.dart';
import 'package:ibiti_guardian/services/policy/validators/threat_feed_blocklist_validator.dart';
import 'package:ibiti_guardian/services/security/ai_control_service.dart';
import 'package:ibiti_guardian/services/settings/settings_service.dart';
import 'package:ibiti_guardian/services/swap/swap_provider.dart';
import 'package:ibiti_guardian/services/threat_intelligence_service.dart';
import 'package:ibiti_guardian/services/vault/epk_policy_manager.dart';
import 'package:ibiti_guardian/services/vault/ibiti_vault_service.dart';
import 'package:ibiti_guardian/services/wallet/address_book_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/i18n_test_strings.dart';

const _lvs = '0x1111111111111111111111111111111111111111';
const _me = '0x9999999999999999999999999999999999999999';
const _allowanceHolder = '0x0000000000001fF3684f28c67538d4D072C22734';

/// Quotes at a fixed rate: [rate] target per paying coin, minus 0.5%
/// slippage for the guaranteed minimum. Same decimals on both sides.
class _RateProvider implements SwapProvider {
  final double rate;
  final List<BigInt> asked = [];
  bool fail = false;
  _RateProvider(this.rate);

  @override
  Future<QuoteResponse> getQuote(QuoteRequest request) async {
    if (fail) throw const RouteNotFoundException('no route');
    asked.add(request.amount);
    final scale = BigInt.from(1000000);
    final expected =
        request.amount * BigInt.from((rate * 1000000).round()) ~/ scale;
    final min = expected * BigInt.from(995) ~/ BigInt.from(1000);
    return QuoteResponse(
      expectedOutputAmount: expected,
      minOutputAmount: min,
      routerAddress: _allowanceHolder,
      allowanceTarget: _allowanceHolder,
      calldata: Uint8List(0),
      nativeValue: BigInt.zero,
      priceImpactPct: 0.01,
      gasEstimate: BigInt.from(100000),
      approvalNeeded: false,
      providerName: 'test',
      quoteTimestamp: DateTime.now(),
      routeSummary: 'test',
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final svc = GuardianAssistantService.instance;
  final chat = OpenAIChatService.instance;
  final controller = GuardianExecutionController.instance;

  /// Every model request gets [reply] as its JSON; [requests] collects them.
  late List<Map<String, dynamic>> requests;
  void modelSays(Map<String, dynamic> reply, {int status = 200}) {
    requests = [];
    chat.httpClientForTest = MockClient((request) async {
      requests.add(jsonDecode(request.body) as Map<String, dynamic>);
      return http.Response(
        jsonEncode({
          'choices': [
            {
              'message': {'content': jsonEncode(reply)}
            }
          ]
        }),
        status,
        headers: {'content-type': 'application/json; charset=utf-8'},
      );
    });
  }

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    SettingsService.instance.settingsForTest = AppSettings(
      languageCode: 'ru',
      openaiApiKey: 'test_key',
      isNeuralOperatorEnabled: true,
    );
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    for (final name in [
      'xyz.luan/audioplayers.global',
      'xyz.luan/audioplayers',
    ]) {
      messenger.setMockMethodCallHandler(
          MethodChannel(name), (MethodCall call) async => null);
    }
    IBITIVaultService.instance.setVaultCreatedForTest(evmAddress: _me);
    await AddressBookService.instance.ready;
    await AddressBookService.instance.add('Мой LVS', _lvs);
  });

  setUp(() {
    loadTestStrings(appLang: 'ru');
    AiControlService.instance
        .setSettingsForTest(const AiControlSettings(mode: AiMode.guarded));
    ScreenContextService.instance.clearModal();
    chat.clearHistory();
  });

  tearDown(() {
    chat.httpClientForTest = null;
  });

  group('the model\'s reply', () {
    test('a swap to receive an exact amount', () {
      final c = UnderstoodCommand.fromJson({
        'action': 'swap',
        'pay': 'usdt',
        'receive': 'USDC',
        'amount': 1,
        'amountIs': 'receive',
      })!;
      expect(c.action, UnderstoodAction.swap);
      expect(c.pay, 'USDT');
      expect(c.receive, 'USDC');
      expect(c.amount, 1);
      expect(c.amountIs, UnderstoodAmount.receive);
    });

    test('junk is dropped, never guessed', () {
      final c = UnderstoodCommand.fromJson({
        'action': 'send',
        'token': 'LVS token',
        'amount': -5,
        'amountIs': 'lots',
        'exchange': 'fakeswap',
      })!;
      expect(c.token, isNull);
      expect(c.amount, isNull);
      expect(c.amountIs, isNull);
      expect(c.exchange, isNull);
      expect(UnderstoodCommand.fromJson({'action': 'launch rockets'}), isNull);
      expect(UnderstoodCommand.fromJson({'displayMessage': 'Хорошо.'}), isNull);
      expect(
          UnderstoodCommand.fromJson({'action': 'send', 'amount': '1,5'})!
              .amount,
          1.5);
    });

    test('the prompt carries the context, and is not the trade resolver\'s',
        () {
      final prompt =
          UnderstoodCommand.systemPrompt(UnderstoodCommand.contextBlock(
        aiMode: 'fullAutonomy',
        network: 'BNB Chain',
        screen: 'wallet',
        openWindow: 'wallet_swap',
        windowPay: 'USDT',
        walletCoins: const ['USDT 1.158', 'BNB 0.002'],
        contacts: const ['Мой LVS'],
        lastTurns: const ['owner: открой обмен'],
      ));
      expect(prompt, contains('wallet_swap (pay: USDT, receive: none)'));
      expect(prompt, contains('Мой LVS'));
      expect(prompt, contains('USDT 1.158'));
      // Older tests answer the trade resolver by this phrase.
      expect(prompt, isNot(contains('trading intent resolver')));
    });
  });

  group('«to receive exactly N»: the amount to pay from live quotes', () {
    late _RateProvider provider;
    setUp(() {
      provider = _RateProvider(0.998);
      controller.overrideSwapProvider(provider);
    });

    Future<double?> payFor(double receive, {double guess = 1}) =>
        controller.payAmountForReceive(
          sourceTokenAddress: '0x55d398326f99059fF775485246999027B3197955',
          sourceDecimals: 18,
          targetTokenAddress: '0x8AC76a51cc950d9822D68b83fE1Ad97B32Cd580d',
          targetDecimals: 18,
          receive: receive,
          firstGuess: guess,
        );

    test('at least 1 USDC arrives, without paying much more', () async {
      final pay = await payFor(1);
      expect(pay, isNotNull);
      // The guaranteed minimum of that amount reaches 1 USDC.
      expect(pay! * 0.998 * 0.995, greaterThanOrEqualTo(1));
      expect(pay, lessThan(1.02));
      expect(provider.asked.length, lessThanOrEqualTo(3));
    });

    test('a far-off first guess is corrected by the quoted rate', () async {
      final pay = await payFor(50, guess: 3);
      expect(pay! * 0.998 * 0.995, greaterThanOrEqualTo(50));
      expect(pay, lessThan(51));
    });

    test('no quote: null, nothing guessed', () async {
      provider.fail = true;
      expect(await payFor(1), isNull);
    });
  });

  group('the assistant reads the whole message first', () {
    late _RateProvider provider;
    setUp(() {
      provider = _RateProvider(0.998);
      controller.overrideSwapProvider(provider);
    });

    test('the owner\'s swap: USDT → USDC so that 1 USDC arrives', () async {
      modelSays({
        'action': 'swap',
        'pay': 'USDT',
        'receive': 'USDC',
        'amount': 1,
        'amountIs': 'receive',
      });
      final r = await svc.readForTest(
          'обменяй юсдт на юсдс, но что бы в итоге я получил 1 юсдс');
      final i = r!.intent!;
      expect(i.type, IntentType.swapAsset);
      expect(i.sourceTokenSymbol, 'USDT');
      expect(i.targetTokenSymbol, 'USDC');
      expect(i.amountMode, AmountMode.exactIn);
      expect(i.amount! * 0.998 * 0.995, greaterThanOrEqualTo(1));
      expect(r.preface, contains('не меньше 1 USDC'));
      expect(r.preface, contains('USDT'));
      // Only the reader was asked: no trade resolver.
      expect(requests, hasLength(1));
    });

    test(
        '«поставь…» with the swap window open: the coin selected there '
        'pays, and the window is only filled', () async {
      ScreenContextService.instance.setModal('wallet_swap');
      ScreenContextService.instance.setSelectedFromSymbol('USDT');
      modelSays({
        'action': 'swap',
        'receive': 'USDC',
        'amount': 1,
        'amountIs': 'receive',
        'fillWindow': true,
      });
      final r =
          await svc.readForTest('поставь так обмен что бы получить 1 юсдс');
      expect(r!.intent!.sourceTokenSymbol, 'USDT');
      expect(r.intent!.targetTokenSymbol, 'USDC');
      expect(r.fillWindow, isTrue);
      ScreenContextService.instance.setSelectedFromSymbol(null);
    });

    test('no quote: says so and asks how much to pay, never a guess', () async {
      provider.fail = true;
      modelSays({
        'action': 'swap',
        'pay': 'USDT',
        'receive': 'USDC',
        'amount': 1,
        'amountIs': 'receive',
      });
      final r = await svc.readForTest('обменяй USDT чтобы получить 1 USDC');
      expect(r!.intent, isNull);
      expect(r.answer, contains('сколько USDT отдать'));
    });

    test('«Советник»: no quote, no window, the refusal', () async {
      AiControlService.instance
          .setSettingsForTest(const AiControlSettings(mode: AiMode.manual));
      modelSays({
        'action': 'swap',
        'pay': 'USDT',
        'receive': 'USDC',
        'amount': 1,
        'amountIs': 'receive',
      });
      final r = await svc.readForTest('обменяй USDT чтобы получить 1 USDC');
      expect(r!.intent, isNull);
      expect(r.answer, isNotNull);
      expect(provider.asked, isEmpty);
    });

    test('a transfer to a contact the model named', () async {
      modelSays({
        'action': 'send',
        'token': 'USDT',
        'amount': 1,
        'amountIs': 'pay',
        'recipient': 'Мой LVS',
      });
      final r = await svc.readForTest('закинь на мой лвс один юсдт');
      expect(r!.intent!.type, IntentType.sendAsset);
      expect(r.intent!.toAddress, _lvs);
      expect(r.intent!.amount, 1);
      expect(r.intent!.tokenSymbol, 'USDT');
    });

    test('an address the model made up is never used', () async {
      modelSays({
        'action': 'send',
        'token': 'USDT',
        'amount': 1,
        'recipient': '0x2222222222222222222222222222222222222222',
      });
      final r = await svc.readForTest('отправь доллар туда же');
      expect(r!.intent!.toAddress, isNull);
    });

    test('a typed Tron address is used as typed (case matters)', () async {
      const typed = 'TQn9Y2khEsLJW1ChVWFMSMeRDow5KcbLSE';
      modelSays({
        'action': 'send',
        'token': 'USDT',
        'amount': 2,
        // The model changed one letter's case.
        'recipient': 'TQn9Y2khEsLJW1ChVWFMSMeRDow5KcbLSe',
      });
      final r = await svc.readForTest('отправь 2 USDT на $typed');
      expect(r!.intent!.toAddress, typed);
    });

    test('a story is never a transfer, whatever the model read', () async {
      modelSays({
        'action': 'send',
        'token': 'USDT',
        'amount': 5,
        'recipient': 'Мой LVS',
      });
      final r = await svc.readForTest('я вчера отправил на мой LVS 5 долларов');
      expect(r?.intent, isNull);
      expect(r?.trade, isNull);
      // Not even asked: a story needs no command.
      expect(requests, isEmpty);
    });

    test('a buy in dollars and a sell of everything', () async {
      modelSays({
        'action': 'buy',
        'token': 'btc',
        'amount': 10,
        'amountIs': 'usd',
      });
      final buy = (await svc.readForTest('возьми битка на десятку'))!.trade!;
      expect(buy.type, IntentType.buyAsset);
      expect(buy.tokenSymbol, 'BTC');
      expect(buy.amount, 10);
      expect(buy.isQuantity, isFalse);

      modelSays({'action': 'sell', 'token': 'SOL', 'amountIs': 'all'});
      final sell = (await svc.readForTest('слей всю солану'))!.trade!;
      expect(sell.type, IntentType.sellAsset);
      expect(sell.amount, -1);
      expect(sell.isQuantity, isTrue);
    });

    test('another request comes back as a plain command', () async {
      modelSays({'action': 'app', 'command': 'открой рынок'});
      final r = await svc.readForTest('глянь чё там по рынку');
      expect(r!.command, 'открой рынок');
    });

    test('… and the app carries it out', () async {
      final dispatched = <UICommand>[];
      final sub = UICommandBus.instance.commands.listen(dispatched.add);
      modelSays({'action': 'app', 'command': 'открой рынок'});
      await svc.process('глянь чё там по рынку',
          languageCode: 'ru', source: AssistantInputSource.voice);
      await Future<void>.delayed(Duration.zero);
      await sub.cancel();
      expect(dispatched.map((c) => c.target), contains('market'));
    });

    test('unclear: one question back', () async {
      modelSays({'action': 'unclear', 'ask': 'Что на что обменять?'});
      final r = await svc.process('сделай ту штуку',
          languageCode: 'ru', source: AssistantInputSource.voice);
      expect(r.message, 'Что на что обменять?');
    });

    test('a new command after «По какой монете?» is no answer to it',
        () async {
      TokenHolding held(String symbol, double balance) =>
          TokenHolding(symbol: symbol, networks: [
            NetworkHolding(chainKey: 'bsc', balance: balance, usd: balance)
          ]);
      HoldingsSource.holdingsForTest = [
        held('USDT', 2.65),
        held('BNB', 0.002),
        held('TRX', 3),
      ];
      try {
        modelSays({'action': 'app', 'command': 'покажи баланс'});
        await svc.process('глянь че там у меня по деньгам',
            languageCode: 'ru', source: AssistantInputSource.generalChat);
        modelSays({
          'action': 'send',
          'token': 'USDT',
          'amount': 1,
          'recipient': 'Мой LVS',
        });
        final r = await svc.process('закинь на мой лвс один юсдт',
            languageCode: 'ru', source: AssistantInputSource.generalChat);
        // The model read it (a transfer), not the balance follow-up.
        expect(requests, isNotEmpty);
        expect(r.message, isNot(contains('2,65')));
        expect(r.sourceIntent?.type, IntentType.sendAsset);
      } finally {
        HoldingsSource.holdingsForTest = null;
        svc.clearFollowUpForTest();
      }
    });

    test('no model answer: the rules decide, as before', () async {
      modelSays({'error': 'down'}, status: 500);
      expect(await svc.readForTest('переведи 1 USDT на Мой LVS'), isNull);
    });
  });

  group('the scam check never blocks the wallet\'s own swap routers', () {
    setUp(() {
      ThreatIntelligenceService.instance.debugReset();
      // The feed flags everything it is asked about.
      ThreatIntelligenceService.instance
          .debugUseClient(() => MockClient((_) async => http.Response(
              jsonEncode({
                'code': 1,
                'result': {
                  'phishing_activities': '1',
                  'stealing_attack': '1',
                  'data_source': 'GoPlus',
                }
              }),
              200)));
    });

    test('every official router passes; any other address is flagged',
        () async {
      final feed = ThreatIntelligenceService.instance;
      for (final r in officialSwapRouters) {
        expect(
            await feed.check(chainId: 56, address: r, chainKey: 'bsc'), isNull,
            reason: r);
      }
      expect(
          await feed.check(
              chainId: 56,
              address: '0x5555555555555555555555555555555555555555',
              chainKey: 'bsc'),
          isNotNull);
    });

    test('the AI card names the service, not the router address', () {
      expect(swapRouterName(_allowanceHolder), '0x');
      expect(swapRouterName(_allowanceHolder.toLowerCase()), '0x');
      expect(swapRouterName('JUP6LkbZbjS1jKKwapdHNy74zcZ3tLUZoi5QNyVTaV4'),
          'Jupiter');
      expect(swapRouterName('TNJVzGqKBWkJxJB5XYSqGAwUTV15U24pPq'), 'SunSwap');
      expect(swapRouterName('0x5555555555555555555555555555555555555555'),
          isNull);
    });

    test('a USDT → USDC swap through 0x is not «a scam address»', () async {
      final tx = TransactionRequest(
        type: TransactionType.swap,
        fromAddress: _me,
        toAddress: _allowanceHolder,
        spenderAddress: _allowanceHolder,
        chainId: 56,
        chainKey: 'bsc',
        sourceIntent: IntentData(type: IntentType.swapAsset, rawInput: 'test'),
      );
      final result = await const ThreatFeedBlocklistValidator()
          .validate(tx, const EpkState());
      expect(result.isValid, isTrue);
    });
  });
}
