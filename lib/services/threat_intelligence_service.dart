import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;

import 'package:http/http.dart' as http;
import 'package:ibiti_guardian/config/official_swap_routers.dart';
import 'package:ibiti_guardian/utils/guardian_logger.dart';

enum ThreatCategory {
  drainer,
  scamRouter,
  maliciousPermitSpender,
  fakeBridge,
  phishingContract,
}

class ThreatRecord {
  final int chainId;
  final String address;
  final String label;
  final ThreatCategory category;
  final String reasonKey;
  final int baseRiskWeight;

  const ThreatRecord({
    required this.chainId,
    required this.address,
    required this.label,
    required this.category,
    required this.reasonKey,
    required this.baseRiskWeight,
  });
}

/// Known malicious addresses, checked by ThreatFeedBlocklistValidator (sends,
/// swaps, approvals), the dApp wallet and the approval scan (RiskEngine).
///
/// Source: the GoPlus Security address check (free, no key), which merges
/// reports from SlowMist, BlockSec and others — the same kind of feed other
/// wallets use (MetaMask: Blockaid, SafePal/TokenPocket: GoPlus). Supported:
/// the EVM networks (by chain id) and Tron. Solana is not covered by GoPlus.
///
/// [check] asks the feed (answers are kept for a day); [lookup] is the
/// instant, offline view of what was already learned, for code that cannot
/// wait. If the feed does not answer, nothing is flagged: a feed outage never
/// blocks the wallet, the other Guardian checks still run. The wallet's own
/// swap routers ([officialSwapRouters]) are never flagged.
class ThreatIntelligenceService {
  static final ThreatIntelligenceService instance =
      ThreatIntelligenceService._internal();
  ThreatIntelligenceService._internal();

  static const _log = GuardianLogger('ThreatIntel');
  static const _endpoint = 'https://api.gopluslabs.io/api/v1/address_security';
  static const _cacheFor = Duration(hours: 24);
  static const _timeout = Duration(seconds: 5);

  /// GoPlus flags that mean "do not send here". `mixer` and gas/interface
  /// quirks are left out: they are not scams by themselves.
  static const _dangerFlags = <String, ThreatCategory>{
    'stealing_attack': ThreatCategory.drainer,
    'phishing_activities': ThreatCategory.phishingContract,
    'blacklist_doubt': ThreatCategory.phishingContract,
    'cybercrime': ThreatCategory.drainer,
    'money_laundering': ThreatCategory.scamRouter,
    'financial_crime': ThreatCategory.scamRouter,
    'sanctioned': ThreatCategory.scamRouter,
    'darkweb_transactions': ThreatCategory.scamRouter,
    'blackmail_activities': ThreatCategory.drainer,
    'honeypot_related_address': ThreatCategory.scamRouter,
    'malicious_mining_activities': ThreatCategory.drainer,
    'fake_kyc': ThreatCategory.phishingContract,
  };

  /// Answers by "chain|address": a record, or null for a clean address.
  final Map<String, ({ThreatRecord? record, DateTime at})> _cache = {};

  http.Client Function() _createClient = http.Client.new;

  /// Unit tests never reach the real feed unless they hand in a client.
  bool _networkAllowed = !Platform.environment.containsKey('FLUTTER_TEST');

  /// Test hook: answer through [client] (e.g. a MockClient).
  void debugUseClient(http.Client Function() client) {
    _createClient = client;
    _networkAllowed = true;
  }

  /// Network name GoPlus expects, or null when it cannot check this network.
  static String? feedChain(int chainId, String? chainKey) {
    if (chainKey == 'tron') return 'tron';
    if (chainKey == 'solana') return null;
    return chainId > 0 ? '$chainId' : null;
  }

  static String _key(String chain, String address) =>
      '$chain|${chain == 'tron' ? address : address.toLowerCase()}';

  /// Instant answer from what is already known (no network).
  ThreatRecord? lookup(int chainId, String address, {String? chainKey}) {
    if (address.isEmpty || isOfficialSwapRouter(address)) return null;
    final chain = feedChain(chainId, chainKey);
    if (chain != null) {
      final hit = _cache[_key(chain, address)];
      if (hit != null) return hit.record;
    }
    // Callers that do not pass chainKey: any cached EVM answer for the id.
    final hit = _cache[_key('$chainId', address)];
    return hit?.record;
  }

  /// Asks the feed about [address] (cached for a day). null = not flagged,
  /// unsupported network, or the feed did not answer.
  Future<ThreatRecord?> check({
    required int chainId,
    required String address,
    String? chainKey,
  }) async {
    final chain = feedChain(chainId, chainKey);
    if (chain == null || address.trim().isEmpty || !_networkAllowed) {
      return null;
    }
    // The wallet's own swap routers: the feed reports the 0x AllowanceHolder
    // as phishing (drainers route through it too), which blocked every swap.
    if (isOfficialSwapRouter(address)) return null;
    final key = _key(chain, address.trim());
    final cached = _cache[key];
    if (cached != null && DateTime.now().difference(cached.at) < _cacheFor) {
      return cached.record;
    }
    final client = _createClient();
    try {
      final uri = Uri.parse(
          '$_endpoint/${Uri.encodeComponent(address.trim())}?chain_id=$chain');
      final resp = await client.get(uri).timeout(_timeout);
      if (resp.statusCode != 200) return null;
      final body = jsonDecode(resp.body);
      if (body is! Map || body['code'] != 1 || body['result'] is! Map) {
        return null;
      }
      final result = body['result'] as Map;
      ThreatRecord? record;
      for (final flag in _dangerFlags.entries) {
        if (result[flag.key]?.toString() == '1') {
          final source = result['data_source']?.toString() ?? '';
          record = ThreatRecord(
            chainId: chainId,
            address: address.trim(),
            label: source.isEmpty ? flag.key : '${flag.key} ($source)',
            category: flag.value,
            reasonKey: flag.key,
            baseRiskWeight: 100,
          );
          break;
        }
      }
      final created = int.tryParse(
              result['number_of_malicious_contracts_created']?.toString() ??
                  '') ??
          0;
      if (record == null && created > 0) {
        record = ThreatRecord(
          chainId: chainId,
          address: address.trim(),
          label: 'creator of $created malicious contracts',
          category: ThreatCategory.drainer,
          reasonKey: 'number_of_malicious_contracts_created',
          baseRiskWeight: 100,
        );
      }
      _cache[key] = (record: record, at: DateTime.now());
      if (record != null) _log.w('Flagged ${record.reasonKey} on $chain');
      return record;
    } catch (_) {
      return null; // feed outage: never blocks, never caches a guess
    } finally {
      client.close();
    }
  }

  /// Checks several addresses (e.g. approval spenders), a few at a time, so
  /// [lookup] knows them afterwards. At most [limit] addresses per call.
  Future<void> prefetch({
    required int chainId,
    required Iterable<String> addresses,
    String? chainKey,
    int limit = 40,
  }) async {
    final list = addresses.toSet().take(limit).toList();
    for (var i = 0; i < list.length; i += 5) {
      await Future.wait(list.skip(i).take(5).map((a) =>
          check(chainId: chainId, address: a, chainKey: chainKey)));
    }
  }

  /// Test hook: forget every cached answer.
  void debugReset() => _cache.clear();
}
