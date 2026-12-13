// Holdings + ContactMatcher: what the wallet holds in every network, the
// assistant's exact answers and its one precise question, and contacts in
// any Russian case form.
//
// Run: flutter test test/services/assistant/holdings_test.dart

import 'package:flutter_test/flutter_test.dart';
import 'package:ibiti_guardian/models/wallet_asset.dart';
import 'package:ibiti_guardian/services/assistant/contact_matcher.dart';
import 'package:ibiti_guardian/services/assistant/holdings.dart';
import 'package:ibiti_guardian/services/wallet/address_book_service.dart';

import '../../helpers/i18n_test_strings.dart';

WalletAsset asset(String symbol, double balance, double usd, String chain) =>
    WalletAsset(
      name: symbol,
      symbol: symbol,
      address: '',
      balance: balance,
      logoUrl: '',
      priceUsd: balance == 0 ? 0 : usd / balance,
      valueUsd: usd,
      decimals: 18,
      chainId: 0,
      chainKey: chain,
    );

void main() {
  setUp(() => loadTestStrings());

  final usdtTwoNets = [
    asset('USDT', 35, 35, 'bsc'),
    asset('USDT', 60, 60, 'eth'),
  ];

  group('fromAssets', () {
    test('merges a coin across networks, largest value first', () {
      final h = Holdings.fromAssets([
        asset('BNB', 0.5, 300, 'bsc'),
        ...usdtTwoNets,
        asset('USDT', 0, 0, 'polygon'), // empty: ignored
        asset('usdc', 10, 10, 'base'),
      ]);
      expect(h.map((x) => x.symbol), ['BNB', 'USDT', 'USDC']);
      final usdt = Holdings.find(h, 'usdt')!;
      expect(usdt.total, 95);
      expect(usdt.networks.map((n) => n.chainKey), ['eth', 'bsc']);
      expect(usdt.networks.first.networkName, 'Ethereum');
    });
  });

  group('balanceAnswer', () {
    final three = Holdings.fromAssets([
      ...usdtTwoNets,
      asset('USDC', 20, 20, 'bsc'),
      asset('BNB', 0.1, 60, 'bsc'),
    ]);

    test('a named coin in two networks: amount and the split', () {
      expect(Holdings.balanceAnswer(three, symbol: 'USDT', ru: true),
          'У вас 95 USDT (≈ \$95,00): 60 в Ethereum и 35 в BNB Chain.');
      expect(Holdings.balanceAnswer(three, symbol: 'USDT', ru: false),
          'You have 95 USDT (≈ \$95.00): 60 on Ethereum and 35 on BNB Chain.');
    });

    test('a named coin in one network names that network', () {
      expect(Holdings.balanceAnswer(three, symbol: 'USDC', ru: true),
          'У вас 20 USDC (≈ \$20,00) в сети BNB Chain.');
    });

    test('a coin not seen while networks failed to load: never "no coin"',
        () {
      final text = Holdings.balanceAnswer(three,
          symbol: 'SOL', ru: true, missingNetworks: ['Solana']);
      expect(text, contains('не загрузились: Solana'));
      expect(text, isNot(contains('на кошельке нет')));
    });

    test('a coin not held says so and names what is held', () {
      expect(Holdings.balanceAnswer(three, symbol: 'SOL', ru: true),
          'SOL на кошельке нет. Есть USDT, BNB и USDC.');
    });

    test('a vague question names up to 4 coins and asks ONE question', () {
      expect(Holdings.balanceAnswer(three, ru: true),
          'У вас есть USDT, BNB и USDC, всего на \$175,00. '
          'По какой монете показать баланс?');
    });

    test('many coins: their number and the total, never the whole list', () {
      final many = Holdings.fromAssets([
        for (final s in ['A1', 'B2', 'C3', 'D4', 'E5', 'F6'])
          asset(s, 1, 1, 'bsc'),
      ]);
      final text = Holdings.balanceAnswer(many, ru: true);
      expect(text, 'Монет на кошельке: 6, всего на \$6,00. '
          'По какой монете показать баланс?');
      expect(text, isNot(contains('A1')));
    });

    test('one coin only: the answer, no question', () {
      final one = Holdings.fromAssets(usdtTwoNets);
      expect(Holdings.balanceAnswer(one, ru: true), startsWith('У вас 95 USDT'));
    });

    test('an empty wallet', () {
      expect(Holdings.balanceAnswer(const [], ru: true),
          'На кошельке пока нет монет.');
    });

    test('total answer', () {
      expect(Holdings.totalAnswer(three, ru: true),
          'Всего на кошельке ≈ \$175,00. Монет: 3.');
    });
  });

  group('reading the user', () {
    test('coins by ticker or common name', () {
      const held = ['USDT', 'BNB', 'PEPE'];
      expect(Holdings.mentionedSymbol('сколько у меня юсдт?', held), 'USDT');
      expect(Holdings.mentionedSymbol('а эфира сколько', held), 'ETH');
      expect(Holdings.mentionedSymbol('USDT', held), 'USDT');
      expect(Holdings.mentionedSymbol('сколько pepe?', held), 'PEPE');
      expect(Holdings.mentionedSymbol('сколько у меня на счету?', held),
          isNull);
    });

    test('networks by name, common name or position', () {
      const options = ['bsc', 'eth'];
      expect(Holdings.mentionedNetwork('из BNB Chain', options), 'bsc');
      expect(Holdings.mentionedNetwork('давай с бнб', options), 'bsc');
      expect(Holdings.mentionedNetwork('из эфира', options), isNull);
      expect(Holdings.mentionedNetwork('из эфире', options), 'eth');
      expect(Holdings.mentionedNetwork('Ethereum', options), 'eth');
      expect(Holdings.mentionedNetwork('первая', options), 'bsc');
      expect(Holdings.mentionedNetwork('вторую', options), 'eth');
      expect(Holdings.mentionedNetwork('из полигона', options), isNull);
    });

    test('networks that fit the recipient address', () {
      final usdt = Holdings.fromAssets([
        ...usdtTwoNets,
        asset('USDT', 50, 50, 'tron'),
      ]).single;
      expect(
          Holdings.sendableNetworks(
                  usdt, '0x1111111111111111111111111111111111111111')
              .map((n) => n.chainKey),
          ['eth', 'bsc']);
      expect(
          Holdings.sendableNetworks(usdt, 'TJRabPrwbZy45sbavfcjinPJC18kjpRTv8')
              .map((n) => n.chainKey),
          ['tron']);
    });

    test('the network question names each option and the amount', () {
      final usdt = Holdings.fromAssets(usdtTwoNets).single;
      expect(
          Holdings.networkQuestion(
            recipientLabel: 'Вася',
            amountToSend: 20,
            holding: usdt,
            options: usdt.networks,
            ru: true,
          ),
          'Получатель: Вася. У вас 60 USDT в Ethereum и 35 USDT в BNB Chain. '
          'Из какой сети отправить 20 USDT?');
    });
  });

  group('amounts', () {
    test('whole, fractional and small', () {
      expect(Holdings.amount(35, true), '35');
      expect(Holdings.amount(15.08, true), '15,08');
      expect(Holdings.amount(15.08, false), '15.08');
      expect(Holdings.amount(0.00972158, true), '0,0097216');
      expect(Holdings.amount(1250.75, true), '1250,75');
    });
  });

  group('ContactMatcher', () {
    const vasya = AddressEntry(
        label: 'Вася', address: '0x1111111111111111111111111111111111111111');
    const vasyaWork = AddressEntry(
        label: 'Вася Работа',
        address: '0x2222222222222222222222222222222222222222');
    const ivan = AddressEntry(
        label: 'Иван', address: '0x3333333333333333333333333333333333333333');
    const sasha = AddressEntry(
        label: 'Саша', address: '0x4444444444444444444444444444444444444444');
    const mexc = AddressEntry(
        label: 'MEXC', address: '0x5555555555555555555555555555555555555555');
    const book = [vasya, ivan, sasha, mexc];

    test('any case form finds the contact', () {
      for (final text in [
        'отправь Васе 20 USDT',
        'перевод для Васи',
        'скинь Васю',
        'с Васей',
        'отправь Вася 5',
      ]) {
        expect(ContactMatcher.match(text, book), [vasya], reason: text);
      }
      expect(ContactMatcher.match('отправь Ивану 10', book), [ivan]);
      expect(ContactMatcher.match('переведи Саше', book), [sasha]);
      expect(ContactMatcher.match('отправь на mexc 20 USDT', book), [mexc]);
    });

    test('no false matches', () {
      expect(ContactMatcher.match('отправь Василию 5', book), isEmpty);
      expect(ContactMatcher.match('как дела у вас', book), isEmpty);
      expect(ContactMatcher.match('отправь 20 USDT', book), isEmpty);
    });

    test('the longer label wins; two equal matches are both returned', () {
      const both = [vasya, vasyaWork];
      expect(ContactMatcher.match('отправь Васе', both), [vasya]);
      expect(ContactMatcher.match('отправь Васе работа', both), [vasyaWork]);
      const twins = [
        vasya,
        AddressEntry(
            label: 'Вася', address: '0x6666666666666666666666666666666666666666'),
      ];
      expect(ContactMatcher.match('отправь Васе', twins), hasLength(2));
    });

    test('labels saved for one address are one contact', () {
      const alice = '0x7777777777777777777777777777777777777777';
      const forms = [
        AddressEntry(label: 'Алиса', address: alice),
        AddressEntry(label: 'Алисе', address: alice),
      ];
      expect(ContactMatcher.match('отправь Алисе 5', forms), hasLength(1));
    });

    test('pick reads the answer to "who?"', () {
      const both = [vasyaWork, vasya];
      expect(ContactMatcher.pick('Вася работа', both), vasyaWork);
      expect(ContactMatcher.pick('просто Вася', both), vasya);
      expect(ContactMatcher.pick('не знаю', both), isNull);
    });
  });
}
