import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:intl/intl.dart' show DateFormat, NumberFormat;
import 'package:ibiti_guardian/models/candle.dart';
import 'package:ibiti_guardian/models/wallet_asset.dart';
import 'package:ibiti_guardian/services/exchanges/exchange_chart_service.dart';
import 'package:ibiti_guardian/services/history/history_token_trust.dart';
import 'package:ibiti_guardian/services/localization_service.dart';
import 'package:ibiti_guardian/theme/guardian_colors.dart';
import 'package:ibiti_guardian/utils/price_formatter.dart';

enum TokenChartRange {
  day('walletChart24h', '1D', '1D', false),
  week('walletChart7d', '1W', '7d', false),
  month('walletChart1m', '1M', '1M', false),
  quarter('walletChart3m', '3M', '3M', false),
  year('walletChart1y', '1Y', '1Y', true),
  all('walletChartAll', 'All', 'ALL', true);

  final String labelKey;
  final String fallback;

  /// Range key understood by [ExchangeChartService].
  final String rangeKey;

  /// Long ranges label points with a date only, short ones with date + time.
  final bool longDates;

  const TokenChartRange(
      this.labelKey, this.fallback, this.rangeKey, this.longDates);
}

/// Price chart of a wallet coin, MetaMask style: current price on top, a thin
/// line, the range's high and low, and a finger scrub that shows the price
/// and time at any point. Prices come from the exchanges the Market screen
/// uses. A coin with no exchange price shows nothing at all.
class TokenPriceChart extends StatefulWidget {
  final WalletAsset asset;

  const TokenPriceChart({super.key, required this.asset});

  /// Candle source; tests replace it.
  static Future<List<Candle>> Function(String symbol, String rangeKey)
      loadCandles = _loadFromExchanges;

  static Future<List<Candle>> _loadFromExchanges(
          String symbol, String rangeKey) =>
      ExchangeChartService.instance.fetchCandles(symbol, rangeKey: rangeKey);

  /// Wrapped and renamed coins trade under the underlying coin's ticker.
  static const _aliases = <String, String>{
    'WBNB': 'BNB',
    'WETH': 'ETH',
    'WBTC': 'BTC',
    'BTCB': 'BTC',
    'WMATIC': 'POL',
    'MATIC': 'POL',
    'WPOL': 'POL',
    'WTRX': 'TRX',
    'WSOL': 'SOL',
    'WAVAX': 'AVAX',
  };

  /// No "<coin>/USDT" market exists for these, so there is nothing to ask.
  static const _noUsdtMarket = <String>{'USDT', 'IBITI'};

  /// Ticker whose exchange chart belongs to this coin, or null for none.
  /// Only the network's own coin and known tokens qualify: anyone can deploy
  /// a token called "ETH", and its page must not show the real ETH price.
  static String? chartSymbolFor(WalletAsset asset) {
    final native = asset.isNative || asset.address == 'native';
    if (!native && !isKnownHistoryToken(asset.chainKey, asset.address)) {
      return null;
    }
    var symbol = asset.symbol.trim().toUpperCase();
    symbol = _aliases[symbol] ?? symbol;
    if (_noUsdtMarket.contains(symbol)) return null;
    if (!RegExp(r'^[A-Z0-9]{2,12}$').hasMatch(symbol)) return null;
    return symbol;
  }

  /// "$1,464.99" for a coin over $1, significant decimals below.
  static String formatPrice(double p) {
    if (!p.isFinite || p <= 0) return '—';
    if (p >= 1) return '\$${NumberFormat('#,##0.00', 'en_US').format(p)}';
    return PriceFormatter.priceUsd(p);
  }

  @override
  State<TokenPriceChart> createState() => _TokenPriceChartState();
}

class _TokenPriceChartState extends State<TokenPriceChart> {
  String? _symbol;
  TokenChartRange _range = TokenChartRange.day;
  List<Candle> _candles = const [];
  bool _loading = true;
  bool _everLoaded = false;
  bool _hidden = false;
  int? _scrub;
  int _request = 0;
  String? _dateLocale;
  String? _requestedDateLocale;

  @override
  void initState() {
    super.initState();
    _symbol = TokenPriceChart.chartSymbolFor(widget.asset);
    if (_symbol != null) _fetch();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final code = Localizations.maybeLocaleOf(context)?.languageCode ?? 'en';
    if (code == _requestedDateLocale) return;
    _requestedDateLocale = code;
    initializeDateFormatting(code).then((_) {
      if (mounted && _requestedDateLocale == code) {
        setState(() => _dateLocale = code);
      }
    }).catchError((_) {});
  }

  Future<void> _fetch() async {
    final id = ++_request;
    final range = _range;
    List<Candle> data;
    try {
      data = await TokenPriceChart.loadCandles(_symbol!, range.rangeKey);
    } catch (_) {
      data = const [];
    }
    if (!mounted || id != _request) return;
    final clean = data.where((c) => c.close.isFinite && c.close > 0).toList()
      ..sort((a, b) => a.time.compareTo(b.time));
    setState(() {
      _loading = false;
      _candles = clean;
      if (clean.length >= 2) {
        _everLoaded = true;
      } else if (!_everLoaded) {
        _hidden = true;
      }
    });
  }

  void _select(TokenChartRange range) {
    if (range == _range) return;
    setState(() {
      _range = range;
      _loading = true;
      _scrub = null;
    });
    _fetch();
  }

  void _scrubAt(double dx, double width) {
    final n = _candles.length;
    if (n < 2 || _loading || width <= 0) return;
    final i = ((dx / width) * (n - 1)).round().clamp(0, n - 1);
    if (i == _scrub) return;
    HapticFeedback.selectionClick();
    setState(() => _scrub = i);
  }

  void _endScrub() {
    if (_scrub != null) setState(() => _scrub = null);
  }

  String _formatTime(DateTime t) {
    final code = _dateLocale;
    if (code != null) {
      try {
        return _range.longDates
            ? DateFormat.yMMMd(code).format(t)
            : DateFormat.MMMd(code).add_Hm().format(t);
      } catch (_) {}
    }
    String two(int n) => n.toString().padLeft(2, '0');
    return _range.longDates
        ? '${two(t.day)}.${two(t.month)}.${t.year}'
        : '${two(t.day)}.${two(t.month)} ${two(t.hour)}:${two(t.minute)}';
  }

  @override
  Widget build(BuildContext context) {
    if (_symbol == null || _hidden) return const SizedBox.shrink();
    final l = LocalizationService.instance;
    final pts = _candles;
    final hasLine = pts.length >= 2;
    final idx = hasLine ? (_scrub ?? pts.length - 1) : null;
    final price = idx != null ? pts[idx].close : widget.asset.priceUsd;
    final first = hasLine ? pts.first.close : null;
    final change = (first != null && first > 0 && idx != null)
        ? (price - first) / first * 100
        : null;
    final up = (change ?? 0) >= 0;
    final color = up ? GuardianColors.success : GuardianColors.danger;
    final grey = Colors.white.withOpacity(0.5);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          TokenPriceChart.formatPrice(price),
          style: const TextStyle(
            color: Colors.white,
            fontSize: 34,
            fontWeight: FontWeight.w800,
            letterSpacing: -0.8,
            fontFeatures: [FontFeature.tabularFigures()],
          ),
        ),
        const SizedBox(height: 4),
        SizedBox(
          height: 20,
          child: Row(
            children: [
              if (change != null && !_loading) ...[
                Text(
                  PriceFormatter.percent(change),
                  style: TextStyle(
                    color: color,
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
                const SizedBox(width: 8),
                Flexible(
                  child: Text(
                    _formatTime(pts[idx!].time.toLocal()),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: grey, fontSize: 15),
                  ),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 14),
        SizedBox(
          height: 210,
          child: LayoutBuilder(
            builder: (context, box) {
              Widget chart;
              if (hasLine) {
                final values = pts.map((c) => c.close).toList();
                chart = AnimatedOpacity(
                  opacity: _loading ? 0.3 : 1,
                  duration: const Duration(milliseconds: 150),
                  child: CustomPaint(
                    size: Size(box.maxWidth, box.maxHeight),
                    painter: _PriceLinePainter(
                      values: values,
                      color: color,
                      scrub: _scrub,
                      labelStyle: DefaultTextStyle.of(context).style.merge(
                            TextStyle(
                              color: Colors.white.withOpacity(0.55),
                              fontSize: 12,
                              fontWeight: FontWeight.w500,
                              decoration: TextDecoration.none,
                            ),
                          ),
                    ),
                  ),
                );
              } else if (_loading) {
                chart = const SizedBox.shrink();
              } else {
                chart = Center(
                  child: Text(
                    l.t('marketNoChartData', {'default': 'No chart data'}),
                    style: TextStyle(color: grey, fontSize: 13),
                  ),
                );
              }
              return GestureDetector(
                behavior: HitTestBehavior.opaque,
                onHorizontalDragStart: (d) =>
                    _scrubAt(d.localPosition.dx, box.maxWidth),
                onHorizontalDragUpdate: (d) =>
                    _scrubAt(d.localPosition.dx, box.maxWidth),
                onHorizontalDragEnd: (_) => _endScrub(),
                onHorizontalDragCancel: _endScrub,
                onLongPressStart: (d) =>
                    _scrubAt(d.localPosition.dx, box.maxWidth),
                onLongPressMoveUpdate: (d) =>
                    _scrubAt(d.localPosition.dx, box.maxWidth),
                onLongPressEnd: (_) => _endScrub(),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    chart,
                    if (_loading)
                      const Center(
                        child: SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white54,
                          ),
                        ),
                      ),
                  ],
                ),
              );
            },
          ),
        ),
        const SizedBox(height: 12),
        Row(
          children: TokenChartRange.values.map((range) {
            final active = range == _range;
            return Expanded(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => _select(range),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 160),
                  height: 32,
                  margin: const EdgeInsets.symmetric(horizontal: 2),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: active
                        ? Colors.white.withOpacity(0.12)
                        : Colors.transparent,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      child: Text(
                        l.t(range.labelKey, {'default': range.fallback}),
                        style: TextStyle(
                          color: active
                              ? Colors.white
                              : Colors.white.withOpacity(0.5),
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            );
          }).toList(),
        ),
      ],
    );
  }
}

class _PriceLinePainter extends CustomPainter {
  final List<double> values;
  final Color color;
  final int? scrub;
  final TextStyle labelStyle;

  _PriceLinePainter({
    required this.values,
    required this.color,
    required this.scrub,
    required this.labelStyle,
  });

  static const _padTop = 22.0;
  static const _padBottom = 22.0;

  @override
  void paint(Canvas canvas, Size size) {
    final n = values.length;
    if (n < 2 || size.width <= 0) return;
    var minI = 0, maxI = 0;
    for (var i = 1; i < n; i++) {
      if (values[i] < values[minI]) minI = i;
      if (values[i] > values[maxI]) maxI = i;
    }
    final lo = values[minI], hi = values[maxI];
    final span = (hi - lo).abs() < 1e-12 ? 1.0 : hi - lo;
    final plotH = math.max(1.0, size.height - _padTop - _padBottom);
    Offset at(int i) => Offset(
          size.width * i / (n - 1),
          _padTop + (1 - (values[i] - lo) / span) * plotH,
        );

    Path pathOf(int from, int to) {
      final p = Path()..moveTo(at(from).dx, at(from).dy);
      for (var i = from + 1; i <= to; i++) {
        final o = at(i);
        p.lineTo(o.dx, o.dy);
      }
      return p;
    }

    Paint stroke(Color c) => Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..isAntiAlias = true
      ..color = c;

    final s = scrub;
    if (s == null) {
      canvas.drawPath(pathOf(0, n - 1), stroke(color));
    } else {
      // Past the finger the line fades, so the chosen point stands out.
      if (s > 0) canvas.drawPath(pathOf(0, s), stroke(color));
      if (s < n - 1) {
        canvas.drawPath(pathOf(s, n - 1), stroke(color.withOpacity(0.3)));
      }
    }

    _label(canvas, size, TokenPriceChart.formatPrice(hi), at(maxI), above: true);
    _label(canvas, size, TokenPriceChart.formatPrice(lo), at(minI),
        above: false);

    if (s != null) {
      final o = at(s);
      canvas.drawLine(
        Offset(o.dx, 0),
        Offset(o.dx, size.height),
        Paint()
          ..color = Colors.white.withOpacity(0.35)
          ..strokeWidth = 1,
      );
      canvas.drawCircle(o, 8, Paint()..color = color.withOpacity(0.25));
      canvas.drawCircle(o, 4.5, Paint()..color = color);
    }
  }

  void _label(Canvas canvas, Size size, String text, Offset point,
      {required bool above}) {
    final tp = TextPainter(
      text: TextSpan(text: text, style: labelStyle),
      textDirection: TextDirection.ltr,
      maxLines: 1,
    )..layout();
    final x = (point.dx - tp.width / 2)
        .clamp(0.0, math.max(0.0, size.width - tp.width))
        .toDouble();
    final y = above ? point.dy - tp.height - 4 : point.dy + 4;
    tp.paint(canvas, Offset(x, y));
  }

  @override
  bool shouldRepaint(covariant _PriceLinePainter old) =>
      old.values != values ||
      old.color != color ||
      old.scrub != scrub ||
      old.labelStyle != labelStyle;
}
