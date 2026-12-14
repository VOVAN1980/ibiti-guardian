// Which countries each exchange does not serve (lib/services/region/
// exchange_region_rules.dart). The lists come from the exchanges' own terms;
// these tests pin the reading so a change is a deliberate one.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ibiti_guardian/services/region/exchange_region_rules.dart';

RegionRestriction r(String exchange, String? country) =>
    ExchangeRegionRules.restrictionFor(exchange, country);

void main() {
  group('normalizeCountry', () {
    test('upper-cases and trims real codes', () {
      expect(normalizeCountry('ru'), 'RU');
      expect(normalizeCountry(' de\n'), 'DE');
    });

    test('drops unknown, Tor and placeholder codes', () {
      for (final bad in [null, '', 'X', 'RUS', 'XX', 'T1', 'ZZ', 'EU', 'A1']) {
        expect(normalizeCountry(bad), isNull, reason: '$bad');
      }
    });
  });

  test('exchange ids are normalised', () {
    expect(ExchangeRegionRules.normalizeExchangeId('Gate.io'), 'gateio');
    expect(ExchangeRegionRules.normalizeExchangeId('gate.io'), 'gateio');
    expect(ExchangeRegionRules.normalizeExchangeId('MEXC'), 'mexc');
    expect(ExchangeRegionRules.exchangeIds,
        unorderedEquals(['mexc', 'binance', 'okx', 'gateio']));
  });

  group('MEXC (mexc.com/terms, 9 Dec 2026)', () {
    test('prohibited jurisdictions', () {
      for (final c in [
        'KP', 'CU', 'SD', 'IR', 'CN', 'SG', 'MY', 'US', 'GB', 'HK', 'KZ', //
        'RU', 'BY', 'CA', 'FR', 'NL',
      ]) {
        expect(r('mexc', c), RegionRestriction.prohibited, reason: c);
      }
    });

    test('French overseas regions count as France', () {
      for (final c in ['GP', 'GF', 'MQ', 'YT', 'RE', 'MF', 'BL']) {
        expect(r('mexc', c), RegionRestriction.prohibited, reason: c);
      }
      expect(ExchangeRegionRules.displayCountry('RE'), 'FR');
    });

    test('served countries', () {
      for (final c in ['DE', 'UA', 'TR', 'BR', 'IN', 'JP', 'AE']) {
        expect(r('mexc', c), RegionRestriction.none, reason: c);
      }
    });
  });

  group('Binance (list of prohibited countries, 5 Jan 2026)', () {
    test('prohibited', () {
      for (final c in ['US', 'CA', 'NL', 'CU', 'KP', 'IR']) {
        expect(r('binance', c), RegionRestriction.prohibited, reason: c);
      }
    });

    test('Russia, Germany, UK are not on the list', () {
      for (final c in ['RU', 'DE', 'GB', 'FR', 'UA', 'CN']) {
        expect(r('binance', c), RegionRestriction.none, reason: c);
      }
    });
  });

  group('OKX global (risk & compliance disclosure, 14 Nov 2026)', () {
    test('restricted locations', () {
      for (final c in [
        'AF', 'CA', 'CU', 'HK', 'IR', 'IN', 'JP', 'MY', 'NP', 'KP', 'SY', //
        'UZ', 'PR', 'GU', 'VI', 'AS', 'MP',
      ]) {
        expect(r('okx', c), RegionRestriction.prohibited, reason: c);
      }
    });

    test('US (some states only) and Bahamas (retail) are limited', () {
      expect(r('okx', 'US'), RegionRestriction.limited);
      expect(r('okx', 'BS'), RegionRestriction.limited);
    });

    test('derivatives/P2P-only limits and EEA do not warn (spot app)', () {
      for (final c in ['AU', 'BR', 'ER', 'RU', 'KR', 'GB', 'DE', 'FR', 'NL']) {
        expect(r('okx', c), RegionRestriction.none, reason: c);
      }
    });
  });

  group('Gate (gate.com user agreement 2.5, 22 Jul 2026)', () {
    test('restricted locations', () {
      for (final c in [
        'US', 'CN', 'SG', 'CA', 'FR', 'DE', 'HK', 'MY', 'MT', 'CU', 'IR', //
        'KP', 'SD', 'ES', 'NL', 'GB', 'MM', 'VE', 'UZ', 'AT', 'IN', 'ID',
        'JP', 'AR', 'KH', 'AE', 'TH', 'KR', 'PH', 'PK', 'VN', 'RU', 'BY',
      ]) {
        expect(r('gateio', c), RegionRestriction.prohibited, reason: c);
        expect(r('Gate.io', c), RegionRestriction.prohibited, reason: c);
      }
    });

    test('served countries', () {
      for (final c in ['UA', 'TR', 'BR', 'IT', 'PL', 'KZ']) {
        expect(r('gateio', c), RegionRestriction.none, reason: c);
      }
    });
  });

  test('US territories count as the United States where the US is listed', () {
    for (final ex in ['mexc', 'binance', 'gateio']) {
      expect(r(ex, 'PR'), RegionRestriction.prohibited, reason: ex);
    }
    expect(ExchangeRegionRules.displayCountry('PR'), 'US');
  });

  test('unknown exchange or country: nothing to warn about', () {
    expect(r('kraken', 'US'), RegionRestriction.none);
    expect(r('mexc', null), RegionRestriction.none);
    expect(r('mexc', 'XX'), RegionRestriction.none);
    expect(r('mexc', 'us'), RegionRestriction.prohibited);
  });

  test('every rule has an https terms page', () {
    for (final id in ExchangeRegionRules.exchangeIds) {
      final rule = ExchangeRegionRules.ruleFor(id)!;
      expect(Uri.parse(rule.termsUrl).scheme, 'https', reason: id);
      expect(rule.checkedOn, matches(RegExp(r'^\d{4}-\d{2}-\d{2}$')));
    }
  });

  test('every country a warning can name has a translated name', () {
    final raw = File('assets/i18n/en.json').readAsStringSync();
    final en = json.decode(raw.startsWith('﻿') ? raw.substring(1) : raw)
        as Map<String, dynamic>;
    for (final code in ExchangeRegionRules.displayCountries) {
      expect(en.containsKey('countryName$code'), isTrue, reason: code);
    }
  });
}
