import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:ibiti_guardian/utils/native_send_reserve.dart';

void main() {
  group('NativeSendReserve', () {
    test('EVM reserve is three plain-transfer fees at the gas price', () {
      // 10 gwei × 21000 × 3 = 0.00063 ETH, above the 0.00005 floor.
      final r =
          NativeSendReserve.evmReserve('ethereum', BigInt.from(10000000000));
      expect(r, closeTo(0.00063, 1e-12));
    });

    test('EVM reserve never drops below the network floor', () {
      final r = NativeSendReserve.evmReserve('bsc', BigInt.from(100000000));
      expect(r, NativeSendReserve.floorFor('bsc'));
    });

    test('Tron and Solana use a fixed reserve without a network call',
        () async {
      var called = false;
      final client = MockClient((_) async {
        called = true;
        return http.Response('{}', 200);
      });
      expect(await NativeSendReserve.forChain('tron', client: client), 1.1);
      expect(
          await NativeSendReserve.forChain('solana', client: client), 0.0001);
      expect(called, isFalse);
    });

    test('reads the gas price on EVM networks', () async {
      final client = MockClient((req) async {
        expect(jsonDecode(req.body)['method'], 'eth_gasPrice');
        return http.Response(
            jsonEncode({'jsonrpc': '2.0', 'id': 1, 'result': '0x2540be400'}),
            200);
      });
      final r = await NativeSendReserve.forChain('ethereum', client: client);
      expect(r, closeTo(0.00063, 1e-12));
    });

    test('falls back to the floor when the network fails', () async {
      final client = MockClient((_) async => throw Exception('offline'));
      expect(await NativeSendReserve.forChain('polygon', client: client),
          NativeSendReserve.floorFor('polygon'));
    });
    test('swap reserve covers an aggregator route, not just a transfer', () {
      // 10 gwei × 300000 × 3 = 0.009 ETH.
      expect(
          NativeSendReserve.evmReserve('ethereum', BigInt.from(10000000000),
              swap: true),
          closeTo(0.009, 1e-12));
      expect(NativeSendReserve.floorFor('tron', swap: true), 30);
      expect(NativeSendReserve.floorFor('solana', swap: true), 0.01);
    });
  });
}
