import 'package:ibiti_guardian/models/wallet_asset.dart';
import 'package:ibiti_guardian/services/adapters/vault_portfolio_listener.dart';
import 'package:ibiti_guardian/services/assistant/holdings.dart';
import 'package:ibiti_guardian/services/wallet/wallet_price_enricher.dart';
import 'package:ibiti_guardian/utils/guardian_logger.dart';

/// Where the assistant reads what the wallet holds: the unified portfolio
/// (every EVM network, Solana and Tron), with the active network taken from
/// its own summary (what the «Счёт» tab shows). A
/// stale unified portfolio is used at once and refreshed in the background;
/// only a missing one is waited for.
class HoldingsSource {
  HoldingsSource._();

  static const _log = GuardianLogger('Holdings');
  static const maxAge = Duration(minutes: 3);

  /// Tests set the holdings here; null = the live portfolio.
  static List<TokenHolding>? holdingsForTest;

  /// Networks that did not load on the last [load] (display names): an
  /// answer must not say a coin is missing there.
  static List<String> missingNetworks = const [];

  static Future<List<TokenHolding>?> load({
    Duration wait = const Duration(seconds: 6),
  }) async {
    final forTest = holdingsForTest;
    if (forTest != null) {
      missingNetworks = const [];
      return forTest;
    }
    final listener = VaultPortfolioListener.instance;
    var unified = listener.unifiedSummary;
    if (unified == null) {
      try {
        await listener.refreshUnified().timeout(wait);
      } catch (e) {
        _log.w('unified portfolio refresh failed', e);
      }
      unified = listener.unifiedSummary;
    } else if (DateTime.now().difference(unified.fetchedAt) > maxAge) {
      listener.refreshUnified().catchError((Object e) {
        _log.w('unified portfolio refresh failed', e);
      });
    }

    final active = listener.summary;
    if (unified == null && active == null) return null;

    final assets = <WalletAsset>[...?unified?.allAssets];
    final failed = <String>{...?unified?.failedChains.keys};
    if (active != null && active.chainKey.isNotEmpty) {
      // The active network as the «Счёт» tab shows it: its own summary is
      // refreshed most often, so it replaces that network's unified entry.
      final chain = active.chainKey;
      assets.removeWhere((a) => a.chainKey == chain);
      assets.addAll(active.allAssets);
      failed.remove(chain);
    }
    missingNetworks = failed.map(Holdings.networkName).toList();
    // Assets of other networks can arrive without a price (seen on the phone
    // 2026-12-10: TRX counted at \$0 while BNB Chain was active). Only coins
    // the wallet holds and that have no price are looked up; usually none,
    // so a balance question makes no network call.
    final priced = [...assets];
    final unpriced = [
      for (var i = 0; i < assets.length; i++)
        if (assets[i].balance > 0 && assets[i].priceUsd <= 0) i,
    ];
    if (unpriced.isNotEmpty) {
      try {
        final got = await WalletPriceEnricher.instance
            .enrich([for (final i in unpriced) assets[i]]).timeout(
                const Duration(seconds: 5));
        if (got.length == unpriced.length) {
          for (var k = 0; k < unpriced.length; k++) {
            priced[unpriced[k]] = got[k];
          }
        }
      } catch (e) {
        _log.w('price enrichment failed', e);
      }
    }
    return Holdings.fromAssets(priced);
  }
}
