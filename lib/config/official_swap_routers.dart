import 'package:ibiti_guardian/services/swap/sunswap_provider.dart';
import 'package:ibiti_guardian/utils/address_key.dart';

/// The swap routers the wallet's own swap providers use (0x, Jupiter,
/// SunSwap): the swap's `to` and the spender of its approve.
///
/// They count as trusted contracts for AI swaps (AiActionGate), and the
/// threat feed never flags them: GoPlus reports the 0x AllowanceHolder as
/// "phishing / stealing" (drainers route through it too), which blocked
/// every wallet swap (2026-12-14, USDT → USDC on BSC).
const List<String> officialSwapRouters = [
  // 0x AllowanceHolder (Cancun chains: Ethereum, BSC, Polygon, Base,
  // Arbitrum, Optimism, Avalanche, …) — the swap's `to` and the spender.
  '0x0000000000001fF3684f28c67538d4D072C22734',
  // 0x AllowanceHolder (Shanghai chains).
  '0x0000000000005E88410CcDFaDe4a5EfaE4b49562',
  // 0x Exchange Proxy (v1).
  '0xDef1C0ded9bec7F1a1670819833240f027b25EfF',
  // Jupiter: the quote's router marker and the v6 aggregator program.
  'jupiter_v2',
  'JUP6LkbZbjS1jKKwapdHNy74zcZ3tLUZoi5QNyVTaV4',
  // SunSwap V2 router (Tron).
  sunswapV2Router,
];

/// True when [address] is one of [officialSwapRouters].
bool isOfficialSwapRouter(String? address) {
  final a = address?.trim() ?? '';
  if (a.isEmpty) return false;
  return officialSwapRouters.any((r) => AddressKey.same(r, a));
}

/// The swap service behind an official router, for the AI card's «Площадка»
/// row («0x» instead of 0x0000…2734). Null for any other address.
String? swapRouterName(String? address) {
  final a = address?.trim() ?? '';
  if (!isOfficialSwapRouter(a)) return null;
  if (AddressKey.same(a, sunswapV2Router)) return 'SunSwap';
  if (a.toLowerCase().startsWith('jup')) return 'Jupiter';
  return '0x';
}
