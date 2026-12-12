import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:ibiti_guardian/models/on_chain_tx.dart';
import 'package:ibiti_guardian/services/etherscan/etherscan_config_service.dart';
import 'package:ibiti_guardian/services/etherscan/etherscan_tx_history_service.dart';
import 'package:ibiti_guardian/services/history/tx_history_source.dart';

// Synthetic accounts: no user's account belongs in a committed fixture.
const _me = '0x1010101010101010101010101010101010101010';
const _friend = '0x2020202020202020202020202020202020202020';
const _usdt = '0xc2132d05d31c914a87c6611c10748aeb04b58e8f';
const _key = 'SECRET-ETHERSCAN-KEY';

http.Response _ok(List<Map<String, dynamic>> rows) => http.Response(
    jsonEncode({'status': '1', 'message': 'OK', 'result': rows}), 200);

void main() {
  late EtherscanConfigService config;
  setUp(() {
    config = EtherscanConfigService.instance..setKeyForTest(_key);
    EtherscanTxHistoryService.callGap = Duration.zero;
    EtherscanTxHistoryService.retryPause = Duration.zero;
  });
  tearDown(() => config.setKeyForTest(''));

  test('serves only the networks of the free plan', () {
    final s = EtherscanTxHistoryService(config: config);
    expect(['eth', 'polygon', 'arbitrum'].every(s.supports), isTrue);
    expect(s.supports('bsc'), isFalse, reason: 'paid plan only');
    expect(s.supports('base'), isFalse, reason: 'paid plan only');
  });

  test('transactions and token transfers become rows; the cursor is a page',
      () async {
    final actions = <String>[];
    final client = MockClient((request) async {
      final q = request.url.queryParameters;
      actions.add('${q['chainid']}:${q['action']}:${q['page']}');
      if (q['action'] == 'txlist') {
        return _ok([
          {
            'hash': '0xaa',
            'from': _me,
            'to': _usdt,
            'value': '0',
            'isError': '0',
            'input': '0xa9059cbb',
            'gasUsed': '21000',
            'gasPrice': '1000000000',
            'timeStamp': '1781299809',
          }
        ]);
      }
      return _ok([
        {
          'hash': '0xaa',
          'from': _me,
          'to': _friend,
          'value': '2500000',
          'tokenSymbol': 'USDT',
          'tokenName': 'Tether USD',
          'tokenDecimal': '6',
          'contractAddress': _usdt,
          'timeStamp': '1781299809',
        }
      ]);
    });
    final page = await EtherscanTxHistoryService(client: client, config: config)
        .fetch(address: _me, chainKey: 'polygon');
    final row = page.transactions.single;
    expect(row.type, OnChainTxType.send);
    expect(row.value, 2.5);
    expect(row.contractAddress, _usdt);
    expect(row.signer, _me);
    expect(row.feeNative, closeTo(0.000021, 1e-12));
    expect(row.feeSymbol, 'POL');
    expect(actions, ['137:txlist:1', '137:tokentx:1']);
    expect(page.nextCursor, isNull, reason: 'fewer rows than a page');
  });

  test('"No transactions found" is an empty history', () async {
    final client = MockClient((_) async => http.Response(
        jsonEncode({
          'status': '0',
          'message': 'No transactions found',
          'result': [],
        }),
        200));
    final page = await EtherscanTxHistoryService(client: client, config: config)
        .fetch(address: _me, chainKey: 'eth');
    expect(page.transactions, isEmpty);
  });

  test('the rate limit is retried once; a refusal never shows the key',
      () async {
    var calls = 0;
    final client = MockClient((request) async {
      calls++;
      expect(request.url.queryParameters['apikey'], _key);
      return http.Response(
          jsonEncode({
            'status': '0',
            'message': 'NOTOK',
            'result': 'Max calls per sec rate limit reached (3/sec)',
          }),
          200);
    });
    Object? caught;
    try {
      await EtherscanTxHistoryService(client: client, config: config)
          .fetch(address: _me, chainKey: 'arbitrum');
    } catch (e) {
      caught = e;
    }
    expect(caught, isA<TxHistoryUnavailable>());
    expect(caught.toString(), contains('rate limit'));
    expect(caught.toString(), isNot(contains(_key)));
    expect(calls, 2);
  });
}
