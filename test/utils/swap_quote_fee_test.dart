import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:ibiti_guardian/services/swap/swap_provider.dart';
import 'package:ibiti_guardian/utils/swap_quote_fee.dart';

QuoteResponse _quote(BigInt gas, {Map<String, dynamic> extra = const {}}) =>
    QuoteResponse(
      expectedOutputAmount: BigInt.one,
      minOutputAmount: BigInt.one,
      routerAddress: '0x0',
      allowanceTarget: '0x0',
      calldata: Uint8List(0),
      nativeValue: BigInt.zero,
      priceImpactPct: 0,
      gasEstimate: gas,
      approvalNeeded: false,
      providerName: 'test',
      quoteTimestamp: DateTime.now().toUtc(),
      routeSummary: '',
      extraSummary: extra,
    );

void main() {
  group('amountDownText', () {
    test('rounds down and trims zeros', () {
      expect(amountDownText(0.0019955 - 0.00002, 18), '0.0019755');
      expect(amountDownText(1.15799, 6), '1.15799');
      expect(amountDownText(1.0, 18), '1');
      expect(amountDownText(0, 18), '0');
      expect(amountDownText(-1, 18), '0');
    });

    test('never rounds up past the balance', () {
      expect(amountDownText(0.123456789, 18), '0.12345678');
    });
  });

  group('swapQuoteFeeText', () {
    test('EVM: gas units × quote gas price, in coin and USD', () {
      // 112000 gas × 0.1 gwei = 0.0000112 BNB; × $600 = $0.00672.
      final text = swapQuoteFeeText(
        _quote(BigInt.from(112000), extra: {'gasPriceWei': '100000000'}),
        chainKey: 'bsc',
        nativeSymbol: 'BNB',
        nativePriceUsd: 600,
      );
      // Non-breaking spaces: a narrow row may wrap only before "(".
      expect(text, '≈ 0.0000112 BNB (< \$0.01)');
    });

    test('EVM without a gas price shows nothing, not a guess', () {
      expect(
          swapQuoteFeeText(_quote(BigInt.from(112000)),
              chainKey: 'ethereum', nativeSymbol: 'ETH', nativePriceUsd: 3000),
          isNull);
    });

    test('USD part shown when it is a cent or more', () {
      // 200000 gas × 2 gwei = 0.0004 ETH; × $3000 = $1.20.
      expect(
          swapQuoteFeeText(
              _quote(BigInt.from(200000), extra: {'gasPriceWei': '2000000000'}),
              chainKey: 'ethereum',
              nativeSymbol: 'ETH',
              nativePriceUsd: 3000),
          '≈ 0.0004 ETH (≈ \$1.20)');
    });

    test('Solana: lamports', () {
      expect(
          swapQuoteFeeText(_quote(BigInt.from(5000)),
              chainKey: 'solana', nativeSymbol: 'SOL', nativePriceUsd: 0),
          '≈ 0.000005 SOL');
    });

    test('Tron: the fee cap, labelled as a cap', () {
      final text = swapQuoteFeeText(_quote(BigInt.from(50000000)),
          chainKey: 'tron', nativeSymbol: 'TRX', nativePriceUsd: 0.27);
      expect(text, 'up to 50 TRX');
    });
  });
}
