import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:ibiti_guardian/models/on_chain_tx.dart';
import 'package:ibiti_guardian/services/history/tx_history_source.dart';
import 'package:ibiti_guardian/utils/tron_utils.dart';

/// Tron wallet history from the free TronGrid API: the account's
/// transactions (TRX transfers, contract calls it signed) and its TRC-20
/// transfers, merged into one row per transaction id.
///
/// The two lists page on their own: the cursor carries both TronGrid
/// fingerprints ("tx~<fp>~t20~<fp>", an empty one for a list that ended).
class TronTxHistoryService implements TxHistorySource {
  TronTxHistoryService({http.Client? client, this.baseUrl = defaultBaseUrl})
      : _client = client ?? http.Client();

  static const defaultBaseUrl = 'https://api.trongrid.io';
  static const pageSize = 20;

  /// TronGrid without a key allows about one account query per second and
  /// suspends the caller for 3 s beyond that: the two lists are asked one
  /// after the other, with this gap.
  static Duration requestGap = const Duration(milliseconds: 1100);

  final http.Client _client;
  final String baseUrl;

  @override
  String get name => 'trongrid';

  @override
  bool supports(String chainKey) => chainKey == 'tron';

  @override
  Future<bool> isConfigured() async => true;

  @override
  Future<HistoryPage> fetch({
    required String address,
    required String chainKey,
    String? cursor,
  }) async {
    String? txPrint;
    String? trc20Print;
    if (cursor != null) {
      final parts = cursor.split('~');
      if (parts.length != 4 || parts[0] != 'tx' || parts[2] != 't20') {
        throw const TxHistoryUnavailable('history cursor expired or invalid');
      }
      txPrint = parts[1].isEmpty ? null : parts[1];
      trc20Print = parts[3].isEmpty ? null : parts[3];
    }
    final wantTx = cursor == null || txPrint != null;
    final wantTrc20 = cursor == null || trc20Print != null;

    Uri page(String path, String? fingerprint) =>
        Uri.parse('$baseUrl/v1/accounts/$address/$path').replace(
          queryParameters: {
            'limit': '$pageSize',
            'only_confirmed': 'true',
            if (fingerprint != null) 'fingerprint': fingerprint,
          },
        );

    const empty = <String, dynamic>{'data': <dynamic>[]};
    final trc20Result =
        wantTrc20 ? await _get(page('transactions/trc20', trc20Print)) : empty;
    if (wantTrc20 && wantTx) await Future<void>.delayed(requestGap);
    final txResult = wantTx ? await _get(page('transactions', txPrint)) : empty;
    final results = [txResult, trc20Result];

    final rows = TronTxMapper.map(
      transactions: _list(results[0]['data']),
      trc20: _list(results[1]['data']),
      wallet: address,
    );

    String? nextOf(Map<String, dynamic> r) {
      final meta = r['meta'];
      final fp = meta is Map ? meta['fingerprint'] : null;
      return fp is String && fp.isNotEmpty ? fp : null;
    }

    final nextTx = wantTx ? nextOf(results[0]) : null;
    final nextTrc20 = wantTrc20 ? nextOf(results[1]) : null;
    final next = nextTx == null && nextTrc20 == null
        ? null
        : 'tx~${nextTx ?? ''}~t20~${nextTrc20 ?? ''}';
    return HistoryPage(rows, next);
  }

  Future<Map<String, dynamic>> _get(Uri uri) async {
    http.Response response;
    for (var attempt = 0;; attempt++) {
      try {
        response = await _client.get(uri).timeout(const Duration(seconds: 20));
      } catch (e) {
        throw TxHistoryUnavailable('request failed (${e.runtimeType})');
      }
      if (response.statusCode != 429 || attempt >= 1) break;
      await Future<void>.delayed(retryPause);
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
    if (body is! Map<String, dynamic> || body['success'] == false) {
      throw const TxHistoryUnavailable('unexpected answer');
    }
    return body;
  }

  /// Pause before the one retry after HTTP 429: TronGrid suspends for 3 s
  /// (shortened in tests).
  static Duration retryPause = const Duration(milliseconds: 3500);

  static List<Map<String, dynamic>> _list(dynamic value) {
    if (value == null) return const [];
    if (value is! List || value.any((item) => item is! Map)) {
      throw const TxHistoryUnavailable('unexpected history rows');
    }
    return [for (final item in value) Map<String, dynamic>.from(item as Map)];
  }
}

/// Pure mapping from TronGrid JSON to [OnChainTx], one row per transaction.
class TronTxMapper {
  TronTxMapper._();

  static const _approveSelector = '095ea7b3';

  static List<OnChainTx> map({
    required List<Map<String, dynamic>> transactions,
    required List<Map<String, dynamic>> trc20,
    required String wallet,
  }) {
    final me = wallet.trim();
    final txById = <String, Map<String, dynamic>>{
      for (final t in transactions)
        if ((t['txID'] ?? '').toString().isNotEmpty) t['txID'].toString(): t,
    };
    final legsById = <String, List<Map<String, dynamic>>>{};
    for (final leg in trc20) {
      final id = (leg['transaction_id'] ?? '').toString();
      if (id.isNotEmpty) (legsById[id] ??= []).add(leg);
    }

    final out = <OnChainTx>[];
    for (final id in {...txById.keys, ...legsById.keys}) {
      final row = _build(id, txById[id], legsById[id] ?? const [], me);
      if (row != null) out.add(row);
    }
    out.sort((a, b) => b.blockTimestamp.compareTo(a.blockTimestamp));
    return out;
  }

  static OnChainTx? _build(
    String id,
    Map<String, dynamic>? tx,
    List<Map<String, dynamic>> legs,
    String me,
  ) {
    final contract = _firstContract(tx);
    final value = contract?['parameter'] is Map
        ? (contract!['parameter'] as Map)['value']
        : null;
    final params = value is Map ? value : const {};
    final owner = _base58(params['owner_address']);
    final signer = owner.isEmpty ? null : owner;
    final paidByMe = owner == me;
    final type = contract?['type']?.toString();

    final ret = tx?['ret'];
    final result = ret is List && ret.isNotEmpty && ret.first is Map
        ? ret.first as Map
        : const {};
    final isSuccess = tx == null ||
        result['contractRet'] == null ||
        result['contractRet'] == 'SUCCESS';
    final feeSun = _int(result['fee']);
    final fee = paidByMe && feeSun != null && feeSun > 0 ? feeSun / 1e6 : null;

    final millis = _int(tx?['block_timestamp']) ??
        (legs.isEmpty ? null : _int(legs.first['block_timestamp']));
    if (millis == null || millis <= 0) return null;
    final at = DateTime.fromMillisecondsSinceEpoch(millis, isUtc: true);

    OnChainTx make({
      required OnChainTxType type,
      required String from,
      required String to,
      required double amount,
      String? symbol,
      String? tokenName,
      String? contractAddress,
    }) =>
        OnChainTx(
          hash: id,
          type: type,
          from: from,
          to: to,
          value: amount,
          tokenSymbol: symbol,
          tokenName: tokenName,
          contractAddress: contractAddress,
          blockTimestamp: at,
          isSuccess: isSuccess,
          chainKey: 'tron',
          signer: signer,
          feeNative: fee,
          feeSymbol: fee == null ? null : 'TRX',
        );

    // TRC-20 movement: the leg that touches this wallet.
    for (final leg in legs) {
      // TronGrid's token list also carries Approval events: a stranger
      // "approving" this wallet showed as received 1.15e+71 USDT. Only a
      // Transfer moves tokens.
      final kind = (leg['type'] ?? 'Transfer').toString();
      if (kind != 'Transfer') continue;
      final from = (leg['from'] ?? '').toString();
      final to = (leg['to'] ?? '').toString();
      if (from != me && to != me) continue;
      if (from == me && to == me) continue;
      final info =
          leg['token_info'] is Map ? leg['token_info'] as Map : const {};
      // A token is its contract: a transfer TronGrid lists without one
      // cannot be told from a planted one, so it is not shown.
      final token = (info['address'] ?? '').toString().isNotEmpty
          ? info['address'].toString()
          : (type == 'TriggerSmartContract'
              ? _base58(params['contract_address'])
              : '');
      if (token.isEmpty) continue;
      final decimals = _int(info['decimals']) ?? 0;
      return make(
        type: from == me ? OnChainTxType.send : OnChainTxType.receive,
        from: from,
        to: to,
        amount: _scaled((leg['value'] ?? '0').toString(), decimals),
        symbol: info['symbol']?.toString(),
        tokenName: info['name']?.toString(),
        contractAddress: token,
      );
    }

    if (type == 'TransferContract') {
      final to = _base58(params['to_address']);
      final sun = _int(params['amount']) ?? 0;
      if (owner != me && to != me) return null;
      return make(
        type: owner == me ? OnChainTxType.send : OnChainTxType.receive,
        from: owner,
        to: to,
        amount: sun / 1e6,
        symbol: 'TRX',
      );
    }
    if (type == 'TriggerSmartContract' && paidByMe) {
      final data = (params['data'] ?? '').toString().toLowerCase();
      final target = _base58(params['contract_address']);
      if (data.startsWith(_approveSelector) && data.length >= 72) {
        return make(
          type: OnChainTxType.approval,
          from: owner,
          to: _base58('41${data.substring(32, 72)}'),
          amount: 0,
          contractAddress: target,
        );
      }
      return make(
        type: OnChainTxType.other,
        from: owner,
        to: target,
        amount: 0,
      );
    }
    // Staking, resource delegation and similar account actions are not
    // transfers; they are left out of the wallet's history.
    return null;
  }

  static Map<String, dynamic>? _firstContract(Map<String, dynamic>? tx) {
    final raw = tx?['raw_data'];
    final list = raw is Map ? raw['contract'] : null;
    if (list is List && list.isNotEmpty && list.first is Map) {
      return Map<String, dynamic>.from(list.first as Map);
    }
    return null;
  }

  /// "41…" hex (as TronGrid lists contract parameters) to a T… address.
  static String _base58(dynamic hex) {
    final h = (hex ?? '').toString();
    if (h.startsWith('T') && h.length == 34) return h;
    if (h.length != 42 || !h.startsWith('41')) return '';
    return TronUtils.evmAddressToTron('0x${h.substring(2)}');
  }

  static int? _int(dynamic v) {
    if (v is int) return v;
    return int.tryParse((v ?? '').toString());
  }

  static double _scaled(String raw, int decimals) {
    final v = BigInt.tryParse(raw);
    if (v == null) return 0;
    var d = 1.0;
    for (var i = 0; i < decimals; i++) {
      d *= 10;
    }
    return v.toDouble() / d;
  }
}
