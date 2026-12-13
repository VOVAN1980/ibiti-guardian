import 'package:flutter_test/flutter_test.dart';
import 'package:ibiti_guardian/models/on_chain_tx.dart';
import 'package:ibiti_guardian/services/history/tx_history_merge.dart';

OnChainTx _tx(String hash, OnChainTxType type, {double value = 0}) => OnChainTx(
      hash: hash,
      type: type,
      from: '0x1010101010101010101010101010101010101010',
      to: '0x55d398326f99059ff775485246999027b3197955',
      value: value,
      tokenSymbol: type == OnChainTxType.other ? 'BNB' : 'USDT',
      contractAddress: type == OnChainTxType.other
          ? null
          : '0x55d398326f99059ff775485246999027b3197955',
      blockTimestamp: DateTime.utc(2026, 6, 18),
      isSuccess: true,
      chainKey: 'bsc',
    );

void main() {
  test('a bare contract call never hides the detailed transfer row', () {
    final sent = _tx('0xabc', OnChainTxType.send, value: 2);
    final bare = _tx('0xABC', OnChainTxType.other);
    for (final rows in [
      mergeHistoryPages([sent], [bare]),
      mergeHistoryPages([bare], [sent]),
      mergeHistoryPages(const [], [sent, bare]),
      mergeHistoryPages(const [], [bare, sent]),
    ]) {
      expect(rows, hasLength(1));
      expect(rows.single.type, OnChainTxType.send);
      expect(rows.single.value, 2);
    }
  });

  test('a later detailed row still replaces an earlier one', () {
    final first = _tx('0xdef', OnChainTxType.send, value: 1);
    final enriched = _tx('0xdef', OnChainTxType.send, value: 1.5);
    expect(mergeHistoryPages([first], [enriched]).single.value, 1.5);
  });
}
