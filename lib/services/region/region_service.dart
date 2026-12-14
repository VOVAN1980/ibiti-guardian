import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'package:ibiti_guardian/services/region/exchange_region_rules.dart';
import 'package:ibiti_guardian/services/region/region_signals.dart';
import 'package:ibiti_guardian/utils/guardian_logger.dart';

const _log = GuardianLogger('Region');

/// The "loc=XX" line of a Cloudflare trace (`/cdn-cgi/trace`), or null.
String? parseCloudflareTrace(String body) {
  for (final line in body.split('\n')) {
    final eq = line.indexOf('=');
    if (eq <= 0) continue;
    if (line.substring(0, eq).trim() == 'loc') {
      return normalizeCountry(line.substring(eq + 1));
    }
  }
  return null;
}

/// Phone network and SIM country, lower or upper case, '' when unknown.
typedef TelephonyCountryReader = Future<({String? network, String? sim})>
    Function();

/// Finds the user's country for the exchange warnings — see
/// region_signals.dart for how the signals are combined. Free, no key, no
/// own server: Cloudflare's public trace for the internet address, Android
/// TelephonyManager for the mobile network and SIM (no permission needed),
/// the device locale as a weak hint.
///
/// Never blocks and never throws: until something is known, or when every
/// lookup fails, [verdictFor] says "no warning".
class RegionService extends ChangeNotifier {
  RegionService({
    http.Client? client,
    TelephonyCountryReader? telephony,
    String? Function()? localeCountry,
    DateTime Function()? now,
    this.ipTimeout = const Duration(seconds: 4),
  })  : _client = client,
        _telephony = telephony ?? _readTelephony,
        _localeCountry = localeCountry ?? _deviceLocaleCountry,
        _now = now ?? DateTime.now;

  static final RegionService instance = RegionService();

  /// Public, free, no key. The second is the same service by IP address, in
  /// case the name is blocked.
  static const List<String> traceUrls = [
    'https://www.cloudflare.com/cdn-cgi/trace',
    'https://1.1.1.1/cdn-cgi/trace',
  ];

  /// A cached internet-address country is used without asking again for
  /// this long...
  static const Duration ipFresh = Duration(hours: 3);

  /// ...and, when asking fails, still trusted for this long.
  static const Duration ipMaxAge = Duration(hours: 24);

  /// Screens ask again (phone network, SIM; the address only when stale) at
  /// most this often.
  static const Duration recheckAfter = Duration(minutes: 10);

  static const _kIpCountry = 'region_ip_country';
  static const _kIpCountryAt = 'region_ip_country_at';
  static const _channel = MethodChannel('ibiti/region');

  final http.Client? _client;
  final TelephonyCountryReader _telephony;
  final String? Function() _localeCountry;
  final DateTime Function() _now;
  final Duration ipTimeout;

  RegionSignals _signals = RegionSignals.empty;
  DateTime? _checkedAt;
  Future<void>? _inFlight;

  RegionSignals get signals => _signals;

  RegionVerdict verdictFor(String exchangeId) =>
      resolveRegionVerdict(exchangeId, _signals);

  /// The exchanges among [exchangeIds] that need a warning, in that order.
  List<RegionVerdict> warningsFor(Iterable<String> exchangeIds) => [
        for (final id in exchangeIds)
          if (verdictFor(id).shouldWarn) verdictFor(id),
      ];

  /// Reads the signals in the background (again after [recheckAfter], or
  /// at once with [force]). Safe to call from every build of a screen.
  Future<void> ensureLoaded({bool force = false}) {
    final running = _inFlight;
    if (running != null) return running;
    final at = _checkedAt;
    if (!force && at != null && _now().difference(at) < recheckAfter) {
      return Future.value();
    }
    final job = _load().whenComplete(() => _inFlight = null);
    _inFlight = job;
    return job;
  }

  Future<void> _load() async {
    final results = await Future.wait<Object?>([
      _safeTelephony(),
      _ipCountry(),
    ]);
    final phone = results[0] as ({String? network, String? sim})?;
    String? locale;
    try {
      locale = _localeCountry();
    } catch (_) {}
    final next = RegionSignals(
      ipCountry: results[1] as String?,
      networkCountry: phone?.network,
      simCountry: phone?.sim,
      localeCountry: locale,
    );
    _checkedAt = _now();
    if (next != _signals) {
      _signals = next;
      _log.i('$next');
      notifyListeners();
    }
  }

  Future<({String? network, String? sim})?> _safeTelephony() async {
    try {
      return await _telephony().timeout(const Duration(seconds: 2));
    } catch (e) {
      _log.d('telephony country unavailable: $e');
      return null;
    }
  }

  /// Internet-address country: cache when fresh, else Cloudflare, else a
  /// cache up to [ipMaxAge] old, else null.
  Future<String?> _ipCountry() async {
    SharedPreferences? prefs;
    String? cached;
    DateTime? cachedAt;
    try {
      prefs = await SharedPreferences.getInstance();
      cached = normalizeCountry(prefs.getString(_kIpCountry));
      final ms = prefs.getInt(_kIpCountryAt);
      if (ms != null) cachedAt = DateTime.fromMillisecondsSinceEpoch(ms);
    } catch (_) {}

    final now = _now();
    final age = cachedAt == null ? null : now.difference(cachedAt);
    if (cached != null && age != null && !age.isNegative && age < ipFresh) {
      return cached;
    }

    final fetched = await _fetchTraceCountry();
    if (fetched != null) {
      try {
        await prefs?.setString(_kIpCountry, fetched);
        await prefs?.setInt(_kIpCountryAt, now.millisecondsSinceEpoch);
      } catch (_) {}
      return fetched;
    }
    if (cached != null && age != null && !age.isNegative && age < ipMaxAge) {
      return cached;
    }
    return null;
  }

  Future<String?> _fetchTraceCountry() async {
    for (final url in traceUrls) {
      try {
        final uri = Uri.parse(url);
        final client = _client;
        final res = await (client != null ? client.get(uri) : http.get(uri))
            .timeout(ipTimeout);
        if (res.statusCode != 200) continue;
        final code = parseCloudflareTrace(res.body);
        if (code != null) return code;
      } catch (e) {
        _log.d('trace $url failed: $e');
      }
    }
    return null;
  }

  static Future<({String? network, String? sim})> _readTelephony() async {
    if (kIsWeb || !Platform.isAndroid) return (network: null, sim: null);
    final map =
        await _channel.invokeMapMethod<String, dynamic>('telephonyCountry');
    return (
      network: map?['network'] as String?,
      sim: map?['sim'] as String?,
    );
  }

  static String? _deviceLocaleCountry() =>
      PlatformDispatcher.instance.locale.countryCode;

  /// Test hook: sets the signals as if they had just been read.
  @visibleForTesting
  void debugSetSignals(RegionSignals signals) {
    _signals = signals;
    _checkedAt = _now();
    notifyListeners();
  }

  /// Test hook: forgets everything read so far.
  @visibleForTesting
  void debugReset() {
    _signals = RegionSignals.empty;
    _checkedAt = null;
    _inFlight = null;
  }
}
