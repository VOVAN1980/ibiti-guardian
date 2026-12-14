import 'package:ibiti_guardian/services/account/local_data_wipe.dart';
import 'package:ibiti_guardian/services/assistant/guardian_assistant_service.dart';
import 'package:ibiti_guardian/services/audit_log_service.dart';
import 'package:ibiti_guardian/services/localization_service.dart';
import 'package:ibiti_guardian/services/vault/ibiti_vault_service.dart';

/// Sign-out and account deletion, without any server of our own.
class AccountSession {
  AccountSession._();

  /// Signs out of Privy and forgets this wallet on the phone (addresses,
  /// PIN). Funds stay on the blockchain: signing in again with the same
  /// Google account or email opens the same wallet. Settings, exchange
  /// connections and the address book stay on the phone.
  static Future<void> signOut() async {
    await IBITIVaultService.instance.logout();
    // Session-only memory of the old account must not show to the next one.
    GuardianAssistantService.instance.reset();
    AuditLogService.instance.clear();
  }

  /// Signs out and erases everything the app keeps on this phone.
  static Future<LocalDataWipeResult> deleteLocalData() async {
    final wipe = await LocalDataWipe.device(signOut: signOut);
    _lastWipe = wipe;
    return wipe.wipe();
  }

  static LocalDataWipe? _lastWipe;

  /// Erases the stores once more (writes by services still running after
  /// [deleteLocalData]).
  static Future<void> wipeAgain() async => _lastWipe?.wipeStoresAgain();
}

/// The email that asks IBITI Labs to delete the Privy user record by hand
/// (the Privy app secret never ships in the app). Matches the public page
/// site-draft/delete-account.html: subject, address, 30 days.
class AccountDeletionEmail {
  const AccountDeletionEmail({
    this.evmAddresses = const [],
    this.solanaAddress,
  });

  static const address = 'info@ibiticoin.com';
  static const subject = 'Delete my IBITI Guardian account';

  final List<String> evmAddresses;
  final String? solanaAddress;

  /// Read before the wipe: afterwards the vault no longer knows them.
  factory AccountDeletionEmail.fromVault(IBITIVaultService vault) {
    final evm = <String>[];
    void addEvm(String? a) {
      if (a == null || a.isEmpty) return;
      if (evm.any((e) => e.toLowerCase() == a.toLowerCase())) return;
      evm.add(a);
    }

    addEvm(vault.evmAddress);
    vault.evmCardAddresses.forEach(addEvm);
    final sol = vault.solanaAddress;
    return AccountDeletionEmail(
      evmAddresses: evm,
      solanaAddress: (sol == null || sol.isEmpty) ? null : sol,
    );
  }

  /// Wallet lines: network names stay untranslated.
  List<String> get walletLines => [
        for (final a in evmAddresses) 'EVM: $a',
        if (solanaAddress != null) 'Solana: $solanaAddress',
      ];

  String body(LocalizationService t) {
    final lines = <String>[
      t.t('accountDeleteEmailIntro', {
        'default': 'Please delete my IBITI Guardian sign-in account and the '
            'wallet access linked to it.'
      }),
      '',
      if (walletLines.isNotEmpty) ...[
        t.t('accountDeleteEmailWallets', {'default': 'My wallet addresses:'}),
        ...walletLines,
        '',
      ],
      t.t('accountDeleteEmailAck', {
        'default': 'I understand that after deletion the wallet cannot be '
            'restored.'
      }),
    ];
    return lines.join('\n');
  }

  /// mailto: with %20 for spaces (Uri.queryParameters would write "+",
  /// which mail apps show as is).
  Uri uri(LocalizationService t) => Uri.parse('mailto:$address'
      '?subject=${Uri.encodeComponent(subject)}'
      '&body=${Uri.encodeComponent(body(t))}');

  /// The same request as plain text, for copying when no mail app opens.
  String plainText(LocalizationService t) => '$address\n$subject\n\n${body(t)}';
}
