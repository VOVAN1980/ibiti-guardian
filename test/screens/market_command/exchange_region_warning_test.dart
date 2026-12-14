// The exchange region strip (lib/screens/market_command/widgets/
// exchange_region_warning.dart): shown only for an exchange that does not
// serve the detected country, never when nothing is known.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ibiti_guardian/screens/market_command/widgets/exchange_region_warning.dart';
import 'package:ibiti_guardian/services/region/exchange_region_rules.dart';
import 'package:ibiti_guardian/services/region/region_service.dart';
import 'package:ibiti_guardian/services/region/region_signals.dart';

import '../../helpers/i18n_test_strings.dart';

RegionService _service(RegionSignals signals) {
  final s = RegionService(
    telephony: () async => (network: null, sim: null),
    localeCountry: () => null,
  );
  s.debugSetSignals(signals); // counts as just checked: no network
  return s;
}

Widget _host(Widget child) => MaterialApp(
      home: Scaffold(
          body: Padding(padding: const EdgeInsets.all(8), child: child)),
    );

const _strip = ValueKey('exchange_region_warning');

void main() {
  setUp(() => loadTestStrings());

  testWidgets('MEXC in Russia: red strip with exchange and country',
      (tester) async {
    final s = _service(RegionSignals(networkCountry: 'RU', ipCountry: 'DE'));
    await tester
        .pumpWidget(_host(ExchangeRegionWarning.single('mexc', service: s)));
    expect(find.byKey(_strip), findsOneWidget);
    expect(find.textContaining('MEXC'), findsOneWidget);
    expect(find.textContaining('Russia'), findsOneWidget);
    expect(find.textContaining("against the exchange's terms"), findsOneWidget);
    expect(find.text('Why?'), findsOneWidget);
  });

  testWidgets('Binance in Germany: nothing shown', (tester) async {
    final s = _service(RegionSignals(networkCountry: 'DE', ipCountry: 'DE'));
    await tester
        .pumpWidget(_host(ExchangeRegionWarning.single('binance', service: s)));
    expect(find.byKey(_strip), findsNothing);
  });

  testWidgets('country unknown: nothing shown', (tester) async {
    final s = _service(RegionSignals(localeCountry: 'RU'));
    await tester.pumpWidget(_host(ExchangeRegionWarning(
        exchangeIds: const ['mexc', 'binance', 'okx', 'gateio'], service: s)));
    expect(find.byKey(_strip), findsNothing);
  });

  testWidgets('market screen: one strip names every restricted exchange',
      (tester) async {
    final s = _service(RegionSignals(ipCountry: 'US'));
    await tester.pumpWidget(_host(ExchangeRegionWarning(
        exchangeIds: const ['mexc', 'binance', 'okx', 'gateio'], service: s)));
    expect(find.byKey(_strip), findsOneWidget);
    expect(
      find.textContaining('MEXC, Binance, OKX, Gate.io'),
      findsOneWidget,
    );
    expect(find.textContaining('United States'), findsOneWidget);
  });

  testWidgets(
      '"Why?" lists each exchange\'s terms and says nothing is '
      'blocked', (tester) async {
    final s = _service(RegionSignals(ipCountry: 'DE'));
    await tester.pumpWidget(_host(ExchangeRegionWarning(
        exchangeIds: const ['mexc', 'binance', 'okx', 'Gate.io'], service: s)));
    // Germany: only Gate.com lists it.
    expect(find.textContaining('Gate.io'), findsOneWidget);
    expect(find.textContaining('Germany'), findsOneWidget);

    await tester.tap(find.text('Why?'));
    await tester.pumpAndSettle();
    expect(find.text('Exchanges in your region'), findsOneWidget);
    expect(find.text('Gate.io terms'), findsOneWidget);
    expect(find.text('www.gate.com'), findsOneWidget);
    expect(
        find.textContaining('nothing in the app is blocked'), findsOneWidget);
  });

  testWidgets('strip appears when the country arrives later', (tester) async {
    final s = _service(RegionSignals.empty);
    await tester
        .pumpWidget(_host(ExchangeRegionWarning.single('binance', service: s)));
    expect(find.byKey(_strip), findsNothing);
    s.debugSetSignals(RegionSignals(simCountry: 'CA'));
    await tester.pump();
    expect(find.byKey(_strip), findsOneWidget);
    expect(find.textContaining('Canada'), findsOneWidget);
  });

  test('Russian texts', () {
    loadTestStrings(appLang: 'ru');
    final text = regionWarningText([
      const RegionVerdict(
        exchangeId: 'mexc',
        restriction: RegionRestriction.prohibited,
        country: 'RU',
      ),
    ]);
    expect(text, contains('MEXC'));
    expect(text, contains('Россия'));
    expect(text, contains('правила биржи'));
  });
}
