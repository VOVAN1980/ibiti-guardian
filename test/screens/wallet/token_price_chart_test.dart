import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ibiti_guardian/models/candle.dart';
import 'package:ibiti_guardian/models/wallet_asset.dart';
import 'package:ibiti_guardian/screens/wallet/components/token_price_chart.dart';
import 'package:ibiti_guardian/services/localization_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

WalletAsset _asset(String symbol,
        {String address = 'native',
        bool native = true,
        String chainKey = 'eth',
        double price = 1460}) =>
    WalletAsset(
      name: symbol,
      symbol: symbol,
      address: address,
      balance: 0.00007,
      priceUsd: price,
      valueUsd: 0.1,
      decimals: 18,
      isNative: native,
      chainId: 1,
      chainKey: chainKey,
    );

List<Candle> _candles(List<double> closes) => [
      for (var i = 0; i < closes.length; i++)
        Candle(
          time: DateTime.utc(2026, 12, 10, 12).add(Duration(minutes: 5 * i)),
          open: closes[i],
          high: closes[i],
          low: closes[i],
          close: closes[i],
          volume: 1,
        ),
    ];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final calls = <String>[];
  var answer = <String, List<Candle>>{};

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    calls.clear();
    answer = {};
    TokenPriceChart.loadCandles = (symbol, range) async {
      calls.add('$symbol:$range');
      return answer[range] ?? const [];
    };
    await LocalizationService.instance.load(const Locale('ru'));
  });

  group('which chart a coin gets', () {
    test('network coins and wrapped coins use the main ticker', () {
      expect(TokenPriceChart.chartSymbolFor(_asset('ETH')), 'ETH');
      expect(TokenPriceChart.chartSymbolFor(_asset('bnb', chainKey: 'bsc')),
          'BNB');
      expect(TokenPriceChart.chartSymbolFor(_asset('POL', chainKey: 'polygon')),
          'POL');
    });

    test('USDT and IBITI have no USDT market, so no chart', () {
      expect(
          TokenPriceChart.chartSymbolFor(_asset('USDT',
              address: '0x55d398326f99059fF775485246999027B3197955',
              native: false,
              chainKey: 'bsc')),
          isNull);
      expect(
          TokenPriceChart.chartSymbolFor(_asset('IBITI',
              address: '0x71b552D3503fe20610aaA470A96E1838fae8381A',
              native: false,
              chainKey: 'bsc')),
          isNull);
    });

    test('an unknown token named like a real coin gets no chart', () {
      expect(
          TokenPriceChart.chartSymbolFor(_asset('ETH',
              address: '0x0a709b8e00000000000000000000000000000001',
              native: false,
              chainKey: 'bsc')),
          isNull);
    });

    test('price format', () {
      expect(TokenPriceChart.formatPrice(1464.99), '\$1,464.99');
      expect(TokenPriceChart.formatPrice(0.2687), '\$0.2687');
      expect(TokenPriceChart.formatPrice(0), '—');
    });
  });

  group('chart', () {
    Future<void> pump(WidgetTester tester, WalletAsset asset) async {
      tester.view.physicalSize = const Size(390 * 3, 800 * 3);
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          backgroundColor: Colors.black,
          body: Padding(
            padding: const EdgeInsets.all(20),
            child: TokenPriceChart(asset: asset),
          ),
        ),
      ));
      await tester.pumpAndSettle();
    }

    testWidgets('shows the latest price and the change for the day',
        (tester) async {
      answer['1D'] = _candles([1500, 1490, 1480, 1470, 1464.99]);
      await pump(tester, _asset('ETH'));
      expect(calls, ['ETH:1D']);
      expect(find.text('\$1,464.99'), findsOneWidget);
      expect(find.text('-2.33%'), findsOneWidget);
      for (final label in ['1Д', '1Н', '1МЕС', '3МЕС', '1Г', 'Все']) {
        expect(find.text(label), findsOneWidget);
      }
    });

    testWidgets('a finger on the chart shows that point', (tester) async {
      answer['1D'] = _candles([1500, 1490, 1480, 1470, 1464.99]);
      await pump(tester, _asset('ETH'));
      final chart = find.byType(CustomPaint).last;
      final box = tester.getRect(chart);
      final gesture = await tester.startGesture(
          Offset(box.left + 2, box.center.dy),
          kind: PointerDeviceKind.touch);
      await gesture.moveBy(const Offset(30, 0));
      await tester.pump();
      await gesture.moveTo(Offset(box.left + 1, box.center.dy));
      await tester.pump();
      expect(find.text('\$1,500.00'), findsOneWidget);
      expect(find.text('+0.00%'), findsOneWidget);
      await gesture.up();
      await tester.pumpAndSettle();
      expect(find.text('\$1,464.99'), findsOneWidget);
    });

    testWidgets('switching range loads that range', (tester) async {
      answer['1D'] = _candles([10, 11]);
      answer['ALL'] = _candles([1, 11]);
      await pump(tester, _asset('ETH'));
      await tester.tap(find.text('Все'));
      await tester.pumpAndSettle();
      expect(calls, ['ETH:1D', 'ETH:ALL']);
      expect(find.text('+1000.00%'), findsOneWidget);
    });

    testWidgets('a range with no data says so, the chart stays',
        (tester) async {
      answer['1D'] = _candles([10, 11]);
      await pump(tester, _asset('ETH'));
      await tester.tap(find.text('1Г'));
      await tester.pumpAndSettle();
      expect(find.text('Нет данных'), findsOneWidget);
      expect(find.text('1Д'), findsOneWidget);
    });

    testWidgets('no exchange price at all: nothing is shown', (tester) async {
      await pump(tester, _asset('ETH'));
      expect(find.text('1Д'), findsNothing);
    });

    testWidgets('a coin without a market asks nobody', (tester) async {
      await pump(
          tester,
          _asset('USDT',
              address: '0x55d398326f99059fF775485246999027B3197955',
              native: false,
              chainKey: 'bsc'));
      expect(calls, isEmpty);
      expect(find.text('1Д'), findsNothing);
    });
  });
}
