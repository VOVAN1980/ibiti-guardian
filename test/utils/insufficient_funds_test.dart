import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ibiti_guardian/services/localization_service.dart';
import 'package:ibiti_guardian/utils/insufficient_funds.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('short amounts', () {
    expect(fundsAmount(5), '5');
    expect(fundsAmount(2.15), '2.15');
    expect(fundsAmount(1225.47100155), '1225.47');
    expect(fundsAmount(0.0000700), '0.00007');
    expect(fundsAmount(0), '0');
    expect(fundsAmount(double.nan), '0');
  });

  test('rounding noise is not a shortfall', () {
    expect(exceedsBalance(5, 2), isTrue);
    expect(exceedsBalance(2, 2), isFalse);
    expect(exceedsBalance(0.1 + 0.2, 0.3), isFalse);
    expect(exceedsBalance(2.0001, 2), isTrue);
  });

  test('message in the app language, exchange names as people write them',
      () async {
    await LocalizationService.instance.load(const Locale('ru'));
    expect(insufficientFundsText('usdt', 2.15, 5),
        'Не хватает USDT: есть 2.15, нужно 5.');
    expect(insufficientFundsText('USDT', 0, 5, exchangeId: 'gateio'),
        'Не хватает USDT на Gate.io: есть 0, нужно 5.');
    await LocalizationService.instance.load(const Locale('en'));
    expect(insufficientFundsText('SOL', 0.4, 1, exchangeId: 'mexc'),
        'Not enough SOL on MEXC: you have 0.4, need 1.');
  });
}
