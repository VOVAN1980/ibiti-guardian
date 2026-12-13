import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:ibiti_guardian/models/on_chain_tx.dart';
import 'package:ibiti_guardian/services/ankr/ankr_tx_history_service.dart';
import 'package:ibiti_guardian/services/history/forged_transfer_guard.dart';
import 'package:ibiti_guardian/services/history/history_token_trust.dart';
import 'package:ibiti_guardian/services/history/tx_history_service.dart';
import 'package:ibiti_guardian/services/history/tx_history_source.dart';

// Synthetic addresses: no user's account belongs in a committed fixture.
const _me = '0x1010101010101010101010101010101010101010';
const _exchange = '0x2020202020202020202020202020202020202021';
// Same start and end as the exchange address, another middle.
const _lookAlike = '0x2020aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa2021';
const _scammer = '0x3030303030303030303030303030303030303030';
const _usdt = '0x55d398326f99059ff775485246999027b3197955';
const _fakeUsdt = '0x4040404040404040404040404040404040404040';
const _memeCoin = '0x5050505050505050505050505050505050505050';

OnChainTx _row({
  required String hash,
  required OnChainTxType type,
  String? contract,
  String symbol = 'USDT',
  double value = 10,
  String? signer,
  String from = _me,
  String to = _exchange,
}) =>
    OnChainTx(
      hash: hash,
      type: type,
      from: from,
      to: to,
      value: value,
      tokenSymbol: contract == null ? 'BNB' : symbol,
      contractAddress: contract,
      blockTimestamp: DateTime.utc(2026, 12, 5),
      isSuccess: true,
      chainKey: 'bsc',
      signer: signer,
    );

bool _known(String contract) => contract == _usdt;

void main() {
  group('ForgedTransferGuard', () {
    late List<String> lookedUp;
    late Map<String, String?> signers;

    Future<String?> signerOf(String hash) async {
      lookedUp.add(hash);
      return signers[hash];
    }

    Future<List<String>> keep(List<OnChainTx> rows) async =>
        (await ForgedTransferGuard.clean(rows,
                wallet: _me, isKnownToken: _known, signerOf: signerOf))
            .map((t) => t.hash)
            .toList();

    setUp(() {
      lookedUp = [];
      signers = {};
    });

    test(
        'a "sent 10 USDT" of a look-alike token that someone else signed is '
        'dropped', () async {
      signers['0xfake'] = _scammer;
      final kept = await keep([
        _row(
            hash: '0xreal',
            type: OnChainTxType.send,
            contract: _usdt,
            signer: _me),
        _row(
            hash: '0xfake',
            type: OnChainTxType.send,
            contract: _fakeUsdt,
            symbol: 'U S DΤ',
            to: _lookAlike),
      ]);
      expect(kept, ['0xreal']);
      expect(lookedUp, ['0xfake'],
          reason: 'the real USDT send needs no network lookup');
    });

    test('a stranger\'s call on the real USDT contract is not the wallet\'s',
        () async {
      final kept = await keep([
        // Zero-amount transferFrom planted by a poisoner: listed as a plain
        // contract call with the wallet in its logs.
        _row(hash: 'poison', type: OnChainTxType.other, contract: null,
            value: 0, signer: _scammer, from: _scammer, to: _usdt),
        // A fake token's Approval event naming the wallet.
        _row(hash: 'fake-approve', type: OnChainTxType.approval,
            contract: _fakeUsdt, value: 0, signer: _scammer, from: _scammer),
        // The owner's own contract call and approval stay.
        _row(hash: 'own-call', type: OnChainTxType.other, contract: null,
            value: 0, signer: _me, to: _usdt),
        _row(hash: 'own-approve', type: OnChainTxType.approval,
            contract: _usdt, value: 0, signer: _me),
        // Signer unknown: kept, nothing to judge it by.
        _row(hash: 'unknown-call', type: OnChainTxType.other, contract: null,
            value: 0, signer: null, to: _usdt),
      ]);
      expect(kept, ['own-call', 'own-approve', 'unknown-call']);
      expect(lookedUp, isEmpty);
    });

    test('anything "received" from a look-alike of a real counterparty goes',
        () async {
      final kept = await keep([
        // The owner really pays the exchange.
        _row(hash: 'real-send', type: OnChainTxType.send, contract: _usdt,
            value: 10, signer: _me, to: _exchange),
        // Dust and a real-token "receive" from its look-alike: poisoning.
        _row(hash: 'dust', type: OnChainTxType.receive, contract: null,
            value: 0.01, from: _lookAlike, to: _me, signer: _lookAlike),
        _row(hash: 'bait', type: OnChainTxType.receive, contract: _usdt,
            value: 0.1, from: _lookAlike, to: _me, signer: _lookAlike),
        // A small but real payment from an unrelated address stays.
        _row(hash: 'tip', type: OnChainTxType.receive, contract: null,
            value: 0.00002, from: _scammer, to: _me, signer: _scammer),
      ]);
      expect(kept, ['real-send', 'tip']);
    });

    test('a send that cannot be confirmed is not shown', () async {
      Future<String?> failing(String _) async => throw Exception('offline');
      final kept = await ForgedTransferGuard.clean([
        _row(hash: '0xa', type: OnChainTxType.send, contract: _fakeUsdt),
      ], wallet: _me, isKnownToken: _known, signerOf: failing);
      expect(kept, isEmpty);
      expect(
          await keep([
            _row(hash: '0xb', type: OnChainTxType.send, contract: _fakeUsdt)
          ]),
          isEmpty,
          reason: 'no signer known at all');
    });

    test('the owner\'s own send of any token stays', () async {
      signers['0xlookup'] = _me.toUpperCase();
      final kept = await keep([
        _row(
            hash: '0xsigned',
            type: OnChainTxType.send,
            contract: _memeCoin,
            symbol: 'MEME',
            signer: _me),
        _row(
            hash: '0xlookup',
            type: OnChainTxType.send,
            contract: _memeCoin,
            symbol: 'MEME'),
      ]);
      expect(kept, ['0xsigned', '0xlookup']);
      expect(lookedUp, ['0xlookup']);
    });

    test(
        'real USDT pulled out by an approved spender stays visible: the owner '
        'must see a drain', () async {
      final kept = await keep([
        _row(
            hash: '0xdrain',
            type: OnChainTxType.send,
            contract: _usdt,
            signer: _scammer,
            to: _scammer),
      ]);
      expect(kept, ['0xdrain']);
    });

    test('zero-amount token rows planted by others are dropped both ways',
        () async {
      signers['0xzero-out'] = _scammer;
      final kept = await keep([
        _row(
            hash: '0xzero-out',
            type: OnChainTxType.send,
            contract: _usdt,
            value: 0,
            to: _lookAlike),
        _row(
            hash: '0xzero-in',
            type: OnChainTxType.receive,
            contract: _usdt,
            value: 0,
            from: _lookAlike,
            to: _me,
            signer: _scammer),
      ]);
      expect(kept, isEmpty);
    });

    test(
        'an unknown token dropped on the wallet is hidden; own sends and '
        'approvals stay', () async {
      final kept = await keep([
        _row(
            hash: '0xairdrop',
            type: OnChainTxType.receive,
            contract: _memeCoin,
            symbol: 'SPAM',
            from: _scammer,
            to: _me,
            signer: _scammer),
        _row(hash: '0xnative', type: OnChainTxType.send, signer: _me),
        _row(
            hash: '0xapprove',
            type: OnChainTxType.approval,
            contract: _usdt,
            value: 0,
            signer: _me),
      ]);
      expect(kept, ['0xnative', '0xapprove']);
      expect(lookedUp, isEmpty);
    });

    test('a known token received stays; dust of the coin from a stranger goes',
        () async {
      final kept = await keep([
        _row(hash: '0xusdt-in', type: OnChainTxType.receive, contract: _usdt,
            value: 10.99, from: _exchange, to: _me, signer: _exchange),
        _row(hash: '0xdust', type: OnChainTxType.receive, contract: null,
            value: 0.0000001, from: _lookAlike, to: _me, signer: _lookAlike),
        _row(hash: '0xbnb-in', type: OnChainTxType.receive, contract: null,
            value: 0.05, from: _exchange, to: _me, signer: _exchange),
      ]);
      expect(kept, ['0xusdt-in', '0xbnb-in']);
    });
  });

  group('TxHistoryService', () {
    tearDown(() {
      TxHistoryService.sources = [];
      TxHistoryService.isKnownToken = isKnownHistoryToken;
      TxHistoryService.signerOf = TxSignerLookup.signerOf;
    });

    test('every screen gets the history without planted sends', () async {
      TxHistoryService.sources = [
        _ListSource([
          _row(
              hash: '0xreal',
              type: OnChainTxType.send,
              contract: _usdt,
              signer: _me),
          _row(
              hash: '0xfake',
              type: OnChainTxType.send,
              contract: _fakeUsdt,
              to: _lookAlike),
        ])
      ];
      TxHistoryService.isKnownToken = (_, c) => _known(c);
      TxHistoryService.signerOf = (_, __) async => _scammer;
      final page = await TxHistoryService.fetch(address: _me, chainKey: 'bsc');
      expect(page.transactions.map((t) => t.hash), ['0xreal']);
    });
  });

  group('Ankr rows know their signer', () {
    test('from the transaction row, or unknown when only the transfer came',
        () {
      final rows = AnkrTxMapper.map(
        transactions: [
          {
            'hash': '0xreal',
            'from': _me,
            'to': _usdt,
            'value': '0x0',
            'status': '0x1',
            'input': '0x',
            'gasUsed': '0x5208',
            'gasPrice': '0x3b9aca00',
            'timestamp': '0x6700a000',
          }
        ],
        transfers: [
          for (final (hash, contract) in [
            ('0xreal', _usdt),
            ('0xfake', _fakeUsdt)
          ])
            {
              'transactionHash': hash,
              'fromAddress': _me,
              'toAddress': hash == '0xreal' ? _exchange : _lookAlike,
              'tokenSymbol': 'USDT',
              'tokenName': 'USDT',
              'tokenDecimals': 18,
              'contractAddress': contract,
              'value': '10',
              'timestamp': 1728127000,
            }
        ],
        wallet: _me,
        chainKey: 'bsc',
        nativeSymbol: 'BNB',
      );
      final byHash = {for (final r in rows) r.hash: r};
      expect(byHash['0xreal']!.signer, _me);
      expect(byHash['0xfake']!.signer, isNull,
          reason: 'a planted transfer has no transaction signed by the wallet');
      expect(byHash['0xfake']!.type, OnChainTxType.send);
    });
  });

  group('TxSignerLookup', () {
    tearDown(() {
      TxSignerLookup.createClient = http.Client.new;
      TxSignerLookup.clearCacheForTest();
    });

    test('reads the sender once and remembers it', () async {
      var calls = 0;
      TxSignerLookup.createClient = () => MockClient((request) async {
            calls++;
            final body = jsonDecode(request.body) as Map<String, dynamic>;
            expect(body['method'], 'eth_getTransactionByHash');
            expect(body['params'], ['0xabc']);
            return http.Response(
                jsonEncode({
                  'jsonrpc': '2.0',
                  'id': 1,
                  'result': {'hash': '0xabc', 'from': _scammer.toUpperCase()},
                }),
                200);
          });
      expect(await TxSignerLookup.signerOf('bsc', '0xabc'), _scammer);
      expect(await TxSignerLookup.signerOf('bsc', '0xABC'), _scammer);
      expect(calls, 1);
    });

    test('a failed answer gives no signer', () async {
      TxSignerLookup.createClient =
          () => MockClient((_) async => http.Response('busy', 429));
      expect(await TxSignerLookup.signerOf('bsc', '0xdef'), isNull);
    });
  });
}

class _ListSource implements TxHistorySource {
  _ListSource(this.rows);
  final List<OnChainTx> rows;

  @override
  String get name => 'list';

  @override
  bool supports(String chainKey) => true;

  @override
  Future<bool> isConfigured() async => true;

  @override
  Future<HistoryPage> fetch({
    required String address,
    required String chainKey,
    String? cursor,
  }) async =>
      HistoryPage(rows, null);
}
