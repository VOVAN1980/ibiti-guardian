// Which countries each exchange does not serve, from the exchanges' own
// terms. Pure Dart: no Flutter, no network.
//
// Sources, all read on 2026-12-13 (re-check them when an exchange changes
// its terms; every list below is "non-exhaustive" in the exchange's words):
//
// MEXC — User Agreement, "PROHIBITED JURISDICTION", clause 1
//   https://www.mexc.com/terms  (Last Updated: 9 December, 2026)
//   North Korea, Cuba, Sudan, Iran, Mainland China, Singapore, Malaysia, the
//   United States, the United Kingdom, Hong Kong, Kazakhstan, Russia, the
//   Russian-controlled regions of Ukraine (Crimea, Donetsk, Luhansk,
//   Zaporizhzhia, Kherson, Sevastopol), Belarus, Canada, France (with
//   Guadeloupe, French Guiana, Martinique, Mayotte, Réunion, Saint-Martin,
//   Saint-Barthélemy), Netherlands; plus countries under comprehensive
//   EU/OFAC sanctions and the FATF "blacklist" (not named one by one there,
//   so not listed here).
//
// Binance (binance.com) — List of Prohibited Countries (part of the Terms)
//   https://www.binance.com/en/about-legal/list-of-prohibited-countries
//   (PDF "Updated: 5 January 2026")
//   United States, Canada, Netherlands, Cuba, North Korea, Iran, Crimea,
//   so-called Donetsk and Luhansk People's Republics.
//
// OKX (global, okx.com) — Risk and Compliance Disclosure, section 3
//   "Regulatory Landscape" (the Terms of Service, clause 2.2, point to it)
//   https://www.okx.com/help/risk-compliance-disclosure
//   (Last Updated: 14 November 2026)
//   Restricted: Afghanistan, Canada, Cuba, Hong Kong, Iran, India, Japan,
//   Malaysia, Nepal, North Korea, Syria, the Crimea, Donetsk and Luhansk
//   regions of Ukraine, all U.S. territories (Puerto Rico, American Samoa,
//   Guam, Northern Mariana Islands, U.S. Virgin Islands), Uzbekistan, and
//   "certain jurisdictions within the United States" (US residents are served
//   by the separate OKX US entity only in approved states → "limited").
//   Partly restricted: Bahamas (retail products) → "limited". Also partly
//   restricted, but only for derivatives / CeFi / P2P / fiat payments, which
//   this app does not use (it trades spot through the user's API key), so no
//   warning: Australia, Brazil, Eritrea, Russia, South Korea, United Kingdom.
//   EEA residents are served by OKX Europe (MiCA licence) — not restricted;
//   the app already routes them to eea.okx.com.
//
// Gate (gate.com) — User Agreement, clause 2.5 "Restricted Locations"
//   https://www.gate.com/legal/user-agreement  (Last updated on 22 July 2026)
//   United States, Mainland China, Singapore, Canada, France, Germany, Hong
//   Kong, Malaysia, Malta, Cuba, Iran, North Korea, Sudan, Crimea Region,
//   Spain, Luhansk, Donetsk, Netherlands, UK, Myanmar, Venezuela, Uzbekistan,
//   Austria, India, Indonesia, Japan, Argentina, Cambodia, United Arab
//   Emirates, Thailand, South Korea, Philippines, Pakistan, Vietnam, Russia,
//   Belarus "and so on".
//
// Not detectable from a country code, so never warned: regions inside a
// country (Crimea, Donetsk, Luhansk, Zaporizhzhia, Kherson, Sevastopol;
// single US states). Our reading, not the exchanges' words: US territories
// (PR, GU, VI, AS, MP, UM) count as "United States" wherever the US is
// listed — OKX names them explicitly, the others say "United States".

/// How far an exchange serves a country.
enum RegionRestriction {
  /// Served (or nothing in the exchange's terms says otherwise).
  none,

  /// Served only in part (some states, some products).
  limited,

  /// Not served: the exchange's terms list the country as prohibited.
  prohibited,
}

extension RegionRestrictionRank on RegionRestriction {
  /// Higher is stricter: prohibited > limited > none.
  int get rank => index;
}

/// One exchange's restricted countries (ISO 3166-1 alpha-2, upper case).
class ExchangeRegionRule {
  final String exchangeId;
  final String displayName;

  /// The page a user can read for the reason ("Why?").
  final String termsUrl;

  /// Date the list was read from [termsUrl] (YYYY-MM-DD).
  final String checkedOn;
  final Set<String> prohibited;
  final Set<String> limited;

  const ExchangeRegionRule({
    required this.exchangeId,
    required this.displayName,
    required this.termsUrl,
    required this.checkedOn,
    required this.prohibited,
    this.limited = const {},
  });

  RegionRestriction restrictionFor(String country) {
    if (prohibited.contains(country)) return RegionRestriction.prohibited;
    if (limited.contains(country)) return RegionRestriction.limited;
    return RegionRestriction.none;
  }
}

/// US territories with their own ISO code.
const Set<String> _usTerritories = {'PR', 'GU', 'VI', 'AS', 'MP', 'UM'};

/// The French overseas regions MEXC names together with France.
const Set<String> _mexcFrenchOverseas = {
  'GP', 'GF', 'MQ', 'YT', 'RE', 'MF', 'BL', //
};

class ExchangeRegionRules {
  ExchangeRegionRules._();

  static const String checkedOn = '2026-12-13';

  static const Map<String, ExchangeRegionRule> _rules = {
    'mexc': ExchangeRegionRule(
      exchangeId: 'mexc',
      displayName: 'MEXC',
      termsUrl: 'https://www.mexc.com/terms',
      checkedOn: checkedOn,
      prohibited: {
        'KP', 'CU', 'SD', 'IR', 'CN', 'SG', 'MY', 'US', 'GB', 'HK', 'KZ', //
        'RU', 'BY', 'CA', 'FR', 'NL',
        ..._mexcFrenchOverseas,
        ..._usTerritories,
      },
    ),
    'binance': ExchangeRegionRule(
      exchangeId: 'binance',
      displayName: 'Binance',
      termsUrl:
          'https://www.binance.com/en/about-legal/list-of-prohibited-countries',
      checkedOn: checkedOn,
      prohibited: {'US', 'CA', 'NL', 'CU', 'KP', 'IR', ..._usTerritories},
    ),
    'okx': ExchangeRegionRule(
      exchangeId: 'okx',
      displayName: 'OKX',
      termsUrl: 'https://www.okx.com/help/risk-compliance-disclosure',
      checkedOn: checkedOn,
      prohibited: {
        'AF', 'CA', 'CU', 'HK', 'IR', 'IN', 'JP', 'MY', 'NP', 'KP', 'SY', //
        'UZ',
        ..._usTerritories,
      },
      limited: {'US', 'BS'},
    ),
    'gateio': ExchangeRegionRule(
      exchangeId: 'gateio',
      displayName: 'Gate.io',
      termsUrl: 'https://www.gate.com/legal/user-agreement',
      checkedOn: checkedOn,
      prohibited: {
        'US', 'CN', 'SG', 'CA', 'FR', 'DE', 'HK', 'MY', 'MT', 'CU', 'IR', //
        'KP', 'SD', 'ES', 'NL', 'GB', 'MM', 'VE', 'UZ', 'AT', 'IN', 'ID',
        'JP', 'AR', 'KH', 'AE', 'TH', 'KR', 'PH', 'PK', 'VN', 'RU', 'BY',
        ..._usTerritories,
      },
    ),
  };

  /// Exchange ids with rules: mexc, binance, okx, gateio.
  static Iterable<String> get exchangeIds => _rules.keys;

  /// 'Gate.io' / 'gate.io' / 'GATEIO' → 'gateio'; 'MEXC' → 'mexc'.
  static String normalizeExchangeId(String id) {
    final lower = id.trim().toLowerCase();
    return (lower == 'gate.io' || lower == 'gate') ? 'gateio' : lower;
  }

  static ExchangeRegionRule? ruleFor(String exchangeId) =>
      _rules[normalizeExchangeId(exchangeId)];

  /// How [exchangeId] serves [country] (ISO alpha-2, any case). Unknown
  /// exchange or country → [RegionRestriction.none].
  static RegionRestriction restrictionFor(String exchangeId, String? country) {
    final code = normalizeCountry(country);
    final rule = ruleFor(exchangeId);
    if (code == null || rule == null) return RegionRestriction.none;
    return rule.restrictionFor(code);
  }

  /// The country whose name is shown for [code]: a territory listed only
  /// as part of its country shows that country (Puerto Rico → United States,
  /// Réunion → France).
  static String displayCountry(String code) {
    if (_usTerritories.contains(code)) return 'US';
    if (_mexcFrenchOverseas.contains(code)) return 'FR';
    return code;
  }

  /// Every country code that can appear in a warning (after
  /// [displayCountry]); each has a translated name.
  static Set<String> get displayCountries => {
        for (final r in _rules.values) ...{
          for (final c in r.prohibited) displayCountry(c),
          for (final c in r.limited) displayCountry(c),
        },
      };
}

/// A two-letter country code in upper case, or null for anything that is
/// not a real country: empty, wrong length, Cloudflare's "XX" (unknown) and
/// "T1" (Tor), and the "EU"/"AP"/"ZZ" placeholders some geo databases use.
String? normalizeCountry(String? raw) {
  if (raw == null) return null;
  final code = raw.trim().toUpperCase();
  if (!_alpha2.hasMatch(code)) return null; // also drops "T1", "A1", ...
  const notACountry = {'XX', 'ZZ', 'EU', 'AP'};
  if (notACountry.contains(code)) return null;
  return code;
}

final RegExp _alpha2 = RegExp(r'^[A-Z]{2}$');
