// Fakes shared by the layout tests: a created, unlocked vault with a
// realistic portfolio, offline config keys, approvals for Safe / Panic and a
// transaction history — so the screens show their full content, not an
// empty or "connect a wallet" state.

import 'dart:async';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:ibiti_guardian/models/approval.dart';
import 'package:ibiti_guardian/models/on_chain_tx.dart';
import 'package:ibiti_guardian/models/portfolio_summary.dart';
import 'package:ibiti_guardian/models/wallet_asset.dart';
import 'package:ibiti_guardian/screens/wallet/components/wallet_send_modal.dart';
import 'package:ibiti_guardian/screens/wallet/components/wallet_swap_modal.dart';
import 'package:ibiti_guardian/services/adapters/vault_portfolio_listener.dart';
import 'package:ibiti_guardian/services/ankr/ankr_config_service.dart';
import 'package:ibiti_guardian/services/etherscan/etherscan_config_service.dart';
import 'package:ibiti_guardian/services/exchanges/exchange_registry.dart';
import 'package:ibiti_guardian/services/history/tx_history_service.dart';
import 'package:ibiti_guardian/services/history/tx_history_source.dart';
import 'package:ibiti_guardian/services/market/exchange_market_bridge.dart';
import 'package:ibiti_guardian/services/market/market_data_service.dart';
import 'package:ibiti_guardian/services/market/price_alert_monitor.dart';
import 'package:ibiti_guardian/services/market/rocket_alert_service.dart';
import 'package:ibiti_guardian/services/region/region_service.dart';
import 'package:ibiti_guardian/services/region/region_signals.dart';
import 'package:ibiti_guardian/services/security/approval_scan_service.dart';
import 'package:ibiti_guardian/services/security/approval_source.dart';
import 'package:ibiti_guardian/services/security/system_status_service.dart';
import 'package:ibiti_guardian/services/vault/ibiti_vault_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

const kTestWallet = '0x1234567890abcdef1234567890abcdef12345678';
const kTestTron = 'TJYeasTPa6gpEEfYqFQDzaVdUgXqpLGb3G';
const kTestSolana = '7xKXtg2CW87d97TXJSDpbD5jBkheTqA83TZRuJosgAsU';
const _other = '0x2222222222222222222222222222222222222222';

/// A wallet with a few tokens, long names and large balances.
PortfolioSummary testPortfolio() {
  WalletAsset asset(String name, String symbol, double balance, double price,
          {bool native = false, String address = _other, double? change}) =>
      WalletAsset(
        name: name,
        symbol: symbol,
        address: native ? '' : address,
        balance: balance,
        priceUsd: price,
        valueUsd: balance * price,
        decimals: 18,
        isNative: native,
        chainId: 56,
        chainKey: 'bsc',
        priceChange24hPct: change ?? -3.25,
        valueChange24hUsd: balance * price * (change ?? -3.25) / 100,
      );
  final assets = [
    asset('BNB', 'BNB', 12.3456789, 612.45, native: true, change: 2.1),
    asset('Tether USD', 'USDT', 125430.55, 1.0,
        address: '0x55d398326f99059fF775485246999027B3197955', change: 0.01),
    asset('PancakeSwap Token', 'CAKE', 98765.4321, 2.34,
        address: '0x0E09FaBB73Bd3Ade0a17ECC321fD13a19e81cE82'),
    asset('Wrapped Ethereum (Binance-Peg)', 'ETH', 3.14159, 3456.78,
        address: '0x2170Ed0880ac9A755fd29B2688956BD959F933F8', change: 5.4),
    asset('IBITIcoin', 'IBITI', 1234567.89, 0.0123,
        address: '0x47F2FFCb164b2EeCCfb7eC436Dfb3E50E2E2Ef8b', change: -12.6),
  ];
  return PortfolioSummary(
    totalBalanceUsd: assets.fold(0.0, (a, b) => a + b.valueUsd),
    assetsCount: assets.length,
    allAssets: assets,
    address: kTestWallet,
    networkName: 'BNB Chain',
    chainKey: 'bsc',
    totalChangeUsd: -1234.56,
    totalChangePct: -0.73,
    hasPerformanceData: true,
  );
}

/// Approvals the Safe / Panic scan finds: one dangerous, one unknown, one DEX.
List<ApprovalData> testApprovals() => [
      ApprovalData(
        token: '0x55d398326f99059fF775485246999027B3197955',
        tokenSymbol: 'USDT',
        tokenName: 'Tether USD',
        spenderAddress: '0x3333333333333333333333333333333333333333',
        spender: 'Unknown contract (unverified, 2 days old)',
        allowance: BigInt.parse('115792089237316195423570985008687907853269'
            '984665640564039457584007913129639935'),
        walletAddress: kTestWallet,
        riskLevel: RiskLevel.danger,
        reputation: SpenderReputation.flagged,
      ),
      ApprovalData(
        token: '0x0E09FaBB73Bd3Ade0a17ECC321fD13a19e81cE82',
        tokenSymbol: 'CAKE',
        tokenName: 'PancakeSwap Token',
        spenderAddress: '0x4444444444444444444444444444444444444444',
        spender: 'Some yield aggregator',
        allowance: BigInt.from(1000000) * BigInt.from(10).pow(18),
        walletAddress: kTestWallet,
        riskLevel: RiskLevel.warning,
        reputation: SpenderReputation.unknown,
      ),
      ApprovalData(
        token: '0x2170Ed0880ac9A755fd29B2688956BD959F933F8',
        tokenSymbol: 'ETH',
        spenderAddress: '0x13f4EA83D0bd40E75C8222255bc855a974568Dd4',
        spender: 'PancakeSwap Smart Router v3',
        allowance: BigInt.from(5) * BigInt.from(10).pow(18),
        walletAddress: kTestWallet,
        isKnownDex: true,
        reputation: SpenderReputation.dex,
      ),
    ];

class _ApprovalsNow implements ApprovalSource {
  @override
  Future<List<ApprovalData>> fetch(String wallet,
          {required int chainId, String? targetTokenAddress}) async =>
      testApprovals();
}

/// Transaction history rows: receive, send, swap, approval, a failed one.
List<OnChainTx> testHistory() {
  final base = DateTime.utc(2026, 12, 10, 14, 30);
  OnChainTx tx(String hash, OnChainTxType type, int minutes,
          {double value = 0, String? symbol, bool ok = true}) =>
      OnChainTx(
        hash: hash,
        type: type,
        from: type == OnChainTxType.receive ? _other : kTestWallet,
        to: type == OnChainTxType.receive ? kTestWallet : _other,
        value: value,
        tokenSymbol: symbol,
        blockTimestamp: base.subtract(Duration(minutes: minutes)),
        isSuccess: ok,
        chainKey: 'bsc',
        feeNative: 0.000123456,
        feeSymbol: 'BNB',
      );
  return [
    tx('0xaaa1', OnChainTxType.receive, 5, value: 125430.55, symbol: 'USDT'),
    tx('0xaaa2', OnChainTxType.send, 65, value: 0.987654321, symbol: 'BNB'),
    tx('0xaaa3', OnChainTxType.approval, 600, symbol: 'CAKE'),
    tx('0xaaa4', OnChainTxType.send, 1440,
        value: 98765.4321, symbol: 'CAKE', ok: false),
    tx('0xaaa5', OnChainTxType.other, 2880),
    for (var i = 0; i < 12; i++)
      tx('0xbbb$i', OnChainTxType.receive, 3000 + i * 90,
          value: 1.5 + i, symbol: 'IBITI'),
  ];
}

class _HistoryNow implements TxHistorySource {
  @override
  String get name => 'layout-test';
  @override
  bool supports(String chainKey) => true;
  @override
  Future<bool> isConfigured() async => true;
  @override
  Future<HistoryPage> fetch(
          {required String address,
          required String chainKey,
          String? cursor}) async =>
      HistoryPage(cursor == null ? testHistory() : const [], null);
}

List<TxHistorySource>? _savedHistorySources;

/// Run once from setUpAll (real async): creating the portfolio listener
/// starts a refresh for the new address (offline in tests: zero balances);
/// it must finish before [fakeWalletState] puts the test portfolio in.
Future<void> warmUpWallet() async {
  SharedPreferences.setMockInitialValues({});
  FlutterSecureStorage.setMockInitialValues({});
  IBITIVaultService.instance.setVaultCreatedForTest(
    evmAddress: kTestWallet,
    tronAddress: kTestTron,
    solanaAddress: kTestSolana,
  );
  final listener = VaultPortfolioListener.instance;
  for (var i = 0; i < 100 && listener.isLoading; i++) {
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
  listener.setSummaryForTest(testPortfolio());
}

/// Vault created and unlocked, portfolio loaded, no network keys, prefs
/// and secure storage empty, voice guides muted.
Future<void> fakeWalletState() async {
  SharedPreferences.setMockInitialValues({});
  FlutterSecureStorage.setMockInitialValues({});
  IBITIVaultService.instance.setVaultCreatedForTest(
    evmAddress: kTestWallet,
    tronAddress: kTestTron,
    solanaAddress: kTestSolana,
  );
  VaultPortfolioListener.instance.setSummaryForTest(testPortfolio());
  AnkrConfigService.instance.setKeyForTest('');
  EtherscanConfigService.instance.setKeyForTest('');
  SystemStatusService.instance.resetForTest();
  WalletSendModal.voiceGuideMuted = true;
  WalletSwapModal.voiceGuideMuted = true;
  ApprovalScanService.sourceOverride = _ApprovalsNow();
  _savedHistorySources ??= TxHistoryService.sources;
  TxHistoryService.sources = [_HistoryNow()];
}

/// The last Safe / Panic scan found [testApprovals] (Command Center shows
/// its risk tiles from it).
void fakeLastScan() {
  ApprovalScanService.lastScannedApprovals = testApprovals();
  ApprovalScanService.lastScanTime = DateTime.utc(2026, 12, 12, 9);
  ApprovalScanService.lastRiskScore = 64;
  ApprovalScanService.hasRiskyApprovals = true;
}

Future<void> resetWalletState() async {
  ApprovalScanService.sourceOverride = null;
  ApprovalScanService.lastScannedApprovals = [];
  ApprovalScanService.lastScanTime = null;
  ApprovalScanService.lastRiskScore = null;
  ApprovalScanService.hasRiskyApprovals = false;
  if (_savedHistorySources != null) {
    TxHistoryService.sources = _savedHistorySources!;
  }
}

/// The market tab starts exchange sockets and monitors (singletons that
/// outlive the screen): stop them so no timer is left after a test.
Future<void> stopMarketServices() async {
  ExchangeMarketBridge.instance.stop();
  PriceAlertMonitor.instance.stop();
  RocketAlertService.instance.stop();
  // Not awaited: closing a socket never completes in the test's fake time;
  // each disconnect cancels its timers before it awaits.
  final registry = ExchangeRegistry.instance;
  for (final id in registry.availableExchanges) {
    unawaited(registry.serviceFor(id).disconnect());
  }
}

/// Exchange movers for the market tab (its feed is offline in tests).
void fakeMarketMovers() {
  MarketAsset mover(String symbol, String name, double price, double change,
          String source) =>
      MarketAsset(
        id: symbol.toLowerCase(),
        symbol: symbol,
        name: name,
        imageUrl: '',
        price: price,
        change24h: change,
        marketCap: price * 1e9,
        volume: 123456789,
        rank: 0,
        sparkline: const [],
        high24h: price * 1.1,
        low24h: price * 0.9,
        change7d: change * 2,
        change30d: change * 3,
        networkGroup: 'Multi-chain',
        sourceId: source,
        sourcePair: '$symbol-USDT',
      );
  MarketDataService.instance.mergeExchangeData({
    for (final m in [
      mover('BTC', 'Bitcoin', 104523.12, 2.35, 'binance'),
      mover('ETH', 'Ethereum', 3912.4, -1.2, 'mexc'),
      mover('SOL', 'Solana', 231.77, 12.8, 'okx'),
      mover('PEPE', 'Pepe', 0.00001234, 48.6, 'gateio'),
      mover('DOGE', 'Dogecoin', 0.4123, -7.9, 'binance'),
      mover('FARTCOIN', 'Fartcoin', 1.2345, 133.3, 'mexc'),
      mover('XRP', 'XRP', 2.4567, 0.5, 'okx'),
      mover('TON', 'Toncoin', 6.789, -15.25, 'gateio'),
    ])
      '${m.sourceId}:${m.sourcePair}': m,
  });
}

/// The exchanges' country strip (ExchangeRegionWarning) at its longest: an
/// address in Canada (all four exchanges do not serve it) and a SIM network
/// in mainland China — every exchange named, two country names.
void fakeRestrictedRegion() {
  RegionService.instance
      .debugSetSignals(RegionSignals(ipCountry: 'CA', networkCountry: 'CN'));
}

void resetRegion() => RegionService.instance.debugReset();
