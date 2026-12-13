import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ibiti_guardian/models/app_settings.dart';
import 'package:ibiti_guardian/models/assistant_directive.dart';
import 'package:ibiti_guardian/models/assistant_response.dart';
import 'package:ibiti_guardian/services/assistant/guardian_assistant_service.dart';
import 'package:ibiti_guardian/services/assistant/ui_command_bus.dart';
import 'package:ibiti_guardian/services/exchanges/exchange_account_store.dart';
import 'package:ibiti_guardian/services/exchanges/exchange_interface.dart';
import 'package:ibiti_guardian/services/exchanges/exchange_order_history_store.dart';
import 'package:ibiti_guardian/services/market/market_data_service.dart';
import 'package:ibiti_guardian/services/market/market_live_engine.dart';
import 'package:ibiti_guardian/services/market/market_memory_service.dart';
import 'package:ibiti_guardian/services/policy/delegation_controller.dart';
import 'package:ibiti_guardian/services/security/ai_action_gate.dart';
import 'package:ibiti_guardian/services/security/ai_control_service.dart';
import 'package:ibiti_guardian/services/settings/settings_service.dart';
import 'package:ibiti_guardian/services/vault/epk_policy_manager.dart';
import 'package:ibiti_guardian/services/vault/ibiti_vault_service.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../helpers/i18n_test_strings.dart';

/// «Ручной»: the prepared exchange order window opens only on an exchange
/// the user has connected and that trades the coin. The market list's price
/// source (here Binance) is not that.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => loadTestStrings());

  late List<UICommand> commands;
  StreamSubscription<UICommand>? sub;
  final store = ExchangeAccountStore.instance;
  final assistant = GuardianAssistantService.instance;

  void connect(String exchange) {
    store.setTestOverride('cex_${exchange}_api_key', 'key');
    store.setTestOverride('cex_${exchange}_api_secret', 'secret');
  }

  void livePrice(String exchange, double price) {
    MarketLiveEngine.instance.pushTick(
      exchange,
      'SOLUSDT',
      LiveTicker(
        symbol: 'SOLUSDT',
        baseAsset: 'SOL',
        quoteAsset: 'USDT',
        lastPrice: price,
        priceChangePercent24h: 1,
        volume24h: 1000,
        quoteVolume24h: 100000,
      ),
    );
  }

  // The owner's case was in the general chat.
  Future<AssistantResponse> ask(String text) async {
    final r =
        await assistant.process(text, source: AssistantInputSource.generalChat);
    await Future<void>.delayed(Duration.zero); // the bus delivers async
    return r;
  }

  List<UICommand> windows() =>
      commands.where((c) => c.target == 'cex_trade').toList();

  setUp(() async {
    commands = [];
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    ExchangeOrderHistoryStore.instance.resetForTest();
    IBITIVaultService.instance.setVaultCreatedForTest(
      evmAddress: '0x9999999999999999999999999999999999999999',
    );
    await EPKPolicyManager.instance.resumeProtection();
    AiActionGate.instance.resetForTest();
    AiActionGate.instance.foregroundOverride = () => true;
    sub = UICommandBus.instance.commands.listen(commands.add);
    SettingsService.instance.settingsForTest = AppSettings(
      openaiApiKey: null,
      isNeuralOperatorEnabled: false,
    );
    for (final name in const [
      'xyz.luan/audioplayers.global',
      'xyz.luan/audioplayers'
    ]) {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(MethodChannel(name), (_) async => null);
    }
    MarketLiveEngine.instance.clearForTest();
    MarketDataService.instance.clearForTest();
    // The market list quotes SOL from Binance, where nothing is connected.
    MarketDataService.instance.mergeExchangeData({
      'binance:SOLUSDT': MarketAsset(
        id: 'solana-binance',
        symbol: 'SOL',
        name: 'Solana',
        imageUrl: '',
        price: 100,
        change24h: 1,
        marketCap: 1000000,
        volume: 50000,
        rank: 5,
        sparkline: const [],
        high24h: 105,
        low24h: 98,
        change7d: 2,
        change30d: 5,
        networkGroup: 'Solana',
        sourceId: 'binance',
        sourcePair: 'SOLUSDT',
        sourceUpdatedAt: DateTime.now(),
      ),
    });
    store.clearTestOverrides();
    AiControlService.instance.setSettingsForTest(const AiControlSettings(
      mode: AiMode.guarded,
      activeSources: ['mexc', 'gateio'],
      dailyLimit: 500000,
    ));
    MarketMemoryService.instance.clearForTest();
    DelegationController.instance.resetUsageForTest();
    assistant.clearFollowUpForTest();
  });

  tearDown(() async {
    await sub?.cancel();
    AiActionGate.instance.resetForTest();
    store.clearTestOverrides();
    assistant.clearFollowUpForTest();
  });

  test('the one connected exchange that trades the coin gets the window',
      () async {
    connect('mexc');
    livePrice('mexc', 101);
    livePrice('binance', 100);

    final r = await ask('купи SOL на 50 долларов');

    expect(windows(), hasLength(1));
    expect(windows().single.payload?['exchangeId'], 'mexc');
    expect(windows().single.payload?['price'], 101.0,
        reason: 'the price of the exchange the order goes to');
    expect(r.message, contains('MEXC'));
  });

  test('with no exchange connected no window opens and the answer says why',
      () async {
    livePrice('binance', 100);

    final r = await ask('купи SOL на 50 долларов');

    expect(windows(), isEmpty);
    expect(r.message, contains('Ни одна биржа не подключена'));
  });

  test('a connected exchange without the coin\'s price opens no window',
      () async {
    connect('mexc');

    final r = await ask('купи SOL на 50 долларов');

    expect(windows(), isEmpty);
    expect(r.message, contains('MEXC'));
    expect(r.message, contains('нет цены SOL'));
  });

  test('two connected exchanges: asked once, the answer opens that one',
      () async {
    connect('mexc');
    connect('gateio');
    livePrice('mexc', 101);
    livePrice('gateio', 102);

    final asked = await ask('купи SOL на 50 долларов');
    expect(windows(), isEmpty);
    expect(asked.message, 'На какой бирже купить SOL: MEXC или Gate.io?');

    final r = await ask('на гейте');
    expect(windows(), hasLength(1));
    expect(windows().single.payload?['exchangeId'], 'gateio');
    expect(windows().single.payload?['price'], 102.0);
    expect(r.message, contains('GATEIO'));
  });

  test('an exchange named in the request is used only when connected',
      () async {
    connect('mexc');
    livePrice('mexc', 101);
    livePrice('binance', 100);

    final r = await ask('купи SOL на 50 долларов на бинансе');

    expect(windows(), isEmpty);
    expect(r.message, contains('Binance не подключена'));

    final ok = await ask('купи SOL на 50 долларов на MEXC');
    expect(windows().single.payload?['exchangeId'], 'mexc');
    expect(ok.message, contains('MEXC'));
  });
}
