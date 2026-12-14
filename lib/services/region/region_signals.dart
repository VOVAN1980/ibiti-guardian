// Where the user really is, from several signals, and what that means for
// one exchange. Pure Dart: the signals are gathered by RegionService.
//
// Strong signals (any one of them is enough for a warning):
//   - network: the mobile network the phone is registered on right now
//     (Android networkCountryIso) — the physical country, a VPN can't hide it;
//   - ip: the internet address country (Cloudflare trace) — a VPN changes it;
//   - sim: the SIM card's home country (Android simCountryIso).
// Weak hint (never a warning on its own): the device locale's region.
//
// The strictest strong signal wins: a VPN that shows Germany while the SIM
// or the mobile network says Russia still gets the Russia warning. No signal
// (offline, Wi-Fi tablet, every lookup failed) means no warning.

import 'package:ibiti_guardian/services/region/exchange_region_rules.dart';

/// Where a country reading came from.
enum RegionSource { network, ip, sim }

/// The country readings of one moment. Codes are normalised ISO alpha-2
/// (upper case) or null.
class RegionSignals {
  final String? ipCountry;
  final String? networkCountry;
  final String? simCountry;

  /// Device locale region: a weak hint, never a reason to warn by itself.
  final String? localeCountry;

  RegionSignals({
    String? ipCountry,
    String? networkCountry,
    String? simCountry,
    String? localeCountry,
  })  : ipCountry = normalizeCountry(ipCountry),
        networkCountry = normalizeCountry(networkCountry),
        simCountry = normalizeCountry(simCountry),
        localeCountry = normalizeCountry(localeCountry);

  static final RegionSignals empty = RegionSignals();

  /// Strong readings in the order used to break ties: network, ip, sim.
  Map<RegionSource, String> get strong => {
        if (networkCountry != null) RegionSource.network: networkCountry!,
        if (ipCountry != null) RegionSource.ip: ipCountry!,
        if (simCountry != null) RegionSource.sim: simCountry!,
      };

  bool get hasStrongSignal => strong.isNotEmpty;

  /// The internet address says one country, the phone's own network or SIM
  /// another: usually a VPN (or roaming). The stricter one is used anyway.
  bool get ipDisagreesWithPhone {
    final phone = networkCountry ?? simCountry;
    return ipCountry != null && phone != null && ipCountry != phone;
  }

  @override
  bool operator ==(Object other) =>
      other is RegionSignals &&
      other.ipCountry == ipCountry &&
      other.networkCountry == networkCountry &&
      other.simCountry == simCountry &&
      other.localeCountry == localeCountry;

  @override
  int get hashCode =>
      Object.hash(ipCountry, networkCountry, simCountry, localeCountry);

  @override
  String toString() => 'RegionSignals(ip: $ipCountry, network: '
      '$networkCountry, sim: $simCountry, locale: $localeCountry)';
}

/// What to tell the user about one exchange.
class RegionVerdict {
  final String exchangeId;
  final RegionRestriction restriction;

  /// Country to name in the warning (a territory shows as its country:
  /// Puerto Rico → US). Null when there is nothing to warn about.
  final String? country;

  /// The signal that decided it.
  final RegionSource? source;

  const RegionVerdict({
    required this.exchangeId,
    required this.restriction,
    this.country,
    this.source,
  });

  const RegionVerdict.none(this.exchangeId)
      : restriction = RegionRestriction.none,
        country = null,
        source = null;

  bool get shouldWarn => restriction != RegionRestriction.none;

  @override
  String toString() =>
      'RegionVerdict($exchangeId, $restriction, $country via $source)';
}

/// The strictest answer any strong signal gives for [exchangeId].
///
/// Ties (two signals, same strictness, different countries) go to the one
/// the device locale agrees with, otherwise network → ip → sim.
RegionVerdict resolveRegionVerdict(String exchangeId, RegionSignals signals) {
  final id = ExchangeRegionRules.normalizeExchangeId(exchangeId);
  RegionRestriction best = RegionRestriction.none;
  String? bestCountry;
  RegionSource? bestSource;
  var bestMatchesLocale = false;

  for (final entry in signals.strong.entries) {
    final r = ExchangeRegionRules.restrictionFor(id, entry.value);
    if (r == RegionRestriction.none) continue;
    final matchesLocale = entry.value == signals.localeCountry;
    final stricter = r.rank > best.rank;
    final sameButLocale =
        r.rank == best.rank && matchesLocale && !bestMatchesLocale;
    if (stricter || sameButLocale) {
      best = r;
      bestCountry = entry.value;
      bestSource = entry.key;
      bestMatchesLocale = matchesLocale;
    }
  }

  if (best == RegionRestriction.none) return RegionVerdict.none(id);
  return RegionVerdict(
    exchangeId: id,
    restriction: best,
    country: ExchangeRegionRules.displayCountry(bestCountry!),
    source: bestSource,
  );
}
