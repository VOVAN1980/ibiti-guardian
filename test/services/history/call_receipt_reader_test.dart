import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:ibiti_guardian/models/on_chain_tx.dart';
import 'package:ibiti_guardian/services/history/call_receipt_reader.dart';

// Synthetic addresses: no user's account belongs in a committed fixture.
const _me = '0x1010101010101010101010101010101010101010';
const _vault = '0x7c1ba66011c65603caa7f892069e9b330406ac39';
const _usdt = '0x55d398326f99059ff775485246999027b3197955';
const _xyz = '0x47f2ffcb164b2eeccfb7ec436dfb3637a457b9bb';
const _friend = '0x2020202020202020202020202020202020202021';

String _topic(String addr) => '0x${addr.substring(2).padLeft(64, '0')}';
String _word(BigInt v) => '0x${v.toRadixString(16).padLeft(64, '0')}';

Map<String, Object> _transfer(String token, String from, String to, BigInt v) => {
      'address': token,
      'topics': [CallReceiptReader.transferTopic, _topic(from), _topic(to)],
      'data': _word(v),
    };

OnChainTx _call(String hash, String to) => OnChainTx(
      hash: hash,
      type: OnChainTxType.other,
      from: _me,
      to: to,
      value: 0,
      blockTimestamp: DateTime.utc(2026, 10, 10),
      isSuccess: true,
      chainKey: 'bsc',
      signer: _me,
    );

void main() {
  final usdt18 = BigInt.parse('10990000000000000000'); // 10.99 USDT
  final xyz8 = BigInt.from(1045401566); // 10.45401566 XYZ (8 decimals)
  final receipts = <String, List<Map<String, Object>>>{
    '0xlvs': [_transfer(_usdt, _vault, _me, usdt18)],
    '0xswap': [
      _transfer(_usdt, _me, _vault, usdt18),
      _transfer(_xyz, _vault, _me, xyz8),
    ],
    '0xsend': [_transfer(_xyz, _me, _friend, xyz8)],
    '0xnothing': [],
  };

  setUp(() {
    CallReceiptReader.clearCacheForTest();
    CallReceiptReader.createClient = () => MockClient((request) async {
          final body = jsonDecode(request.body) as Map;
          final params = body['params'] as List;
          Object? result;
          if (body['method'] == 'eth_getTransactionReceipt') {
            result = {'logs': receipts[params.first]};
          } else if (body['method'] == 'eth_call') {
            final data = (params.first as Map)['data'];
            if (data == '0x95d89b41') {
              // ABI string "XYZ"
              result = '0x${'20'.padLeft(64, '0')}'
                  '${'3'.padLeft(64, '0')}'
                  '${'58595a'.padRight(64, '0')}';
            } else {
              result = _word(BigInt.from(8));
            }
          }
          return http.Response(jsonEncode({'jsonrpc': '2.0', 'id': 1, 'result': result}), 200);
        });
  });
  tearDown(() => CallReceiptReader.createClient = http.Client.new);

  test('own calls read as what they did, like MetaMask', () async {
    final rows = await CallReceiptReader.enrich([
      _call('0xlvs', _vault),
      _call('0xswap', _vault),
      _call('0xsend', _xyz),
      _call('0xnothing', _vault),
    ], wallet: _me, chainKey: 'bsc');

    final lvs = rows[0];
    expect(lvs.type, OnChainTxType.receive);
    expect(lvs.tokenSymbol, 'USDT');
    expect(lvs.value, closeTo(10.99, 1e-9));
    expect(lvs.from, _vault);

    final swap = rows[1];
    expect(swap.type, OnChainTxType.swap);
    expect(swap.sellSymbol, 'USDT');
    expect(swap.sellValue, closeTo(10.99, 1e-9));
    expect(swap.buySymbol, 'XYZ');
    expect(swap.buyValue, closeTo(10.45401566, 1e-9));

    final send = rows[2];
    expect(send.type, OnChainTxType.send);
    expect(send.tokenSymbol, 'XYZ');
    expect(send.value, closeTo(10.45401566, 1e-9));
    expect(send.to, _friend);

    // Nothing moved: stays a contract interaction.
    expect(rows[3].type, OnChainTxType.other);
  });

  test('strangers\' rows and failed calls are left alone', () async {
    final stranger = OnChainTx(
      hash: '0xlvs', type: OnChainTxType.other, from: _friend, to: _vault,
      value: 0, blockTimestamp: DateTime.utc(2026), isSuccess: true,
      chainKey: 'bsc', signer: _friend);
    final failed = OnChainTx(
      hash: '0xlvs', type: OnChainTxType.other, from: _me, to: _vault,
      value: 0, blockTimestamp: DateTime.utc(2026), isSuccess: false,
      chainKey: 'bsc', signer: _me);
    final rows = await CallReceiptReader.enrich([stranger, failed],
        wallet: _me, chainKey: 'bsc');
    expect(rows.map((r) => r.type), [OnChainTxType.other, OnChainTxType.other]);
  });
}
