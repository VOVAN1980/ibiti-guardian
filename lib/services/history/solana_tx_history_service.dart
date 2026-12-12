import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:ibiti_guardian/config/privy_chain_registry.dart';
import 'package:ibiti_guardian/config/solana_token_registry.dart';
import 'package:ibiti_guardian/models/on_chain_tx.dart';
import 'package:ibiti_guardian/services/history/tx_history_source.dart';

/// Solana wallet history from the network's own RPC: the wallet's latest
/// signatures, then the parsed transactions in one batch request. What moved
/// is read from the balances before and after each transaction (SOL and the
/// wallet's token accounts), so no indexer or paid key is needed.
///
/// The cursor is the oldest signature of the page ("before" for the next).
class SolanaTxHistoryService implements TxHistorySource {
  SolanaTxHistoryService({http.Client? client, String? rpcUrl})
      : _client = client ?? http.Client(),
        _rpcUrl = rpcUrl ??
            PrivyChainRegistry.getChain('solana').rpcUrl ??
            'https://api.mainnet-beta.solana.com';

  /// Each signature costs one getTransaction: the public node allows about
  /// 40 per 10 s, so a page stays small.
  static const pageSize = 10;

  final http.Client _client;
  final String _rpcUrl;

  @override
  String get name => 'solana-rpc';

  @override
  bool supports(String chainKey) => chainKey == 'solana';

  @override
  Future<bool> isConfigured() async => true;

  @override
  Future<HistoryPage> fetch({
    required String address,
    required String chainKey,
    String? cursor,
  }) async {
    final signatures = await _post({
      'jsonrpc': '2.0',
      'id': 1,
      'method': 'getSignaturesForAddress',
      'params': [
        address,
        {'limit': pageSize, if (cursor != null) 'before': cursor},
      ],
    });
    final list = signatures is Map ? signatures['result'] : null;
    if (list is! List) {
      throw const TxHistoryUnavailable('unexpected answer');
    }
    final sigs = [
      for (final s in list)
        if (s is Map && (s['signature'] ?? '').toString().isNotEmpty)
          s['signature'].toString(),
    ];
    if (sigs.isEmpty) return const HistoryPage([], null);

    final batch = await _post([
      for (var i = 0; i < sigs.length; i++)
        {
          'jsonrpc': '2.0',
          'id': i,
          'method': 'getTransaction',
          'params': [
            sigs[i],
            {
              'encoding': 'jsonParsed',
              // Solana has transaction versions 0 and 1; a lower limit
              // makes the node refuse the whole request.
              'maxSupportedTransactionVersion': 1,
            },
          ],
        },
    ]);
    if (batch is! List) {
      throw const TxHistoryUnavailable('unexpected answer');
    }
    final txs = <String, Map<String, dynamic>>{};
    for (final item in batch) {
      if (item is! Map) continue;
      final id = item['id'];
      final result = item['result'];
      if (id is int && id >= 0 && id < sigs.length && result is Map) {
        txs[sigs[id]] = Map<String, dynamic>.from(result);
      }
    }
    final rows = <OnChainTx>[
      for (final sig in sigs)
        if (txs[sig] != null) ...?SolanaTxMapper.map(sig, txs[sig]!, address),
    ];
    final next = sigs.length < pageSize ? null : sigs.last;
    return HistoryPage(rows, next);
  }

  Future<Object?> _post(Object payload) async {
    http.Response response;
    for (var attempt = 0;; attempt++) {
      try {
        response = await _client
            .post(
              Uri.parse(_rpcUrl),
              headers: const {'Content-Type': 'application/json'},
              body: jsonEncode(payload),
            )
            .timeout(const Duration(seconds: 25));
      } catch (e) {
        throw TxHistoryUnavailable('request failed (${e.runtimeType})');
      }
      if (response.statusCode != 429 || attempt >= 1) break;
      await Future<void>.delayed(retryPause);
    }
    if (response.statusCode != 200) {
      throw TxHistoryUnavailable('HTTP ${response.statusCode}');
    }
    try {
      return jsonDecode(response.body);
    } catch (_) {
      throw const TxHistoryUnavailable('unreadable answer');
    }
  }

  /// Pause before the one retry after HTTP 429 (shortened in tests).
  static Duration retryPause = const Duration(milliseconds: 3000);
}

/// Pure mapping of one parsed Solana transaction to the wallet's history
/// row (or none when nothing of the wallet moved).
class SolanaTxMapper {
  SolanaTxMapper._();

  static List<OnChainTx>? map(
    String signature,
    Map<String, dynamic> tx,
    String wallet,
  ) {
    final meta = tx['meta'];
    final message = (tx['transaction'] is Map)
        ? (tx['transaction'] as Map)['message']
        : null;
    if (meta is! Map || message is! Map) return null;
    final keys = [
      for (final k in (message['accountKeys'] as List? ?? const []))
        if (k is Map) k else if (k is String) {'pubkey': k, 'signer': false},
    ];
    if (keys.isEmpty) return null;
    String pubkey(int i) => (keys[i]['pubkey'] ?? '').toString();
    final signers = [
      for (var i = 0; i < keys.length; i++)
        if (keys[i]['signer'] == true) pubkey(i),
    ];
    final feePayer = pubkey(0);
    final signer = signers.contains(wallet)
        ? wallet
        : (signers.isNotEmpty ? signers.first : null);
    final seconds = tx['blockTime'];
    if (seconds is! int) return null;
    final at = DateTime.fromMillisecondsSinceEpoch(seconds * 1000, isUtc: true);
    final isSuccess = meta['err'] == null;
    final feeLamports = meta['fee'] is int ? meta['fee'] as int : 0;
    final paysFee = feePayer == wallet;
    final fee = paysFee && feeLamports > 0 ? feeLamports / 1e9 : null;

    // Token movements of the wallet's own token accounts, per mint, summed
    // in whole units (no 14.310222999999993 from adding doubles).
    final raws = <String, BigInt>{};
    final decimalsOf = <String, int>{};
    void add(dynamic list, bool after) {
      if (list is! List) return;
      for (final b in list) {
        if (b is! Map || b['owner'] != wallet) continue;
        final mint = (b['mint'] ?? '').toString();
        final amount = b['uiTokenAmount'];
        if (mint.isEmpty || amount is! Map) continue;
        final raw = BigInt.tryParse((amount['amount'] ?? '0').toString());
        if (raw == null) continue;
        decimalsOf[mint] =
            amount['decimals'] is int ? amount['decimals'] as int : 0;
        raws[mint] = (raws[mint] ?? BigInt.zero) + (after ? raw : -raw);
      }
    }

    add(meta['preTokenBalances'], false);
    add(meta['postTokenBalances'], true);
    final deltas = <String, double>{
      for (final e in raws.entries)
        if (e.value != BigInt.zero)
          e.key: _scaled(e.value, decimalsOf[e.key] ?? 0),
    };

    // SOL moved for the wallet, its own fee not counted as a transfer.
    final index = keys.indexWhere((k) => k['pubkey'] == wallet);
    double solDelta = 0;
    final pre = meta['preBalances'];
    final post = meta['postBalances'];
    if (index >= 0 &&
        pre is List &&
        post is List &&
        index < pre.length &&
        index < post.length &&
        pre[index] is int &&
        post[index] is int) {
      final lamports = (post[index] as int) -
          (pre[index] as int) +
          (paysFee ? feeLamports : 0);
      solDelta = lamports / 1e9;
    }

    String counterparty(String mint, bool wasSent) {
      // The other owner whose balance of [mint] moved the other way.
      final balances = <String, double>{};
      void collect(dynamic list, double sign) {
        if (list is! List) return;
        for (final b in list) {
          if (b is! Map || b['mint'] != mint || b['owner'] == wallet) continue;
          final amount = b['uiTokenAmount'];
          final raw = amount is Map
              ? BigInt.tryParse((amount['amount'] ?? '0').toString())
              : null;
          if (raw == null) continue;
          final owner = (b['owner'] ?? '').toString();
          balances[owner] = (balances[owner] ?? 0) + sign * raw.toDouble();
        }
      }

      collect(meta['preTokenBalances'], -1);
      collect(meta['postTokenBalances'], 1);
      for (final e in balances.entries) {
        if (wasSent ? e.value > 0 : e.value < 0) return e.key;
      }
      return '';
    }

    String solCounterparty(bool wasSent) {
      final instructions = message['instructions'];
      if (instructions is! List) return '';
      for (final ins in instructions) {
        final parsed = ins is Map ? ins['parsed'] : null;
        final info = parsed is Map ? parsed['info'] : null;
        if (info is! Map || parsed['type'] != 'transfer') continue;
        final source = (info['source'] ?? '').toString();
        final destination = (info['destination'] ?? '').toString();
        if (wasSent && source == wallet) return destination;
        if (!wasSent && destination == wallet) return source;
      }
      return '';
    }

    OnChainTx make({
      required OnChainTxType type,
      required String from,
      required String to,
      required double value,
      String? symbol,
      String? contract,
      String? sellSymbol,
      double? sellValue,
      String? buySymbol,
      double? buyValue,
    }) =>
        OnChainTx(
          hash: signature,
          type: type,
          from: from,
          to: to,
          value: value,
          tokenSymbol: symbol,
          contractAddress: contract,
          blockTimestamp: at,
          isSuccess: isSuccess,
          chainKey: 'solana',
          signer: signer,
          feeNative: fee,
          feeSymbol: fee == null ? null : 'SOL',
          sellSymbol: sellSymbol,
          sellValue: sellValue,
          buySymbol: buySymbol,
          buyValue: buyValue,
        );

    String symbolOf(String mint) =>
        SolanaTokenRegistry.lookup(mint)?.symbol ??
        SolanaTokenRegistry.symbolFor(mint);

    // Everything that moved: tokens by mint, SOL as "SOL" (no mint).
    final moves = <String?, double>{
      for (final e in deltas.entries) e.key: e.value,
      if (solDelta.abs() >= 1e-9) null: solDelta,
    };
    if (moves.isEmpty) {
      if (!paysFee) return null;
      return [
        make(
          type: OnChainTxType.other,
          from: wallet,
          to: '',
          value: 0,
        )
      ];
    }

    final out = moves.entries.where((e) => e.value < 0).toList()
      ..sort((a, b) => a.value.compareTo(b.value));
    final inn = moves.entries.where((e) => e.value > 0).toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    String label(String? mint) => mint == null ? 'SOL' : symbolOf(mint);

    if (out.isNotEmpty && inn.isNotEmpty) {
      final sold = out.first;
      final bought = inn.first;
      return [
        make(
          type: OnChainTxType.swap,
          from: wallet,
          to: '',
          value: bought.value,
          symbol: label(bought.key),
          contract: bought.key,
          sellSymbol: label(sold.key),
          sellValue: -sold.value,
          buySymbol: label(bought.key),
          buyValue: bought.value,
        )
      ];
    }
    final main = out.isNotEmpty ? out.first : inn.first;
    final sent = main.value < 0;
    final other = main.key == null
        ? solCounterparty(sent)
        : counterparty(main.key!, sent);
    return [
      make(
        type: sent ? OnChainTxType.send : OnChainTxType.receive,
        from: sent ? wallet : other,
        to: sent ? other : wallet,
        value: main.value.abs(),
        symbol: label(main.key),
        contract: main.key,
      )
    ];
  }

  static double _scaled(BigInt raw, int decimals) {
    var d = 1.0;
    for (var i = 0; i < decimals; i++) {
      d *= 10;
    }
    return raw.toDouble() / d;
  }
}
