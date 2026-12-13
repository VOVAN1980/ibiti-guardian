import 'package:ibiti_guardian/config/privy_chain_registry.dart';
import 'package:ibiti_guardian/services/adapters/portfolio_adapter.dart';
import 'package:ibiti_guardian/services/market/token_registry_service.dart';
import 'package:ibiti_guardian/services/wallet/token_manager_service.dart';

/// Whether [contract] on [chainKey] is a recognised token: the wallet's core
/// tokens, the built-in token list, or a token the user imported. Anyone can
/// deploy a contract named "USDT"; only these contracts are trusted by name.
bool isKnownHistoryToken(String chainKey, String contract) {
  final c = contract.toLowerCase();
  if (PortfolioAdapter.isCoreToken(chainKey, c)) return true;
  if (TokenRegistryService.instance
          .resolveBuiltInAddress(c, chainKey)
          .address !=
      null) {
    return true;
  }
  final chainId = PrivyChainRegistry.getChain(chainKey).evmChainId;
  return TokenManagerService.instance.customTokens.any((t) =>
      (chainId == null || t.chainId == chainId) &&
      t.address.toLowerCase() == c);
}

/// Symbol and decimals of a recognised token (see [isKnownHistoryToken]),
/// or null for any other contract.
({String symbol, int decimals})? historyTokenInfo(
    String chainKey, String contract) {
  final c = contract.toLowerCase();
  final core = PortfolioAdapter.coreTokenInfo(chainKey, c);
  if (core != null) return core;
  final builtIn =
      TokenRegistryService.instance.resolveBuiltInAddress(c, chainKey);
  if (builtIn.address != null) {
    return (symbol: builtIn.symbol, decimals: builtIn.decimals);
  }
  final chainId = PrivyChainRegistry.getChain(chainKey).evmChainId;
  for (final t in TokenManagerService.instance.customTokens) {
    if ((chainId == null || t.chainId == chainId) &&
        t.address.toLowerCase() == c) {
      return (symbol: t.symbol, decimals: t.decimals);
    }
  }
  return null;
}
