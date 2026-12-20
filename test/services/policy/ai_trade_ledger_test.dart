// «AI Мандат» daily loss (maxDailyLossUsd) was stored and never checked
// (2026-12-18). AiTradeLedger measures what the AI's trades of today lost;
// past the limit the AI makes no new buys (ai_action_gate_test.dart).
//
// Run: flutter test test/services/policy/ai_trade_ledger_test.dart

import 'package:flutter_test/flutter_test.dart';
import 'package:ibiti_guardian/services/policy/ai_trade_ledger.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final ledger = AiTradeLedger.instance;
  late Map<String, double> prices;
  var now = DateTime.utc(2026, 12, 18, 12);

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    ledger.resetForTest();
    prices = {};
    now = DateTime.utc(2026, 12, 18, 12);
    ledger.priceOverride = (s) =>
        AiTradeLedger.stableSymbols.contains(s) ? 1 : prices[s];
    ledger.clock = () => now;
  });

  void buy(String s, double usd) =>
      ledger.record(symbol: s, isBuy: true, usd: usd);
  void sell(String s, double usd) =>
      ledger.record(symbol: s, isBuy: false, usd: usd);

  test('bought, then the price fell: the drop is the loss', () {
    prices['BTC'] = 50000;
    buy('BTC', 100);
    prices['BTC'] = 45000;
    expect(ledger.lossTodayUsd(), closeTo(10, 1e-9));
  });

  test('half sold lower, the rest still held lower', () {
    prices['SOL'] = 100;
    buy('SOL', 100); // 1 SOL
    prices['SOL'] = 90;
    sell('SOL', 45); // 0.5 SOL: −5
    prices['SOL'] = 80; // the other 0.5: −10
    expect(ledger.lossTodayUsd(), closeTo(15, 1e-9));
  });

  test('a winning coin offsets a losing one; never below zero', () {
    prices['ETH'] = 4000;
    prices['BNB'] = 600;
    buy('ETH', 100);
    buy('BNB', 100);
    prices['ETH'] = 3600; // −10
    prices['BNB'] = 624; // +4
    expect(ledger.lossTodayUsd(), closeTo(6, 1e-9));
    prices['BNB'] = 720; // +20
    expect(ledger.lossTodayUsd(), 0);
  });

  test('selling a coin not bought today counts nothing (cost unknown)', () {
    prices['SOL'] = 100;
    sell('SOL', 50);
    prices['SOL'] = 200;
    expect(ledger.lossTodayUsd(), 0);
  });

  test('stablecoins and coins without a price are not recorded', () {
    buy('USDT', 100);
    buy('USDC', 100);
    buy('NOPRICE', 100);
    expect(ledger.todayTrades, isEmpty);
  });

  test('a coin without a price now counts at cost', () {
    prices['PEPE'] = 0.00001;
    buy('PEPE', 50);
    prices.remove('PEPE');
    expect(ledger.lossTodayUsd(), 0);
  });

  test('yesterday does not count: the day is the UTC day', () {
    prices['BTC'] = 50000;
    now = DateTime.utc(2026, 12, 17, 23, 30);
    buy('BTC', 100);
    prices['BTC'] = 25000;
    expect(ledger.lossTodayUsd(), closeTo(50, 1e-9));
    now = DateTime.utc(2026, 12, 18, 0, 30);
    expect(ledger.lossTodayUsd(), 0);
    expect(ledger.todayTrades, isEmpty);
  });
}
