// The deletion request email: to info@ibiticoin.com, the fixed subject from
// the public page (site-draft/delete-account.html), every wallet address of
// the account, and spaces as %20 (not "+") so mail apps show clean text.
//
// Run: flutter test test/services/account/account_deletion_email_test.dart

import 'package:flutter_test/flutter_test.dart';
import 'package:ibiti_guardian/services/account/account_session.dart';
import 'package:ibiti_guardian/services/localization_service.dart';
import 'package:ibiti_guardian/services/vault/ibiti_vault_service.dart';

import '../../helpers/i18n_test_strings.dart';

const _evm = '0x1111111111111111111111111111111111111111';
const _card = '0x2222222222222222222222222222222222222222';
const _sol = 'So11111111111111111111111111111111111111112';

void main() {
  final vault = IBITIVaultService.instance;
  final t = LocalizationService.instance;

  setUp(() => loadTestStrings());
  tearDown(() => vault.setVaultCreatedForTest(evmAddress: ''));

  test('takes every wallet of the account, once', () {
    vault.setVaultCreatedForTest(
      evmAddress: _evm,
      // The main card is listed among the cards too, in another case.
      evmCardAddresses: [_evm.toUpperCase().replaceFirst('0X', '0x'), _card],
      solanaAddress: _sol,
      tronAddress: 'TXYZ',
    );

    final email = AccountDeletionEmail.fromVault(vault);

    expect(email.evmAddresses, [_evm, _card]);
    expect(email.solanaAddress, _sol);
    expect(email.walletLines, ['EVM: $_evm', 'EVM: $_card', 'Solana: $_sol']);
  });

  test('mailto: address, subject and body; spaces are %20', () {
    const email = AccountDeletionEmail(evmAddresses: [_evm]);
    final uri = email.uri(t);

    expect(uri.scheme, 'mailto');
    expect(uri.path, 'info@ibiticoin.com');
    expect(uri.toString(), isNot(contains('+')));
    expect(uri.toString(),
        contains('subject=Delete%20my%20IBITI%20Guardian%20account'));
    final body = Uri.decodeComponent(uri.toString().split('&body=').last);
    expect(body, contains('EVM: $_evm'));
    expect(body, contains(t.t('accountDeleteEmailIntro')));
    expect(body, contains(t.t('accountDeleteEmailAck')));
    expect(body, isNot(contains('accountDelete')), reason: 'no key names');
  });

  test('without a wallet the body still asks for deletion', () {
    const email = AccountDeletionEmail();
    final body = email.body(t);
    expect(email.walletLines, isEmpty);
    expect(body, contains(t.t('accountDeleteEmailIntro')));
    expect(body, isNot(contains(t.t('accountDeleteEmailWallets'))));
  });

  test('the copied text has the address and subject for writing by hand', () {
    const email = AccountDeletionEmail(evmAddresses: [_evm]);
    final text = email.plainText(t);
    expect(
        text,
        startsWith('info@ibiticoin.com\n'
            'Delete my IBITI Guardian account\n'));
    expect(text, contains(_evm));
  });
}
