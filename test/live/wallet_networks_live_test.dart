// Live check of the wallet's own code against the real networks, read-only:
// balances (native + known tokens), prices, transaction history, Safe Scan
// approvals and a swap quote, for every network in PrivyChainRegistry.
// Nothing is signed or sent. Skipped unless LIVE_EVM_ADDRESS is set.
//
// Run: LIVE_EVM_ADDRESS=0x… [LIVE_SOL_ADDRESS=…] [LIVE_TRON_ADDRESS=…] \
//      flutter test test/live/wallet_networks_live_test.dart

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ibiti_guardian/config/privy_chain_registry.dart';
import 'package:ibiti_guardian/models/intent_data.dart';
import 'package:ibiti_guardian/models/wallet_asset.dart';
import 'package:ibiti_guardian/services/adapters/portfolio_adapter.dart';
import 'package:ibiti_guardian/services/history/tx_history_service.dart';
import 'package:ibiti_guardian/services/security/approval_scan_service.dart';
import 'package:ibiti_guardian/services/swap/jupiter_swap_provider.dart';
import 'package:ibiti_guardian/services/swap/sunswap_provider.dart';
import 'package:ibiti_guardian/services/swap/swap_provider.dart';
import 'package:ibiti_guardian/services/swap/zerox_swap_provider.dart';
import 'package:ibiti_guardian/services/wallet/wallet_price_enricher.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// USDT per EVM network (well-known contracts), for the swap quote.
const _usdt = <String, String>{
  'bsc': '0x55d398326f99059fF775485246999027B3197955',
  'eth': '0xdAC17F958D2ee523a2206206994597C13D831ec7',
  'polygon': '0xc2132D05D31c914a87C6611C10748AEb04B58e8F',
  'arbitrum': '0xFd086bC7CD5C481DCC9C85ebE478A1C0b69FCbb9',
  'base': '0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913', // USDC on Base
};

String _short(Object e) {
  final s = e.toString().replaceAll('\n', ' ');
  return s.length > 160 ? '${s.substring(0, 160)}…' : s;
}

Future<String> _step(String name, Future<String> Function() run) async {
  try {
    final r = await run().timeout(const Duration(seconds: 40));
    return 'OK   $name: $r';
  } catch (e) {
    return 'FAIL $name: ${_short(e)}';
  }
}

void main() {
  final evm = Platform.environment['LIVE_EVM_ADDRESS'];
  final sol = Platform.environment['LIVE_SOL_ADDRESS'] ??
      // A public Solana address (code path only, not the owner's).
      'vines1vzrYbzLMRdu58ou5XTby4qAqVRLmqo36NKPTg';
  final tron = Platform.environment['LIVE_TRON_ADDRESS'] ??
      // A public Tron address (code path only, not the owner's).
      'TNaRAoLUyYEV2uF7GUrzSjRQTU8v5ZJ5VR';

  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    // flutter_test blocks real HTTP; this check needs the real networks.
    HttpOverrides.global = null;
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
  });

  test('every network, read-only', () async {
    final report = <String>[];
    for (final chain in PrivyChainRegistry.supportedChains) {
      final key = chain.chainKey;
      final address = chain.isEvm ? evm! : (key == 'solana' ? sol : tron);
      report.add('=== ${chain.displayName} ($key) ===');
      List<WalletAsset> assets = const [];

      report.add(await _step('balances', () async {
        assets = await PortfolioAdapter.instance.fetchAssets(address, key);
        final shown = assets
            .where((a) => a.balance > 0)
            .map((a) => '${a.symbol}=${a.balance}')
            .join(', ');
        return '${assets.length} assets; non-zero: ${shown.isEmpty ? 'none' : shown}';
      }));

      report.add(await _step('prices', () async {
        final enriched = await WalletPriceEnricher.instance.enrich(assets);
        final priced = enriched.where((a) => a.priceUsd > 0).length;
        return '$priced of ${enriched.length} assets priced; '
            '${enriched.map((a) => '${a.symbol}=\$${a.priceUsd.toStringAsFixed(4)}').join(', ')}';
      }));

      report.add(await _step('history', () async {
        final page =
            await TxHistoryService.fetch(address: address, chainKey: key);
        return '${page.transactions.length} transactions on the first page';
      }));

      if (chain.isEvm) {
        report.add(await _step('safe scan (approvals)', () async {
          final list = await ApprovalScanService.scan(address,
              chainId: chain.evmChainId, publishResult: false);
          return '${list.length} approvals read';
        }));
      }

      report.add(await _step('swap quote', () async {
        final SwapProvider provider;
        final QuoteRequest request;
        if (chain.isEvm) {
          provider = ZeroXSwapProvider.instance;
          request = QuoteRequest(
            sourceTokenAddress: ZeroXSwapProvider.nativeTokenSentinel,
            targetTokenAddress: _usdt[key]!,
            amount: BigInt.from(10).pow(15), // 0.001 of the network's coin
            amountMode: AmountMode.exactIn,
            slippageBps: 100,
            chainId: chain.evmChainId!,
            userAddress: address,
          );
        } else if (key == 'solana') {
          provider = JupiterSwapProvider.instance;
          request = QuoteRequest(
            sourceTokenAddress: JupiterSwapProvider.wrappedSolMint,
            targetTokenAddress: 'Es9vMFrzaCERmJfrF4H2FYD4KCoNkY11McCe8BenwNYB',
            amount: BigInt.from(10000000), // 0.01 SOL
            amountMode: AmountMode.exactIn,
            slippageBps: 100,
            chainId: 0,
            userAddress: address,
          );
        } else {
          provider = SunSwapProvider.instance;
          request = QuoteRequest(
            sourceTokenAddress: '',
            targetTokenAddress: 'TR7NHqjeKQxGTCi8q8ZY4pL8otSzgjLj6t', // USDT
            amount: BigInt.from(10000000), // 10 TRX
            amountMode: AmountMode.exactIn,
            slippageBps: 100,
            chainId: 0,
            userAddress: address,
          );
        }
        final q = await provider.getQuote(request);
        return 'quote received: ${_short(q)}';
      }));
    }
    // ignore: avoid_print
    print(report.join('\n'));
  },
      skip: evm == null ? 'set LIVE_EVM_ADDRESS to run' : false,
      timeout: const Timeout(Duration(minutes: 10)));
}
