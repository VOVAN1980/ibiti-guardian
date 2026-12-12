import 'dart:convert';
import 'package:flutter/services.dart';
import 'package:ibiti_guardian/utils/guardian_logger.dart';

/// Reads the Etherscan API V2 key from the bundled `secrets/etherscan.json`
/// (`{"ETHERSCAN_API_KEY": "..."}`). A missing file or an empty key simply
/// means "not configured": history then uses the next source.
class EtherscanConfigService {
  static final EtherscanConfigService instance = EtherscanConfigService._();
  EtherscanConfigService._();
  static const _log = GuardianLogger('EtherscanConfig');

  String _apiKey = '';
  Future<void>? _loading;

  String get apiKey => _apiKey;
  bool get isConfigured => _apiKey.isNotEmpty;

  /// Loads the key once; concurrent callers wait for the same load.
  Future<void> ensureLoaded() => _loading ??= _load();

  Future<void> _load() async {
    try {
      final str = await rootBundle.loadString('secrets/etherscan.json');
      final map = jsonDecode(str) as Map<String, dynamic>;
      _apiKey = (map['ETHERSCAN_API_KEY'] ?? '').toString().trim();
    } catch (e) {
      _log.d('secrets/etherscan.json not loaded (${e.runtimeType})');
    }
  }

  /// Test hook: pretend the key was loaded.
  void setKeyForTest(String key) {
    _apiKey = key;
    _loading = Future<void>.value();
  }
}
