import 'package:ibiti_guardian/services/localization_service.dart';

/// Short amount for a "not enough" message: 5, 2.15, 0.039869.
String fundsAmount(double v) {
  if (!v.isFinite || v <= 0) return '0';
  final digits = v >= 100
      ? 2
      : v >= 1
          ? 4
          : 8;
  var s = v.toStringAsFixed(digits);
  if (s.contains('.')) {
    s = s.replaceFirst(RegExp(r'0+$'), '').replaceFirst(RegExp(r'\.$'), '');
  }
  return s;
}

/// True when [need] is more than [have], ignoring floating-point noise.
bool exceedsBalance(double need, double have) =>
    need > have + have.abs() * 1e-9 + 1e-12;

/// Exchange name as people write it.
String exchangeLabel(String exchangeId) => switch (exchangeId.toLowerCase()) {
      'mexc' => 'MEXC',
      'binance' => 'Binance',
      'gateio' || 'gate.io' || 'gate' => 'Gate.io',
      'okx' => 'OKX',
      'bybit' => 'Bybit',
      _ => exchangeId.toUpperCase(),
    };

/// "Not enough USDT: you have 2.15, need 5." in the app language; with
/// [exchangeId], "Not enough USDT on MEXC: ...".
String insufficientFundsText(
  String symbol,
  double have,
  double need, {
  String? exchangeId,
}) {
  final l = LocalizationService.instance;
  final args = <String, dynamic>{
    'symbol': symbol.toUpperCase(),
    'have': fundsAmount(have),
    'need': fundsAmount(need),
  };
  if (exchangeId == null) {
    return l.t('insufficientFunds', {
      ...args,
      'default': 'Not enough {symbol}: you have {have}, need {need}.',
    });
  }
  return l.t('insufficientFundsOn', {
    ...args,
    'exchange': exchangeLabel(exchangeId),
    'default': 'Not enough {symbol} on {exchange}: you have {have}, need {need}.',
  });
}
