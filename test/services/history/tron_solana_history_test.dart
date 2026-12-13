import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:ibiti_guardian/models/on_chain_tx.dart';
import 'package:ibiti_guardian/services/ankr/ankr_config_service.dart';
import 'package:ibiti_guardian/services/ankr/ankr_tx_history_service.dart';
import 'package:ibiti_guardian/services/history/solana_tx_history_service.dart';
import 'package:ibiti_guardian/services/history/tron_tx_history_service.dart';
import 'package:ibiti_guardian/services/history/tx_history_source.dart';
import 'package:ibiti_guardian/utils/tron_utils.dart';

// Synthetic accounts: no user's account belongs in a committed fixture.
final _me =
    TronUtils.evmAddressToTron('0x1010101010101010101010101010101010101010');
final _friend =
    TronUtils.evmAddressToTron('0x2020202020202020202020202020202020202020');
const _meHex = '411010101010101010101010101010101010101010';
const _friendHex = '412020202020202020202020202020202020202020';
const _usdtTron = 'TR7NHqjeKQxGTCi8q8ZY4pL8otSzgjLj6t';
const _usdtTronHex = '41a614f803b6fd780986a42c78ec9c7f77e6ded13c';

const _sol = 'So1MeWa11et1111111111111111111111111111111';
const _solFriend = 'Fr1endWa11et111111111111111111111111111111';
const _usdc = 'EPjFWdd5AufqSSqeM2qN1xzybapC8G4wEGGkZwyTDt1v';

Map<String, dynamic> _tronTransfer({
  required String id,
  required String from,
  required String to,
  int sun = 4000000,
  int ms = 1781299809000,
}) =>
    {
      'txID': id,
      'block_timestamp': ms,
      'ret': [
        {'contractRet': 'SUCCESS', 'fee': 1100000}
      ],
      'raw_data': {
        'contract': [
          {
            'type': 'TransferContract',
            'parameter': {
              'value': {'owner_address': from, 'to_address': to, 'amount': sun}
            }
          }
        ]
      },
    };

void main() {
  group('Tron (TronGrid)', () {
    test('TRX and TRC-20 rows, with signer, fee and token contract', () {
      final rows = TronTxMapper.map(
        transactions: [
          _tronTransfer(id: 'a1', from: _meHex, to: _friendHex),
          {
            'txID': 'b2',
            'block_timestamp': 1781299900000,
            'ret': [
              {'contractRet': 'SUCCESS', 'fee': 6428500}
            ],
            'raw_data': {
              'contract': [
                {
                  'type': 'TriggerSmartContract',
                  'parameter': {
                    'value': {
                      'owner_address': _meHex,
                      'contract_address': _usdtTronHex,
                      'data': 'a9059cbb',
                    }
                  }
                }
              ]
            },
          },
          // Staking and resource delegation are not transfers.
          {
            'txID': 'c3',
            'block_timestamp': 1781299000000,
            'raw_data': {
              'contract': [
                {
                  'type': 'DelegateResourceContract',
                  'parameter': {
                    'value': {'owner_address': _meHex}
                  }
                }
              ]
            },
          },
        ],
        trc20: [
          {
            'transaction_id': 'b2',
            'token_info': {
              'symbol': 'USDT',
              'address': _usdtTron,
              'decimals': 6,
              'name': 'Tether USD'
            },
            'block_timestamp': 1781299900000,
            'from': _me,
            'to': _friend,
            'value': '1500000',
          },
          {
            'transaction_id': 'd4',
            'token_info': {
              'symbol': 'USDT',
              'address': _usdtTron,
              'decimals': 6,
            },
            'block_timestamp': 1781299950000,
            'from': _friend,
            'to': _me,
            'value': '2500000',
          },
        ],
        wallet: _me,
      );

      final byId = {for (final r in rows) r.hash: r};
      expect(byId.keys, unorderedEquals(['a1', 'b2', 'd4']));
      expect(rows.first.hash, 'd4', reason: 'newest first');

      final trx = byId['a1']!;
      expect(trx.type, OnChainTxType.send);
      expect(trx.tokenSymbol, 'TRX');
      expect(trx.value, 4.0);
      expect(trx.to, _friend);
      expect(trx.signer, _me);
      expect(trx.feeNative, closeTo(1.1, 1e-9));

      final usdtOut = byId['b2']!;
      expect(usdtOut.type, OnChainTxType.send);
      expect(usdtOut.value, 1.5);
      expect(usdtOut.contractAddress, _usdtTron);
      expect(usdtOut.signer, _me);
      expect(usdtOut.feeSymbol, 'TRX');

      final usdtIn = byId['d4']!;
      expect(usdtIn.type, OnChainTxType.receive);
      expect(usdtIn.value, 2.5);
      expect(usdtIn.signer, isNull,
          reason: 'its transaction was not on the page: the guard asks');
    });

    test('a TRC-20 row without a token contract is not shown', () {
      final rows = TronTxMapper.map(
        transactions: const [],
        trc20: [
          {
            'transaction_id': 'e5',
            'token_info': <String, dynamic>{},
            'block_timestamp': 1781299950000,
            'from': _me,
            'to': _friend,
            'value': '1000000000',
          }
        ],
        wallet: _me,
      );
      expect(rows, isEmpty);
    });

    test('an Approval event is not a received transfer', () {
      final rows = TronTxMapper.map(
        transactions: const [],
        trc20: [
          {
            'transaction_id': 'e6',
            'type': 'Approval',
            'token_info': <String, dynamic>{
              'address': 'TR7NHqjeKQxGTCi8q8ZY4pL8otSzgjLj6t',
              'symbol': 'USDT',
              'decimals': 6,
            },
            'block_timestamp': 1745272476000,
            'from': _friend,
            'to': _me,
            'value': '115792089237316195423570985008687907853269984665640564039457584007913129639935',
          }
        ],
        wallet: _me,
      );
      expect(rows, isEmpty);
    });

    test('pages both lists one after the other and carries both cursors',
        () async {
      final seen = <String>[];
      final client = MockClient((request) async {
        seen.add('${request.url.path}?${request.url.query}');
        final trc20 = request.url.path.endsWith('/trc20');
        return http.Response(
          jsonEncode({
            'success': true,
            'data': trc20
                ? []
                : [_tronTransfer(id: 'a1', from: _friendHex, to: _meHex)],
            'meta': {if (!trc20) 'fingerprint': 'FP1'},
          }),
          200,
        );
      });
      TronTxHistoryService.requestGap = Duration.zero;
      final source = TronTxHistoryService(client: client);
      final page = await source.fetch(address: _me, chainKey: 'tron');
      expect(page.transactions.single.type, OnChainTxType.receive);
      expect(page.nextCursor, 'tx~FP1~t20~');
      expect(seen.first, contains('/transactions/trc20'));
      expect(seen.last, isNot(contains('/trc20')));

      seen.clear();
      await source.fetch(
          address: _me, chainKey: 'tron', cursor: page.nextCursor);
      expect(seen, hasLength(1), reason: 'the TRC-20 list had ended');
      expect(seen.single, contains('fingerprint=FP1'));
    });

    test('"too many requests" is retried once, then reported', () async {
      var calls = 0;
      final client = MockClient((_) async {
        calls++;
        return http.Response('{"Error":"suspended for 3 s"}', 429);
      });
      TronTxHistoryService.retryPause = Duration.zero;
      TronTxHistoryService.requestGap = Duration.zero;
      await expectLater(
        TronTxHistoryService(client: client)
            .fetch(address: _me, chainKey: 'tron'),
        throwsA(isA<TxHistoryUnavailable>()
            .having((e) => e.message, 'message', 'HTTP 429')),
      );
      expect(calls, 2);
    });
  });

  group('Solana (RPC)', () {
    Map<String, dynamic> parsed({
      required List<Map<String, dynamic>> keys,
      required List<int> pre,
      required List<int> post,
      List<Map<String, dynamic>> preTok = const [],
      List<Map<String, dynamic>> postTok = const [],
      int fee = 5000,
    }) =>
        {
          'blockTime': 1795686425,
          'meta': {
            'err': null,
            'fee': fee,
            'preBalances': pre,
            'postBalances': post,
            'preTokenBalances': preTok,
            'postTokenBalances': postTok,
          },
          'transaction': {
            'message': {
              'accountKeys': keys,
              'instructions': [
                {
                  'program': 'system',
                  'parsed': {
                    'type': 'transfer',
                    'info': {'source': _sol, 'destination': _solFriend},
                  }
                }
              ],
            }
          },
        };

    Map<String, dynamic> tok(String owner, int index, String amount) => {
          'accountIndex': index,
          'mint': _usdc,
          'owner': owner,
          'uiTokenAmount': {'amount': amount, 'decimals': 6},
        };

    test('a SOL send: amount without the fee, signer and fee kept', () {
      final row = SolanaTxMapper.map(
        'sig1',
        parsed(
          keys: [
            {'pubkey': _sol, 'signer': true},
            {'pubkey': _solFriend, 'signer': false},
          ],
          pre: [2000000000, 0],
          post: [1499995000, 500000000],
        ),
        _sol,
      )!
          .single;
      expect(row.type, OnChainTxType.send);
      expect(row.value, 0.5);
      expect(row.tokenSymbol, 'SOL');
      expect(row.to, _solFriend);
      expect(row.signer, _sol);
      expect(row.feeNative, 0.000005);
    });

    test('a USDC receive is summed exactly, from the token balances', () {
      final row = SolanaTxMapper.map(
        'sig2',
        parsed(
          keys: [
            {'pubkey': _solFriend, 'signer': true},
            {'pubkey': _sol, 'signer': false},
          ],
          pre: [10000000, 0],
          post: [9995000, 0],
          preTok: [tok(_solFriend, 2, '14314310'), tok(_sol, 3, '112799816')],
          postTok: [tok(_solFriend, 2, '518'), tok(_sol, 3, '127110039')],
        ),
        _sol,
      )!
          .single;
      expect(row.type, OnChainTxType.receive);
      expect(row.value, 14.310223, reason: 'no 14.310222999999993');
      expect(row.contractAddress, _usdc);
      expect(row.tokenSymbol, 'USDC');
      expect(row.from, _solFriend);
      expect(row.feeNative, isNull, reason: 'the sender paid it');
    });

    test('a transaction that moved nothing of this wallet is left out', () {
      expect(
        SolanaTxMapper.map(
          'sig3',
          parsed(
            keys: [
              {'pubkey': _solFriend, 'signer': true},
              {'pubkey': _sol, 'signer': false},
            ],
            pre: [10, 5],
            post: [5, 5],
          ),
          _sol,
        ),
        isNull,
      );
    });

    test(
        'signatures, then one batch of parsed transactions; the cursor is '
        'the oldest signature', () async {
      final methods = <String>[];
      final client = MockClient((request) async {
        final body = jsonDecode(request.body);
        if (body is Map) {
          methods.add(body['method'] as String);
          expect((body['params'] as List)[1], {'limit': 10});
          return http.Response(
            jsonEncode({
              'jsonrpc': '2.0',
              'id': 1,
              'result': [
                for (var i = 0; i < 10; i++) {'signature': 's$i'}
              ],
            }),
            200,
          );
        }
        final batch = body as List;
        methods.add('batch x${batch.length}');
        expect(
            (batch.first as Map)['params'][1]['maxSupportedTransactionVersion'],
            1);
        return http.Response(
          jsonEncode([
            for (final call in batch)
              {
                'jsonrpc': '2.0',
                'id': (call as Map)['id'],
                'result': parsed(
                  keys: [
                    {'pubkey': _sol, 'signer': true},
                    {'pubkey': _solFriend, 'signer': false},
                  ],
                  pre: [2000000000, 0],
                  post: [1999995000 - 1000000, 1000000],
                ),
              }
          ]),
          200,
        );
      });
      final page = await SolanaTxHistoryService(client: client, rpcUrl: 'x:')
          .fetch(address: _sol, chainKey: 'solana');
      expect(methods, ['getSignaturesForAddress', 'batch x10']);
      expect(page.transactions, hasLength(10));
      expect(page.nextCursor, 's9');
    });
  });

  test('Ankr: "too many requests" is retried once before failing', () async {
    final config = AnkrConfigService.instance..setKeyForTest('KEY');
    addTearDown(() => config.setKeyForTest(''));
    AnkrTxHistoryService.retryPause = Duration.zero;
    var calls = 0;
    final client = MockClient((request) async {
      calls++;
      if (calls <= 2) return http.Response('busy', 429);
      final method = (jsonDecode(request.body) as Map)['method'];
      return http.Response(
        jsonEncode({
          'jsonrpc': '2.0',
          'id': 1,
          'result': method == 'ankr_getTransactionsByAddress'
              ? {'transactions': []}
              : {'transfers': []},
        }),
        200,
      );
    });
    final page = await AnkrTxHistoryService(client: client, config: config)
        .fetch(address: '0x1', chainKey: 'polygon');
    expect(page.transactions, isEmpty);
  });
}
