import 'package:flutter_test/flutter_test.dart';
import 'package:ibiti_guardian/screens/wallet/wallet_transaction_history_screen.dart';

void main() {
  test('amounts read like MetaMask, never a rounded zero', () {
    expect(historyAmount(10), '10');
    expect(historyAmount(1.1), '1.1');
    expect(historyAmount(10.99), '10.99');
    expect(historyAmount(0.0041), '0.0041');
    expect(historyAmount(0.0000001), '0.0000001');
    expect(historyAmount(8e-18), '<0.00000001');
    expect(historyAmount(1225.47100155), '1225.47');
    expect(historyAmount(0), '0');
  });
}
