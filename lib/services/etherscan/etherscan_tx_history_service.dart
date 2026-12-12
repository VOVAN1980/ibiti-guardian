import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:ibiti_guardian/services/ankr/ankr_tx_history_service.dart';
import 'package:ibiti_guardian/services/etherscan/etherscan_config_service.dart';
import 'package:ibiti_guardian/services/history/tx_history_source.dart';

/// Backup wallet history from Etherscan API V2 (one key, many networks):
/// the account's transactions and its token transfers, merged into one row
/// per transaction with the same rules as the Ankr source.
///
/// Only the networks the free plan serves: checked on 2026-12-10, BNB Chain
/// and Base answer "Free API access is not supported for this chain".
class EtherscanTxHistoryService implements TxHistorySource {
  EtherscanTxHistoryService({
    http.Client? client,
    EtherscanConfigService? config,
  })  : _client = client ?? http.Client(),
        _config = config ?? EtherscanConfigService.instance;

  static const _endpoint = 'https://api.etherscan.io/v2/api';
  static const pageSize = 25;

  /// Gap between the two calls of a page, and the pause before the one
  /// retry after "Max calls per sec rate limit reached" (shortened in tests).
  static Duration callGap = const Duration(milliseconds: 400);
  static Duration retryPause = const Duration(milliseconds: 1100);

  /// Guardian chain key -> chain id, free-plan networks only.
  static const chains = {'eth': 1, 'polygon': 137, 'arbitrum': 42161};
  static const _nativeSymbols = {
    'eth': 'ETH',
    'polygon': 'POL',
    'arbitrum': 'ETH'
  };

  final http.Client _client;
  final EtherscanConfigService _config;

  @override
  String get name => 'etherscan';

  @override
  bool supports(String chainKey) => chains.containsKey(chainKey);

  @override
  Future<bool> isConfigured() async {
    await _config.ensureLoaded();
    return _config.isConfigured;
  }

  @override
  Future<HistoryPage> fetch({
    required String address,
    required String chainKey,
    String? cursor,
  }) async {
    await _config.ensureLoaded();
    if (!_config.isConfigured) {
      throw const TxHistoryUnavailable('key is not configured');
    }
    final chainId = chains[chainKey];
    if (chainId == null) throw TxHistoryUnavailable('does not serve $chainKey');
    var pageNo = 1;
    if (cursor != null) {
      final n =
          cursor.startsWith('p') ? int.tryParse(cursor.substring(1)) : null;
      if (n == null || n < 2) {
        throw const TxHistoryUnavailable('history cursor expired or invalid');
      }
      pageNo = n;
    }

    // One after the other: the free plan allows 3 calls per second.
    final txs = await _list(chainId, 'txlist', address, pageNo);
    await Future<void>.delayed(callGap);
    final transfers = await _list(chainId, 'tokentx', address, pageNo);

    final rows = AnkrTxMapper.map(
      transactions: [for (final t in txs) _asAnkrTransaction(t)],
      transfers: [for (final t in transfers) _asAnkrTransfer(t)],
      wallet: address,
      chainKey: chainKey,
      nativeSymbol: _nativeSymbols[chainKey] ?? 'ETH',
    );
    final more = txs.length >= pageSize || transfers.length >= pageSize;
    return HistoryPage(rows, more ? 'p${pageNo + 1}' : null);
  }

  Future<List<Map<String, dynamic>>> _list(
    int chainId,
    String action,
    String address,
    int page, {
    bool retried = false,
  }) async {
    // The key is part of the URL; it must never appear in an error message.
    final uri = Uri.parse(_endpoint).replace(queryParameters: {
      'chainid': '$chainId',
      'module': 'account',
      'action': action,
      'address': address,
      'page': '$page',
      'offset': '$pageSize',
      'sort': 'desc',
      'apikey': _config.apiKey,
    });
    final http.Response response;
    try {
      response = await _client.get(uri).timeout(const Duration(seconds: 20));
    } catch (e) {
      throw TxHistoryUnavailable('request failed (${e.runtimeType})');
    }
    if (response.statusCode != 200) {
      throw TxHistoryUnavailable('HTTP ${response.statusCode}');
    }
    final Object? body;
    try {
      body = jsonDecode(response.body);
    } catch (_) {
      throw const TxHistoryUnavailable('unreadable answer');
    }
    if (body is! Map) throw const TxHistoryUnavailable('unexpected answer');
    final result = body['result'];
    if (body['status']?.toString() == '1' && result is List) {
      return [
        for (final r in result)
          if (r is Map) Map<String, dynamic>.from(r),
      ];
    }
    // "No transactions found" is an empty history, not a failure.
    if ('${body['message']}'.toLowerCase().startsWith('no transactions')) {
      return const [];
    }
    // Etherscan explains refusals in "result"; it never echoes the key.
    final why = result is String && result.length < 120 ? result : 'refused';
    if (!retried && why.toLowerCase().contains('rate limit')) {
      await Future<void>.delayed(retryPause);
      return _list(chainId, action, address, page, retried: true);
    }
    throw TxHistoryUnavailable(why);
  }

  static Map<String, dynamic> _asAnkrTransaction(Map<String, dynamic> t) => {
        'hash': t['hash'],
        'from': t['from'],
        'to': t['to'],
        'value': t['value'],
        'status': '${t['isError']}' == '1' ? '0' : '1',
        'input': t['input'],
        'gasUsed': t['gasUsed'],
        'gasPrice': t['gasPrice'],
        'timestamp': t['timeStamp'],
      };

  static Map<String, dynamic> _asAnkrTransfer(Map<String, dynamic> t) => {
        'transactionHash': t['hash'],
        'fromAddress': t['from'],
        'toAddress': t['to'],
        'tokenSymbol': t['tokenSymbol'],
        'tokenName': t['tokenName'],
        'tokenDecimals': t['tokenDecimal'],
        'contractAddress': t['contractAddress'],
        // Raw integer amount: the mapper scales it by tokenDecimals.
        'valueRawInteger': t['value'],
        'timestamp': t['timeStamp'],
      };
}
