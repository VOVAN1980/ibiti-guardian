import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ibiti_guardian/screens/dapp/dapp_start_page.dart';
import 'package:ibiti_guardian/services/dapp/dapp_protocol.dart';
import 'package:ibiti_guardian/services/localization_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => LocalizationService.instance.load(const Locale('ru')));

  test('every listed site is a plain HTTPS address the browser accepts', () {
    final hosts = <String>{};
    for (final site in kPopularDapps) {
      final uri = DappOrigin.httpsUrl(site.url);
      expect(uri.host, site.host);
      expect(hosts.add(site.host), isTrue, reason: 'duplicate ${site.host}');
    }
    expect(kPopularDapps.length, 8);
  });

  testWidgets('shows the sites with their addresses; a tap opens one',
      (tester) async {
    tester.view.physicalSize = const Size(390 * 3, 1400 * 3);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    String? opened;
    await tester.pumpWidget(MaterialApp(
      theme: ThemeData.dark(),
      home: Scaffold(body: DappStartPage(onOpen: (u) => opened = u)),
    ));
    expect(find.text('Популярные сайты'), findsOneWidget);
    expect(find.text('Uniswap'), findsOneWidget);
    expect(find.text('app.uniswap.org'), findsOneWidget);
    expect(find.text('Обмен токенов в BNB Chain'), findsOneWidget);
    expect(find.text('Перед подключением кошелька проверяйте адрес сайта.'),
        findsOneWidget);
    await tester.tap(find.text('Uniswap'));
    expect(opened, 'https://app.uniswap.org');
  });
}
