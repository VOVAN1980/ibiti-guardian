import 'package:ibiti_guardian/models/on_chain_tx.dart';

/// New pages can add transfer details to a transaction loaded earlier. Keep the
/// complete updated row, one per hash, in chronological order across streams.
List<OnChainTx> mergeHistoryPages(
  List<OnChainTx> existing,
  List<OnChainTx> incoming,
) {
  final byHash = <String, OnChainTx>{};
  for (final tx in [...existing, ...incoming]) {
    final key = tx.hash.toLowerCase();
    final previous = byHash[key];
    // The source lists a token transfer twice: as the detailed row
    // ("Sent 1.1 USDT to 0x1958…") and as the bare contract call. The bare
    // call must never replace the detailed row, on any page order.
    if (previous != null &&
        tx.type == OnChainTxType.other &&
        previous.type != OnChainTxType.other) {
      continue;
    }
    byHash[key] = tx;
  }
  return byHash.values.toList()
    ..sort((a, b) {
      final timeOrder = b.blockTimestamp.compareTo(a.blockTimestamp);
      return timeOrder != 0 ? timeOrder : a.hash.compareTo(b.hash);
    });
}
