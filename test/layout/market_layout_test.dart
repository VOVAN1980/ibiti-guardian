// Market windows and screens — the exchange terminal, a CEX spot order
// window, the «connect an exchange» window, a coin's detail screen and its
// price alert and TP / SL sheets — at
// every phone / tablet size, with system bar insets and the system font at
// 100 % and 130 %. Each shows the exchange's country strip
// (ExchangeRegionWarning) at its longest (fakeRestrictedRegion). The market
// tab itself is checked in tabs_layout_test.dart.
//
// Run: flutter test test/layout/market_layout_test.dart
// Survey (all cases, report only):
//   flutter test test/layout/market_layout_test.dart --dart-define=LAYOUT_SURVEY=true
// Report: build/layout_report/market.md

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ibiti_guardian/screens/market_command/exchange_terminal_screen.dart';
import 'package:ibiti_guardian/screens/market_command/market_token_detail_screen.dart';
import 'package:ibiti_guardian/screens/market_command/widgets/cex_spot_trade_modal.dart';
import 'package:ibiti_guardian/screens/market_command/widgets/connect_exchange_modal.dart';
import 'package:ibiti_guardian/screens/market_command/widgets/exchange_region_warning.dart';
import 'package:ibiti_guardian/services/exchanges/exchange_interface.dart';
import 'package:ibiti_guardian/services/market/market_data_service.dart';
import 'package:ibiti_guardian/services/region/region_service.dart';

import 'layout_fixtures.dart';
import 'layout_harness.dart';

const _sol = MarketAsset(
  id: 'sol',
  symbol: 'SOL',
  name: 'Solana',
  imageUrl: '',
  price: 231.77,
  change24h: 12.8,
  marketCap: 110e9,
  volume: 4.2e9,
  rank: 6,
  sparkline: [],
  high24h: 240.12,
  low24h: 201.5,
  change7d: 18.4,
  change30d: -6.2,
  networkGroup: 'Solana',
  sourceId: 'mexc',
  sourcePair: 'SOL-USDT',
);

Future<void> _setUp() async {
  await fakeWalletState();
  fakeMarketMovers();
  fakeRestrictedRegion();
}

Future<void> _tearDown() async {
  await stopMarketServices();
  await resetWalletState();
  resetRegion();
}

/// Pushes SOL's detail screen, waits for it, then runs [then] (taps that
/// open one of its sheets).
Future<void> _onTokenDetail(WidgetTester tester, BuildContext home,
    Future<void> Function() then) async {
  await pushPage(() => const MarketTokenDetailScreen(asset: _sol))(
      tester, home);
  await settleFrames(tester);
  await then();
  await scrollAllToStart(tester);
}

LayoutScreen _market(String id, String title,
        Future<void> Function(WidgetTester tester, BuildContext home) open) =>
    LayoutScreen(
      id: id,
      title: title,
      setUp: _setUp,
      tearDown: _tearDown,
      open: open,
    );

void main() {
  layoutSuite(
    'market',
    [
      _market(
          'exchange_terminal',
          'ExchangeTerminalScreen(mexc) (pushed)',
          pushPage(
              () => const ExchangeTerminalScreen(exchangeId: ExchangeId.mexc))),
      _market(
          'cex_trade',
          'CexSpotTradeModal.show (buy SOL on MEXC)',
          (tester, home) async => CexSpotTradeModal.show(home,
              asset: _sol, isBuy: true, initialAmount: 1250.5)),
      _market(
          'connect_exchange',
          'ConnectExchangeModal.show(mexc)',
          (tester, home) async =>
              ConnectExchangeModal.show(home, exchangeId: 'mexc')),
      _market('market_token_detail', 'MarketTokenDetailScreen (pushed)',
          pushPage(() => const MarketTokenDetailScreen(asset: _sol))),
      _market(
          'region_why',
          'showRegionWhySheet (all four exchanges restricted)',
          // Not awaited: the sheet's future ends only when it is closed.
          (tester, home) async => unawaited(showRegionWhySheet(
              home,
              RegionService.instance
                  .warningsFor(const ['mexc', 'binance', 'gate', 'okx'])))),
      _market(
          'price_alert',
          'MarketTokenDetailScreen → bell → price alert sheet',
          (tester, home) => _onTokenDetail(tester, home, () async {
                await tapFound(
                    tester, find.byIcon(Icons.notifications_none_rounded));
                await expectShown(tester, tr('priceAlertTitle'));
              })),
      _market(
          'tp_sl',
          'MarketTokenDetailScreen → TP / SL «Add» → TP / SL sheet',
          (tester, home) => _onTokenDetail(tester, home, () async {
                await tapText(tester, tr('mktTpSlAdd'));
                await expectShown(tester, tr('tpSlTitle'));
              })),
    ],
    warmUp: warmUpWallet,
  );
}
