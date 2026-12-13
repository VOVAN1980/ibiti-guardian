import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:ibiti_guardian/config/privy_chain_registry.dart';

/// Amount of a network's own coin kept back when the user taps Max, so the
/// send can still pay its network fee (as MetaMask and Trust Wallet do).
///
/// EVM: a plain transfer's fee at the current gas price, tripled for safety,
/// never below a small per-network floor (L2 data fees, price spikes).
/// Tron and Solana: a fixed reserve (Tron may burn TRX for bandwidth or
/// recipient activation; Solana may add a priority fee).
class NativeSendReserve {
  NativeSendReserve._();

  static const _floor = <String, double>{
    'ethereum': 0.00005,
    'base': 0.00002,
    'arbitrum': 0.00002,
    'polygon': 0.02,
    'bsc': 0.00002,
    'tron': 1.1,
    'solana': 0.0001,
  };

  /// Swaps cost far more than a transfer: an aggregator route uses up to
  /// ~300k gas on EVM, Tron may burn tens of TRX for energy, and a Jupiter
  /// swap may open a token account (rent) and add a priority fee.
  static const _swapFloor = <String, double>{
    'ethereum': 0.0005,
    'base': 0.0001,
    'arbitrum': 0.0001,
    'polygon': 0.1,
    'bsc': 0.0002,
    'tron': 30,
    'solana': 0.01,
  };

  static const _transferGas = 21000;
  static const _swapGas = 300000;
  static const _safetyFactor = 3;

  static double floorFor(String chainKey, {bool swap = false}) =>
      (swap ? _swapFloor : _floor)[chainKey] ?? (swap ? 0.001 : 0.0001);

  /// Reserve for an EVM network from a gas price in wei.
  static double evmReserve(String chainKey, BigInt gasPriceWei,
      {bool swap = false}) {
    final units = (swap ? _swapGas : _transferGas) * _safetyFactor;
    final fee = (gasPriceWei * BigInt.from(units)).toDouble() / 1e18;
    final floor = floorFor(chainKey, swap: swap);
    return fee > floor ? fee : floor;
  }

  /// Reserve for [chainKey]; reads the gas price on EVM networks and falls
  /// back to the floor if the network does not answer. [swap] reserves for
  /// a swap instead of a plain transfer.
  static Future<double> forChain(String chainKey,
      {http.Client? client, bool swap = false}) async {
    final chain = PrivyChainRegistry.getChain(chainKey);
    final rpcUrl = chain.rpcUrl;
    if (!chain.isEvm || rpcUrl == null || rpcUrl.isEmpty) {
      return floorFor(chainKey, swap: swap);
    }
    final c = client ?? http.Client();
    try {
      final resp = await c
          .post(Uri.parse(rpcUrl),
              headers: {'Content-Type': 'application/json'},
              body: jsonEncode({
                'jsonrpc': '2.0',
                'method': 'eth_gasPrice',
                'params': <String>[],
                'id': 1,
              }))
          .timeout(const Duration(seconds: 6));
      final hex = (jsonDecode(resp.body) as Map)['result']?.toString() ?? '';
      final clean = hex.startsWith('0x') ? hex.substring(2) : hex;
      final price = BigInt.tryParse(clean, radix: 16);
      if (price == null) return floorFor(chainKey, swap: swap);
      return evmReserve(chainKey, price, swap: swap);
    } catch (_) {
      return floorFor(chainKey, swap: swap);
    } finally {
      if (client == null) c.close();
    }
  }
}
