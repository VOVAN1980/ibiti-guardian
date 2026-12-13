import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:ibiti_guardian/config/privy_chain_registry.dart';
import 'package:ibiti_guardian/models/on_chain_tx.dart';
import 'package:ibiti_guardian/utils/tron_utils.dart';
import 'package:ibiti_guardian/services/security/lookalike_address.dart';

/// Removes token transfers that the wallet never made from its history.
///
/// A token contract can log a Transfer with any "from". Scammers deploy a
/// worthless token named like USDT and log "this wallet sent 10 USDT to
/// 0x1958…1383", where the recipient looks like an address the owner really
/// pays (same start and end). The row sits next to the real transfer, and the
/// owner may copy the planted address next time ("address poisoning").
///
/// A token row stays when one of these holds:
/// - the wallet itself signed the transaction;
/// - the token is a recognised one and some amount really moved: a real
///   token only moves the owner's balance when the owner or a spender they
///   approved calls it, and a spender emptying the wallet must stay visible.
/// Everything else — an unknown token's "send" signed by someone else, and
/// any zero-amount token row the wallet did not sign — is dropped, whatever
/// the spam-filter setting says. A contract call or an approval stays only
/// when the wallet signed it (or the signer is not known). Native-coin rows
/// are untouched: sources list native sends only for transactions the wallet
/// signed.
class ForgedTransferGuard {
  const ForgedTransferGuard._();

  static Future<List<OnChainTx>> clean(
    List<OnChainTx> txs, {
    required String wallet,
    required bool Function(String contract) isKnownToken,
    required Future<String?> Function(String hash) signerOf,
  }) async {
    final me = wallet.toLowerCase();
    // Address poisoning, any amount: something "received" from an address
    // made to look like one the owner really deals with (same start and
    // end, another middle). The real ones: the address book, trusted and
    // own addresses, and everyone the wallet itself sent to on this page.
    final known = <KnownAddress>[
      KnownAddress(wallet, own: true),
      for (final t in txs)
        if (t.type == OnChainTxType.send &&
            (t.signer ?? t.from).toLowerCase() == me &&
            t.to.isNotEmpty)
          KnownAddress(t.to),
    ];
    try {
      known.addAll(LookalikeAddress.knownSource());
    } catch (_) {}
    bool poisoned(OnChainTx t) =>
        t.type == OnChainTxType.receive &&
        t.from.isNotEmpty &&
        LookalikeAddress.find(t.from, known) != null;

    // A poisoned wallet gets dozens of planted rows per page: ask the public
    // node a few at a time instead of all at once.
    final checks = <bool>[];
    for (var start = 0; start < txs.length; start += _batch) {
      final end = start + _batch < txs.length ? start + _batch : txs.length;
      checks.addAll(await Future.wait(txs
          .sublist(start, end)
          .map((tx) => _isReal(tx, me, isKnownToken, signerOf))));
    }
    return [
      for (var i = 0; i < txs.length; i++)
        if (checks[i] && !poisoned(txs[i])) txs[i],
    ];
  }

  static const _batch = 6;

  /// Below this, a received amount of the network's coin is dust.
  static const double nativeDust = 0.00001;

  static Future<bool> _isReal(
    OnChainTx tx,
    String me,
    bool Function(String contract) isKnownToken,
    Future<String?> Function(String hash) signerOf,
  ) async {
    // A contract call or an approval belongs to the wallet only if the
    // wallet signed it. Poisoners call the real USDT contract with a
    // zero-amount transfer "from" the victim; the source then lists the
    // stranger's call as a plain "Transaction" with the wallet in its logs.
    if (tx.type == OnChainTxType.other || tx.type == OnChainTxType.approval) {
      final signer = tx.signer?.toLowerCase();
      return signer == null || signer.isEmpty || signer == me;
    }

    final contract = (tx.contractAddress ?? '').toLowerCase();

    // Dust of the network's coin from a stranger: a look-alike address
    // planting itself in the history (0.0000001 BNB showed as "0.0000").
    if (contract.isEmpty &&
        tx.type == OnChainTxType.receive &&
        tx.value < nativeDust &&
        tx.signer?.toLowerCase() != me) {
      return false;
    }

    final movesToken = contract.isNotEmpty &&
        (tx.type == OnChainTxType.send || tx.type == OnChainTxType.receive);
    if (!movesToken) return true;

    final known = isKnownToken(contract);
    final realAmount = tx.value > 0;
    if (tx.type == OnChainTxType.receive) {
      // An unknown token dropped on the wallet is an airdrop ad or bait
      // (CATMARIO, ANT ... from contracts ending in 7777): not shown, as in
      // MetaMask. Known and imported tokens show any real amount.
      if (!known) return tx.signer?.toLowerCase() == me;
      return realAmount || tx.signer?.toLowerCase() == me;
    }
    if (known && realAmount) return true;

    var signer = tx.signer?.toLowerCase();
    if (signer == null || signer.isEmpty) {
      try {
        signer = (await signerOf(tx.hash))?.toLowerCase();
      } catch (_) {
        signer = null;
      }
    }
    // Unconfirmed means not shown: a hidden real row of an unknown token
    // returns on refresh; a shown planted address can cost the owner money.
    return signer == me;
  }
}

/// Reads who signed a transaction (`eth_getTransactionByHash` → `from`) from
/// the network's public RPC. Answers are cached: a signer never changes.
class TxSignerLookup {
  TxSignerLookup._();

  /// Replaceable in tests.
  static http.Client Function() createClient = http.Client.new;

  static final _cache = <String, String>{};
  static const _maxCached = 500;

  static Future<String?> signerOf(String chainKey, String hash) async {
    final key = '$chainKey:${hash.toLowerCase()}';
    final cached = _cache[key];
    if (cached != null) return cached;
    if (chainKey == 'tron') return _tronSigner(key, hash);
    final url = PrivyChainRegistry.getChain(chainKey).rpcUrl;
    if (url == null || url.isEmpty) return null;
    final client = createClient();
    try {
      final response = await client
          .post(
            Uri.parse(url),
            headers: const {'Content-Type': 'application/json'},
            body: jsonEncode({
              'jsonrpc': '2.0',
              'id': 1,
              'method': 'eth_getTransactionByHash',
              'params': [hash],
            }),
          )
          .timeout(const Duration(seconds: 8));
      if (response.statusCode != 200) return null;
      final body = jsonDecode(response.body);
      final result = body is Map ? body['result'] : null;
      final from = result is Map ? result['from']?.toString() : null;
      if (from == null || from.isEmpty) return null;
      if (_cache.length >= _maxCached) _cache.clear();
      return _cache[key] = from.toLowerCase();
    } catch (_) {
      return null;
    } finally {
      client.close();
    }
  }

  /// Tron: the owner of the transaction's contract call, from TronGrid.
  static Future<String?> _tronSigner(String key, String id) async {
    final client = createClient();
    try {
      final response = await client
          .post(
            Uri.parse('https://api.trongrid.io/wallet/gettransactionbyid'),
            headers: const {'Content-Type': 'application/json'},
            body: jsonEncode({'value': id}),
          )
          .timeout(const Duration(seconds: 8));
      if (response.statusCode != 200) return null;
      final body = jsonDecode(response.body);
      final raw = body is Map ? body['raw_data'] : null;
      final contracts = raw is Map ? raw['contract'] : null;
      final first =
          contracts is List && contracts.isNotEmpty ? contracts.first : null;
      final parameter = first is Map ? first['parameter'] : null;
      final value = parameter is Map ? parameter['value'] : null;
      final owner = value is Map ? value['owner_address']?.toString() : null;
      if (owner == null || owner.length != 42 || !owner.startsWith('41')) {
        return null;
      }
      final address = TronUtils.evmAddressToTron('0x${owner.substring(2)}');
      if (_cache.length >= _maxCached) _cache.clear();
      return _cache[key] = address.toLowerCase();
    } catch (_) {
      return null;
    } finally {
      client.close();
    }
  }

  static void clearCacheForTest() => _cache.clear();
}
