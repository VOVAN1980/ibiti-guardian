// RegionService: the Cloudflare trace parser, the IP-country cache, and
// that every failure ends in "no warning" instead of an error. No real
// network: requests go to a MockClient.

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:ibiti_guardian/services/region/exchange_region_rules.dart';
import 'package:ibiti_guardian/services/region/region_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _trace = 'fl=123f45\n'
    'h=www.cloudflare.com\n'
    'ip=203.0.113.7\n'
    'ts=1765600000.123\n'
    'visit_scheme=https\n'
    'uag=Dart\n'
    'colo=FRA\n'
    'sliver=none\n'
    'http=http/2\n'
    'loc=RU\n'
    'tls=TLSv1.3\n'
    'sni=plaintext\n'
    'warp=off\n'
    'gateway=off\n'
    'rbi=off\n'
    'kex=X25519\n';

typedef _Phone = ({String? network, String? sim});

Future<_Phone> _noPhone() async => (network: null, sim: null);

void main() {
  group('parseCloudflareTrace', () {
    test('reads loc=', () {
      expect(parseCloudflareTrace(_trace), 'RU');
      expect(parseCloudflareTrace('loc=de'), 'DE');
      expect(parseCloudflareTrace('ip=1.2.3.4\r\nloc=US\r\n'), 'US');
    });

    test('unknown, Tor, missing or junk → null', () {
      expect(parseCloudflareTrace('loc=XX\n'), isNull);
      expect(parseCloudflareTrace('loc=T1\n'), isNull);
      expect(parseCloudflareTrace('ip=1.2.3.4\ncolo=FRA\n'), isNull);
      expect(parseCloudflareTrace(''), isNull);
      expect(parseCloudflareTrace('<html>blocked</html>'), isNull);
      // "colo" is the Cloudflare data centre, not the country.
      expect(parseCloudflareTrace('colo=FRA\nflloc=DE\n'), isNull);
    });
  });

  group('RegionService', () {
    late DateTime now;
    late List<Uri> calls;

    setUp(() {
      SharedPreferences.setMockInitialValues({});
      now = DateTime(2026, 12, 13, 12);
      calls = [];
    });

    RegionService service(
      Future<http.Response> Function(http.Request) handler, {
      Future<_Phone> Function()? phone,
      String? locale,
    }) =>
        RegionService(
          client: MockClient((req) {
            calls.add(req.url);
            return handler(req);
          }),
          telephony: phone ?? _noPhone,
          localeCountry: () => locale,
          now: () => now,
        );

    test('IP country from the trace drives the warning', () async {
      final s = service((_) async => http.Response(_trace, 200));
      await s.ensureLoaded();
      expect(s.signals.ipCountry, 'RU');
      expect(s.verdictFor('mexc').restriction, RegionRestriction.prohibited);
      expect(s.verdictFor('binance').shouldWarn, isFalse);
      expect(
          s.warningsFor(['mexc', 'binance', 'okx', 'gateio']).map(
              (v) => v.exchangeId),
          ['mexc', 'gateio']);
    });

    test('every lookup failing: no warning, no error', () async {
      final s = service((_) async => throw Exception('offline'),
          phone: () async => throw Exception('no channel'), locale: 'RU');
      await s.ensureLoaded();
      expect(s.signals.hasStrongSignal, isFalse);
      for (final ex in ExchangeRegionRules.exchangeIds) {
        expect(s.verdictFor(ex).shouldWarn, isFalse, reason: ex);
      }
      // Both trace addresses were tried.
      expect(calls.map((u) => u.host), ['www.cloudflare.com', '1.1.1.1']);
    });

    test('a slow trace times out instead of hanging', () async {
      final s = RegionService(
        client: MockClient((_) => Future.delayed(
            const Duration(milliseconds: 500),
            () => http.Response(_trace, 200))),
        telephony: _noPhone,
        localeCountry: () => null,
        now: () => now,
        ipTimeout: const Duration(milliseconds: 20),
      );
      await s.ensureLoaded();
      expect(s.signals.ipCountry, isNull);
    });

    test('second address is used when the first fails', () async {
      final s = service((req) async => req.url.host == '1.1.1.1'
          ? http.Response('loc=GB\n', 200)
          : http.Response('', 403));
      await s.ensureLoaded();
      expect(s.signals.ipCountry, 'GB');
    });

    test('SIM / network country warns even when the IP is fine (VPN)',
        () async {
      final s = service((_) async => http.Response('loc=DE\n', 200),
          phone: () async => (network: 'ru', sim: 'ru'));
      await s.ensureLoaded();
      expect(s.signals.ipDisagreesWithPhone, isTrue);
      final v = s.verdictFor('mexc');
      expect(v.restriction, RegionRestriction.prohibited);
      expect(v.country, 'RU');
    });

    test('phone failure still leaves the IP signal', () async {
      final s = service((_) async => http.Response('loc=US\n', 200),
          phone: () async => throw Exception('MissingPlugin'));
      await s.ensureLoaded();
      expect(s.verdictFor('binance').country, 'US');
    });

    test('fresh cached IP country: no request', () async {
      SharedPreferences.setMockInitialValues({
        'region_ip_country': 'CA',
        'region_ip_country_at':
            now.subtract(const Duration(hours: 1)).millisecondsSinceEpoch,
      });
      final s = service((_) async => http.Response('loc=DE\n', 200));
      await s.ensureLoaded();
      expect(calls, isEmpty);
      expect(s.signals.ipCountry, 'CA');
    });

    test('stale cache is refreshed and saved', () async {
      SharedPreferences.setMockInitialValues({
        'region_ip_country': 'CA',
        'region_ip_country_at':
            now.subtract(const Duration(hours: 5)).millisecondsSinceEpoch,
      });
      final s = service((_) async => http.Response('loc=DE\n', 200));
      await s.ensureLoaded();
      expect(calls, hasLength(1));
      expect(s.signals.ipCountry, 'DE');
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('region_ip_country'), 'DE');
      expect(prefs.getInt('region_ip_country_at'), now.millisecondsSinceEpoch);
    });

    test('lookup fails: a cache under a day old is still used', () async {
      SharedPreferences.setMockInitialValues({
        'region_ip_country': 'US',
        'region_ip_country_at':
            now.subtract(const Duration(hours: 10)).millisecondsSinceEpoch,
      });
      final s = service((_) async => http.Response('', 500));
      await s.ensureLoaded();
      expect(s.signals.ipCountry, 'US');
    });

    test('lookup fails: a cache over a day old is dropped', () async {
      SharedPreferences.setMockInitialValues({
        'region_ip_country': 'US',
        'region_ip_country_at':
            now.subtract(const Duration(hours: 30)).millisecondsSinceEpoch,
      });
      final s = service((_) async => http.Response('', 500));
      await s.ensureLoaded();
      expect(s.signals.ipCountry, isNull);
      expect(s.verdictFor('binance').shouldWarn, isFalse);
    });

    test('checks again only after recheckAfter; parallel calls share one',
        () async {
      final s = service((_) async => http.Response('loc=DE\n', 200));
      await Future.wait([s.ensureLoaded(), s.ensureLoaded()]);
      expect(calls, hasLength(1));
      await s.ensureLoaded();
      expect(calls, hasLength(1)); // within 10 min, and the IP is cached
      now = now.add(const Duration(hours: 4));
      await s.ensureLoaded();
      expect(calls, hasLength(2));
    });

    test('listeners hear about a new country', () async {
      final s = service((_) async => http.Response('loc=NL\n', 200));
      var heard = 0;
      s.addListener(() => heard++);
      await s.ensureLoaded();
      expect(heard, 1);
      expect(s.verdictFor('binance').country, 'NL');
    });
  });
}
