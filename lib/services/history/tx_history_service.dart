import 'package:ibiti_guardian/config/privy_chain_registry.dart';
import 'package:ibiti_guardian/services/ankr/ankr_tx_history_service.dart';
import 'package:ibiti_guardian/services/etherscan/etherscan_tx_history_service.dart';
import 'package:ibiti_guardian/services/history/forged_transfer_guard.dart';
import 'package:ibiti_guardian/services/history/tx_history_merge.dart';
import 'package:ibiti_guardian/services/history/call_receipt_reader.dart';
import 'package:ibiti_guardian/services/history/history_token_trust.dart';
import 'package:ibiti_guardian/services/history/solana_tx_history_service.dart';
import 'package:ibiti_guardian/services/history/tron_tx_history_service.dart';
import 'package:ibiti_guardian/services/history/tx_history_source.dart';
import 'package:ibiti_guardian/services/moralis/moralis_config_service.dart';
import 'package:ibiti_guardian/services/moralis/moralis_tx_history_service.dart';

export 'package:ibiti_guardian/services/history/tx_history_source.dart'
    show HistoryPage, TxHistoryUnavailable;

/// Wallet history for the whole app. Sources are tried in order; the first one
/// that answers wins, even with an empty list. If none can answer, the error
/// is thrown, so the screen shows a retry instead of "no transactions".
class TxHistoryService {
  TxHistoryService._();

  /// Replaceable in tests.
  /// Free sources first: Ankr (EVM networks), Etherscan as its backup on
  /// Ethereum, Polygon and Arbitrum, TronGrid, the Solana RPC. Moralis stays
  /// last, for when its key works again.
  static List<TxHistorySource> sources = [
    AnkrTxHistoryService(),
    EtherscanTxHistoryService(),
    TronTxHistoryService(),
    SolanaTxHistoryService(),
    MoralisTxHistorySource(),
  ];

  /// Recognised token contracts (replaceable in tests).
  static bool Function(String chainKey, String contract) isKnownToken =
      isKnownHistoryToken;

  /// Who signed a transaction (replaceable in tests).
  static Future<String?> Function(String chainKey, String hash) signerOf =
      TxSignerLookup.signerOf;

  static Future<HistoryPage> fetch({
    required String address,
    required String chainKey,
    String? cursor,
  }) async {
    // A cursor belongs to the source that produced it: "<source>|<cursor>".
    String? only;
    var raw = cursor;
    if (cursor != null) {
      final bar = cursor.indexOf('|');
      if (bar > 0) {
        only = cursor.substring(0, bar);
        raw = cursor.substring(bar + 1);
      }
    }

    final failures = <String>[];
    for (final source in sources) {
      if (only != null && source.name != only) continue;
      if (!source.supports(chainKey)) continue;
      if (!await source.isConfigured()) continue;
      try {
        final page = await source.fetch(
          address: address,
          chainKey: chainKey,
          cursor: raw,
        );
        final next = page.nextCursor == null
            ? null
            : '${source.name}|${page.nextCursor}';
        // Transfers the wallet never made are not its history (see
        // ForgedTransferGuard): every screen and the AI get the cleaned list.
        final real = await ForgedTransferGuard.clean(
          page.transactions,
          wallet: address,
          isKnownToken: (contract) => isKnownToken(chainKey, contract),
          signerOf: (hash) => signerOf(chainKey, hash),
        );
        // One row per transaction, the detailed one (see mergeHistoryPages);
        // the wallet's own contract calls read from their receipts.
        final clear = await CallReceiptReader.enrich(
          mergeHistoryPages(const [], real),
          wallet: address,
          chainKey: chainKey,
        );
        return HistoryPage(clear, next);
      } on TxHistoryUnavailable catch (e) {
        failures.add('${source.name}: ${e.message}');
      } catch (e) {
        failures.add('${source.name}: ${e.runtimeType}');
      }
    }
    if (failures.isEmpty) {
      throw const TxHistoryUnavailable(
          'No history source is configured for this network');
    }
    throw TxHistoryUnavailable(failures.join('; '));
  }
}

/// [MoralisTxHistoryService] as a [TxHistorySource].
class MoralisTxHistorySource implements TxHistorySource {
  @override
  String get name => 'moralis';

  @override
  bool supports(String chainKey) =>
      PrivyChainRegistry.getChain(chainKey).moralisSlug != null;

  @override
  Future<bool> isConfigured() async {
    await MoralisConfigService.instance.init();
    return MoralisConfigService.key.isNotEmpty;
  }

  @override
  Future<HistoryPage> fetch({
    required String address,
    required String chainKey,
    String? cursor,
  }) =>
      MoralisTxHistoryService.fetchOrThrow(
        address: address,
        chainKey: chainKey,
        cursor: cursor,
      );
}
