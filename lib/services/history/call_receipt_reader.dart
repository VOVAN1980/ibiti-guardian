import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:ibiti_guardian/config/privy_chain_registry.dart';
import 'package:ibiti_guardian/models/on_chain_tx.dart';
import 'package:ibiti_guardian/services/history/history_token_trust.dart';

/// Turns the wallet's own bare contract calls into rows people understand,
/// the way MetaMask does: the token transfers the call caused are read from
/// its receipt ("Withdraw from LVS: received 10.99 USDT", "Swap USDT → CAKE",
/// "Sent 10.45 XYZ"). Without this such a row said only "Contract
/// interaction" until the source's transfer stream delivered the details,
/// pages later.
class CallReceiptReader {
  CallReceiptReader._();

  /// Replaceable in tests.
  static http.Client Function() createClient = http.Client.new;

  /// keccak256("Transfer(address,address,uint256)").
  static const transferTopic =
      '0xddf252ad1be2c89b69c2b068fc378daa952ba7f163c4a11628f55a4df523b3ef';

  static final _receipts = <String, List<Map<String, dynamic>>>{};
  static final _tokens = <String, ({String symbol, int decimals})?>{};
  static const _maxCached = 500;

  static void clearCacheForTest() {
    _receipts.clear();
    _tokens.clear();
  }

  /// Rows with the wallet's own calls read from their receipts; every other
  /// row is returned as it was. Never throws: a failed read keeps the row.
  static Future<List<OnChainTx>> enrich(
    List<OnChainTx> rows, {
    required String wallet,
    required String chainKey,
  }) async {
    final chain = PrivyChainRegistry.getChain(chainKey);
    final rpc = chain.rpcUrl;
    if (!chain.isEvm || rpc == null || rpc.isEmpty) return rows;
    final me = wallet.toLowerCase();
    final out = List<OnChainTx>.from(rows);
    final todo = [
      for (var i = 0; i < rows.length; i++)
        if (rows[i].type == OnChainTxType.other &&
            rows[i].isSuccess &&
            (rows[i].signer ?? rows[i].from).toLowerCase() == me)
          i,
    ];
    for (var start = 0; start < todo.length; start += 4) {
      final batch = todo.skip(start).take(4).toList();
      final read = await Future.wait(
          batch.map((i) => _read(rows[i], me, chainKey, rpc)));
      for (var k = 0; k < batch.length; k++) {
        final row = read[k];
        if (row != null) out[batch[k]] = row;
      }
    }
    return out;
  }

  static Future<OnChainTx?> _read(
      OnChainTx tx, String me, String chainKey, String rpc) async {
    try {
      final logs = await _logs(tx.hash, chainKey, rpc);
      if (logs == null) return null;
      final outgoing = <_Leg>[];
      final incoming = <_Leg>[];
      for (final log in logs) {
        final topics = (log['topics'] as List?)?.cast<dynamic>() ?? const [];
        // ERC-20 Transfer: 3 topics (an NFT's has 4).
        if (topics.length != 3 ||
            topics[0].toString().toLowerCase() != transferTopic) {
          continue;
        }
        final from = _addr(topics[1].toString());
        final to = _addr(topics[2].toString());
        final raw = BigInt.tryParse(
                (log['data'] ?? '0x0').toString().replaceFirst('0x', ''),
                radix: 16) ??
            BigInt.zero;
        if (raw == BigInt.zero) continue;
        final contract = (log['address'] ?? '').toString().toLowerCase();
        if (from == me) outgoing.add(_Leg(contract, from, to, raw));
        if (to == me) incoming.add(_Leg(contract, from, to, raw));
      }
      if (outgoing.isEmpty && incoming.isEmpty) return null;

      Future<({String symbol, double value})> describe(_Leg leg) async {
        final info = await _token(leg.contract, chainKey, rpc);
        final decimals = info?.decimals ?? 18;
        final symbol = info?.symbol ?? _short(leg.contract);
        return (symbol: symbol, value: _scale(leg.raw, decimals));
      }

      if (outgoing.isNotEmpty && incoming.isNotEmpty) {
        final sold = await describe(outgoing.first);
        final bought = await describe(incoming.last);
        return _copy(tx,
            type: OnChainTxType.swap,
            value: sold.value,
            tokenSymbol: sold.symbol,
            contractAddress: outgoing.first.contract,
            sellSymbol: sold.symbol,
            sellValue: sold.value,
            buySymbol: bought.symbol,
            buyValue: bought.value);
      }
      if (incoming.isNotEmpty) {
        final leg = incoming.first;
        final got = await describe(leg);
        return _copy(tx,
            type: OnChainTxType.receive,
            from: leg.from,
            to: me,
            value: got.value,
            tokenSymbol: got.symbol,
            contractAddress: leg.contract);
      }
      final leg = outgoing.first;
      final sent = await describe(leg);
      return _copy(tx,
          type: OnChainTxType.send,
          from: me,
          to: leg.to,
          value: sent.value,
          tokenSymbol: sent.symbol,
          contractAddress: leg.contract);
    } catch (_) {
      return null;
    }
  }

  static Future<List<Map<String, dynamic>>?> _logs(
      String hash, String chainKey, String rpc) async {
    final key = '$chainKey:${hash.toLowerCase()}';
    final cached = _receipts[key];
    if (cached != null) return cached;
    final result = await _call(rpc, 'eth_getTransactionReceipt', [hash]);
    if (result is! Map) return null;
    final logs = [
      for (final l in (result['logs'] as List? ?? const []))
        if (l is Map) Map<String, dynamic>.from(l),
    ];
    if (_receipts.length >= _maxCached) _receipts.clear();
    return _receipts[key] = logs;
  }

  /// Symbol and decimals: our token list first, else the contract itself
  /// (symbol() and decimals(), as MetaMask asks).
  static Future<({String symbol, int decimals})?> _token(
      String contract, String chainKey, String rpc) async {
    final known = historyTokenInfo(chainKey, contract);
    if (known != null) return known;
    final key = '$chainKey:$contract';
    if (_tokens.containsKey(key)) return _tokens[key];
    ({String symbol, int decimals})? info;
    try {
      final symbolHex = await _call(rpc, 'eth_call', [
        {'to': contract, 'data': '0x95d89b41'},
        'latest'
      ]);
      final decimalsHex = await _call(rpc, 'eth_call', [
        {'to': contract, 'data': '0x313ce567'},
        'latest'
      ]);
      final symbol = _decodeString(symbolHex?.toString() ?? '');
      final decimals =
          int.tryParse((decimalsHex ?? '').toString().replaceFirst('0x', ''),
              radix: 16);
      if (symbol != null && decimals != null && decimals <= 36) {
        info = (symbol: symbol, decimals: decimals);
      }
    } catch (_) {
      info = null;
    }
    if (_tokens.length >= _maxCached) _tokens.clear();
    return _tokens[key] = info;
  }

  static Future<dynamic> _call(
      String rpc, String method, List<Object> params) async {
    final client = createClient();
    try {
      final response = await client
          .post(Uri.parse(rpc),
              headers: const {'Content-Type': 'application/json'},
              body: jsonEncode({
                'jsonrpc': '2.0',
                'id': 1,
                'method': method,
                'params': params,
              }))
          .timeout(const Duration(seconds: 8));
      if (response.statusCode != 200) return null;
      final body = jsonDecode(response.body);
      return body is Map ? body['result'] : null;
    } finally {
      client.close();
    }
  }

  /// ABI string (offset, length, bytes) or a bytes32 symbol.
  static String? _decodeString(String hex) {
    final h = hex.replaceFirst('0x', '');
    if (h.isEmpty) return null;
    List<int> bytes;
    if (h.length >= 192) {
      final length = int.tryParse(h.substring(64, 128), radix: 16) ?? 0;
      if (length <= 0 || length > 64 || h.length < 128 + length * 2) {
        return null;
      }
      final data = h.substring(128, 128 + length * 2);
      bytes = [
        for (var i = 0; i < data.length; i += 2)
          int.parse(data.substring(i, i + 2), radix: 16)
      ];
    } else if (h.length == 64) {
      bytes = [
        for (var i = 0; i < 64; i += 2)
          int.parse(h.substring(i, i + 2), radix: 16)
      ]..removeWhere((b) => b == 0);
    } else {
      return null;
    }
    final s = utf8.decode(bytes, allowMalformed: true).trim();
    // A symbol is short and printable; anything else is not shown as one.
    if (s.isEmpty || s.length > 16 || s.contains(RegExp(r'[\x00-\x1F]'))) {
      return null;
    }
    return s;
  }

  static String _addr(String topic) {
    final t = topic.toLowerCase().replaceFirst('0x', '');
    return '0x${t.substring(t.length - 40)}';
  }

  static String _short(String a) =>
      a.length > 10 ? '${a.substring(0, 6)}…${a.substring(a.length - 4)}' : a;

  static double _scale(BigInt raw, int decimals) =>
      raw / BigInt.from(10).pow(decimals);

  static OnChainTx _copy(
    OnChainTx t, {
    required OnChainTxType type,
    String? from,
    String? to,
    required double value,
    String? tokenSymbol,
    String? contractAddress,
    String? sellSymbol,
    double? sellValue,
    String? buySymbol,
    double? buyValue,
  }) =>
      OnChainTx(
        hash: t.hash,
        type: type,
        from: from ?? t.from,
        to: to ?? t.to,
        value: value,
        tokenSymbol: tokenSymbol,
        tokenName: t.tokenName,
        tokenLogoUrl: t.tokenLogoUrl,
        contractAddress: contractAddress,
        blockTimestamp: t.blockTimestamp,
        isSuccess: t.isSuccess,
        gasUsed: t.gasUsed,
        chainKey: t.chainKey,
        summary: t.summary,
        signer: t.signer,
        feeNative: t.feeNative,
        feeSymbol: t.feeSymbol,
        sellSymbol: sellSymbol,
        sellValue: sellValue,
        buySymbol: buySymbol,
        buyValue: buyValue,
      );
}

class _Leg {
  final String contract;
  final String from;
  final String to;
  final BigInt raw;
  const _Leg(this.contract, this.from, this.to, this.raw);
}
