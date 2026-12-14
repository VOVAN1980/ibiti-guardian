// How the country signals are combined (lib/services/region/
// region_signals.dart): the strictest strong signal wins, the locale alone
// never warns, no signal means no warning.

import 'package:flutter_test/flutter_test.dart';
import 'package:ibiti_guardian/services/region/exchange_region_rules.dart';
import 'package:ibiti_guardian/services/region/region_signals.dart';

void main() {
  test('no signal at all: no warning for any exchange', () {
    for (final ex in ExchangeRegionRules.exchangeIds) {
      final v = resolveRegionVerdict(ex, RegionSignals.empty);
      expect(v.shouldWarn, isFalse, reason: ex);
      expect(v.country, isNull);
    }
  });

  test('the device locale alone never warns', () {
    final s = RegionSignals(localeCountry: 'RU');
    expect(s.hasStrongSignal, isFalse);
    expect(resolveRegionVerdict('mexc', s).shouldWarn, isFalse);
  });

  test('IP country alone is enough', () {
    final v = resolveRegionVerdict('mexc', RegionSignals(ipCountry: 'ru'));
    expect(v.restriction, RegionRestriction.prohibited);
    expect(v.country, 'RU');
    expect(v.source, RegionSource.ip);
  });

  test('SIM country alone is enough', () {
    final v = resolveRegionVerdict('binance', RegionSignals(simCountry: 'us'));
    expect(v.restriction, RegionRestriction.prohibited);
    expect(v.source, RegionSource.sim);
  });

  test('VPN: IP says Germany, mobile network says Russia → Russia', () {
    final s = RegionSignals(
      ipCountry: 'DE',
      networkCountry: 'ru',
      simCountry: 'ru',
    );
    expect(s.ipDisagreesWithPhone, isTrue);
    final v = resolveRegionVerdict('mexc', s);
    expect(v.restriction, RegionRestriction.prohibited);
    expect(v.country, 'RU');
    expect(v.source, RegionSource.network);
  });

  test('VPN the other way: IP restricted, phone not → still warned', () {
    final v = resolveRegionVerdict(
        'binance', RegionSignals(ipCountry: 'US', networkCountry: 'DE'));
    expect(v.restriction, RegionRestriction.prohibited);
    expect(v.country, 'US');
    expect(v.source, RegionSource.ip);
  });

  test('prohibited beats limited across signals', () {
    // OKX: US is limited, Canada prohibited.
    final v = resolveRegionVerdict(
        'okx', RegionSignals(networkCountry: 'US', ipCountry: 'CA'));
    expect(v.restriction, RegionRestriction.prohibited);
    expect(v.country, 'CA');
  });

  test('limited when that is the strictest answer', () {
    final v = resolveRegionVerdict(
        'okx', RegionSignals(networkCountry: 'US', ipCountry: 'DE'));
    expect(v.restriction, RegionRestriction.limited);
    expect(v.country, 'US');
  });

  test('same strictness: the country the locale agrees with is named', () {
    final s = RegionSignals(
      networkCountry: 'GB',
      ipCountry: 'RU',
      localeCountry: 'RU',
    );
    expect(resolveRegionVerdict('mexc', s).country, 'RU');
    // Without a locale hint the mobile network comes first.
    final noHint = RegionSignals(networkCountry: 'GB', ipCountry: 'RU');
    expect(resolveRegionVerdict('mexc', noHint).country, 'GB');
  });

  test('served everywhere the signals point: no warning', () {
    final s =
        RegionSignals(ipCountry: 'DE', networkCountry: 'DE', simCountry: 'DE');
    expect(resolveRegionVerdict('mexc', s).shouldWarn, isFalse);
    expect(resolveRegionVerdict('binance', s).shouldWarn, isFalse);
    expect(resolveRegionVerdict('okx', s).shouldWarn, isFalse);
    // Gate.com lists Germany.
    expect(resolveRegionVerdict('gateio', s).country, 'DE');
  });

  test('a territory is named as its country', () {
    final v = resolveRegionVerdict('okx', RegionSignals(ipCountry: 'PR'));
    expect(v.restriction, RegionRestriction.prohibited);
    expect(v.country, 'US');
  });

  test('junk codes are ignored like a missing signal', () {
    final s =
        RegionSignals(ipCountry: 'XX', networkCountry: '', simCountry: 'T1');
    expect(s.hasStrongSignal, isFalse);
    expect(resolveRegionVerdict('mexc', s).shouldWarn, isFalse);
  });
}
