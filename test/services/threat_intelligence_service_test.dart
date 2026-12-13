import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:ibiti_guardian/services/threat_intelligence_service.dart';

Map<String, String> _clean() => {
      'stealing_attack': '0',
      'phishing_activities': '0',
      'blacklist_doubt': '0',
      'mixer': '0',
      'number_of_malicious_contracts_created': '0',
      'data_source': '',
    };

void main() {
  final intel = ThreatIntelligenceService.instance;
  late List<Uri> calls;

  void answer(Map<String, String> result, {int status = 200, int code = 1}) {
    calls = [];
    intel.debugReset();
    intel.debugUseClient(() => MockClient((req) async {
          calls.add(req.url);
          return http.Response(
              jsonEncode({'code': code, 'message': 'ok', 'result': result}),
              status);
        }));
  }

  test('flags a reported drainer and remembers it for lookup', () async {
    answer({..._clean(), 'stealing_attack': '1', 'data_source': 'SlowMist'});
    final r = await intel.check(chainId: 56, address: '0xAbC');
    expect(r, isNotNull);
    expect(r!.category, ThreatCategory.drainer);
    expect(calls.single.toString(),
        contains('/address_security/0xAbC?chain_id=56'));
    expect(intel.lookup(56, '0xabc'), isNotNull);
  });

  test('a clean address is not flagged and is cached for a day', () async {
    answer(_clean());
    expect(await intel.check(chainId: 1, address: '0x1'), isNull);
    expect(await intel.check(chainId: 1, address: '0x1'), isNull);
    expect(calls, hasLength(1));
  });

  test('a mixer alone is not treated as a scam', () async {
    answer({..._clean(), 'mixer': '1'});
    expect(await intel.check(chainId: 1, address: '0x2'), isNull);
  });

  test('creator of malicious contracts is flagged', () async {
    answer({..._clean(), 'number_of_malicious_contracts_created': '3'});
    expect(await intel.check(chainId: 8453, address: '0x3'), isNotNull);
  });

  test('Tron uses the tron feed; Solana is not checked', () async {
    answer(_clean());
    await intel.check(chainId: 0, address: 'TXyz', chainKey: 'tron');
    expect(calls.single.queryParameters['chain_id'], 'tron');
    expect(await intel.check(chainId: 0, address: 'So1', chainKey: 'solana'),
        isNull);
    expect(calls, hasLength(1));
  });

  test('feed errors never flag and are not cached', () async {
    answer(_clean(), status: 500);
    expect(await intel.check(chainId: 56, address: '0x4'), isNull);
    answer(_clean(), code: 5000);
    expect(await intel.check(chainId: 56, address: '0x4'), isNull);
    expect(calls, hasLength(1));
    intel.debugUseClient(
        () => MockClient((_) async => throw Exception('offline')));
    expect(await intel.check(chainId: 56, address: '0x5'), isNull);
  });

  test('prefetch checks each address once', () async {
    answer(_clean());
    await intel.prefetch(
        chainId: 56, addresses: ['0xa', '0xb', '0xa', '0xc']);
    expect(calls, hasLength(3));
  });
}
