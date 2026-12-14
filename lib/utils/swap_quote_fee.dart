import 'package:ibiti_guardian/services/localization_service.dart';
import 'package:ibiti_guardian/services/swap/swap_provider.dart';

/// [value] with at most 8 decimals (or the coin's own), rounded DOWN, with
/// no trailing zeros. The tiny epsilon absorbs binary noise
/// (0.0019955 - 0.00002 = 0.00197549999…). Returns '0' for zero or less.
String amountDownText(double value, int decimals) {
  final places = decimals.clamp(0, 8);
  final factor = places == 0 ? 1.0 : double.parse('1e$places');
  final down = ((value + 1e-12) * factor).floorToDouble() / factor;
  if (down <= 0) return '0';
  var text = down.toStringAsFixed(places);
  if (text.contains('.')) {
    text = text.replaceFirst(RegExp(r'0+$'), '');
    if (text.endsWith('.')) text = text.substring(0, text.length - 1);
  }
  return text;
}

/// Network fee of a real swap quote, in the network's own coin (and USD when
/// the price is known), e.g. "≈ 0.0000112 BNB (< $0.01)".
///
/// - EVM (0x): gas units × the quote's gas price.
/// - Solana (Jupiter): the base fee in lamports.
/// - Tron (SunSwap): the fee cap ("up to 50 TRX"); real energy use is only
///   known after the swap.
///
/// null when the quote carries no usable fee data — never a made-up number.
String? swapQuoteFeeText(
  QuoteResponse quote, {
  required String chainKey,
  required String nativeSymbol,
  required double nativePriceUsd,
}) {
  if (chainKey == 'tron') {
    final cap = quote.gasEstimate.toDouble() / 1e6;
    if (cap <= 0) return null;
    return LocalizationService.instance.t('swapFeeUpTo', {
      'amount': '${amountDownText(cap, 6)} $nativeSymbol',
      'default': 'up to {amount}',
    });
  }
  double fee;
  if (chainKey == 'solana') {
    fee = quote.gasEstimate.toDouble() / 1e9;
  } else {
    final price =
        BigInt.tryParse(quote.extraSummary['gasPriceWei']?.toString() ?? '');
    if (price == null || quote.gasEstimate <= BigInt.zero) return null;
    fee = (quote.gasEstimate * price).toDouble() / 1e18;
  }
  if (fee <= 0) return null;
  final shown = amountDownText(fee, 8);
  // Non-breaking spaces keep "≈ 0.0000112 BNB" and "(< $0.01)" whole when
  // a narrow row wraps the text: it may break only before the bracket.
  const nb = ' ';
  final coin = '≈$nb${shown == '0' ? '<0.00000001' : shown}$nb$nativeSymbol';
  if (nativePriceUsd <= 0) return coin;
  final usd = fee * nativePriceUsd;
  return usd < 0.01
      ? '$coin (<$nb\$0.01)'
      : '$coin (≈$nb\$${usd.toStringAsFixed(2)})';
}
