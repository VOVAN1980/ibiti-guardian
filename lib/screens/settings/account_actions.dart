import 'dart:async';
import 'dart:io' show Platform, exit;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:ibiti_guardian/screens/vault/vault_onboarding_screen.dart';
import 'package:ibiti_guardian/screens/vault/vault_unlock_screen.dart';
import 'package:ibiti_guardian/services/account/account_session.dart';
import 'package:ibiti_guardian/services/account/local_data_wipe.dart';
import 'package:ibiti_guardian/services/localization_service.dart';
import 'package:ibiti_guardian/services/vault/ibiti_vault_service.dart';
import 'package:ibiti_guardian/theme/guardian_colors.dart';
import 'package:ibiti_guardian/theme/guardian_text_styles.dart';
import 'package:ibiti_guardian/utils/guardian_logger.dart';

const _log = GuardianLogger('AccountActions');

// ─── Sign out / Delete account ───────────────────────────────────────────────
//
// Sign out: Privy logout, the wallet is forgotten on this phone; the same
// Google account or email opens the same wallet again.
// Delete account: PIN → typed word → everything on this phone is erased and
// the app signs out → an email to info@ibiticoin.com asks IBITI Labs to
// delete the Privy user by hand (that needs the app secret, which never ships
// in the app). Google Play's in-app account deletion requirement.
// ─────────────────────────────────────────────────────────────────────────────

class AccountActions {
  AccountActions._();

  @visibleForTesting
  static Future<void> Function() signOut = AccountSession.signOut;
  @visibleForTesting
  static Future<LocalDataWipeResult> Function() deleteLocalData =
      AccountSession.deleteLocalData;
  @visibleForTesting
  static Future<void> Function() wipeAgain = AccountSession.wipeAgain;
  @visibleForTesting
  static Future<bool> Function(Uri uri) launchEmail = _launchExternal;
  @visibleForTesting
  static Future<void> Function(BuildContext context) closeApp = _closeApp;
  @visibleForTesting
  static WidgetBuilder signInScreen = (_) => const VaultOnboardingPlaceholder();

  @visibleForTesting
  static void resetForTest() {
    signOut = AccountSession.signOut;
    deleteLocalData = AccountSession.deleteLocalData;
    wipeAgain = AccountSession.wipeAgain;
    launchEmail = _launchExternal;
    closeApp = _closeApp;
    signInScreen = (_) => const VaultOnboardingPlaceholder();
  }

  static Future<bool> _launchExternal(Uri uri) async {
    try {
      // launchUrl directly: canLaunchUrl answers false on Android 11+
      // without a <queries> entry for the scheme.
      return await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (e) {
      return false;
    }
  }

  /// After the wipe services still hold the old data in memory; only a new
  /// process starts clean. Android: close and end the process. iOS does not
  /// allow an app to quit itself: back to the sign-in screen.
  static Future<void> _closeApp(BuildContext context) async {
    await wipeAgain();
    if (Platform.isAndroid) {
      // Strongest wipe: Android's own "Clear data" (ends the process too).
      // If the system refuses, close the process ourselves.
      try {
        final cleared = await const MethodChannel('ibiti/app_data')
            .invokeMethod<bool>('clearAll');
        if (cleared == true) return;
      } catch (_) {}
      await SystemNavigator.pop();
      await Future<void>.delayed(const Duration(milliseconds: 400));
      exit(0);
    }
    if (!context.mounted) return;
    Navigator.of(context, rootNavigator: true).pushAndRemoveUntil(
        MaterialPageRoute(builder: signInScreen), (_) => false);
  }

  /// The confirmation word: the translated one or the English DELETE, in
  /// any case, with or without accents.
  static bool matchesDeleteWord(String typed, String word) {
    final value = _normWord(typed);
    if (value.isEmpty) return false;
    return value == _normWord(word) || value == 'delete';
  }

  /// Accented Latin letters count typed with or without the accent
  /// (USUŃ/USUN, XÓA/XOÁ/XOA, LÖSCHEN/LOSCHEN; Turkish İ/ı).
  static const _fold = {
    'a': 'àáâãäåāăąạảấầẩẫậắằẳẵặ',
    'c': 'çćč',
    'd': 'đ',
    'e': 'èéêëēėęěẹẻẽếềểễệ',
    'g': 'ğ',
    'i': 'ìíîïīįỉịı',
    'l': 'ł',
    'n': 'ñń',
    'o': 'òóôõöøōơọỏốồổỗộớờởỡợ',
    's': 'śšş',
    'u': 'ùúûüūůưụủứừửữự',
    'y': 'ýÿỳỵỷỹ',
    'z': 'źżž',
  };

  // Combining accents (U+0300–036F, e.g. the dot of a lower-cased İ) and
  // Devanagari candrabindu/anusvara (हटाएँ and हटाएं are both common).
  static final _marks = RegExp('[\u0300-\u036f\u0901\u0902]');

  static String _normWord(String s) {
    final lower = s
        .trim()
        .toLowerCase()
        .replaceAll(_marks, '')
        .replaceAll(RegExp(r'\s+'), ' ');
    final out = StringBuffer();
    for (final ch in lower.split('')) {
      var base = ch;
      for (final e in _fold.entries) {
        if (e.value.contains(ch)) {
          base = e.key;
          break;
        }
      }
      out.write(base);
    }
    return out.toString();
  }

  /// Settings → Sign out: warning → PIN → sign out → sign-in screen.
  /// With "Also erase this phone's data": the same local wipe as Delete
  /// account (exchange API keys, address book, settings…), without the
  /// deletion email; then the app closes to start clean.
  static Future<void> confirmSignOut(BuildContext context) async {
    final t = LocalizationService.instance;
    var erase = false;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialog) => AlertDialog(
          backgroundColor: GuardianColors.surface,
          title: Text(t.t('accountSignOutTitle', {'default': 'Sign out?'}),
              style: const TextStyle(color: Colors.white)),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  t.t('accountSignOutBody', {
                    'default': 'Your funds stay in the wallet. To get back '
                        'in, sign in with the same Google account or email: '
                        'the same wallet opens.\n\nThe PIN on this phone is '
                        'removed. Set a new one after you sign in.'
                  }),
                  style: const TextStyle(color: Colors.white70, height: 1.4),
                ),
                const SizedBox(height: 8),
                CheckboxListTile(
                  key: const ValueKey('accountSignOutErase'),
                  value: erase,
                  onChanged: (v) => setDialog(() => erase = v ?? false),
                  controlAffinity: ListTileControlAffinity.leading,
                  contentPadding: EdgeInsets.zero,
                  activeColor: GuardianColors.danger,
                  title: Text(
                    t.t('accountSignOutErase',
                        {'default': "Also erase this phone's data"}),
                    style: const TextStyle(color: Colors.white),
                  ),
                  subtitle: Text(
                    t.t('accountSignOutEraseSub', {
                      'default':
                          'Exchange API keys, address book, settings, history'
                    }),
                    style: const TextStyle(color: GuardianColors.textTertiary),
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: Text(t.t('accountCancel', {'default': 'Cancel'}),
                  style: const TextStyle(color: GuardianColors.textSecondary)),
            ),
            FilledButton(
              key: const ValueKey('accountSignOutConfirm'),
              style: FilledButton.styleFrom(
                  backgroundColor: GuardianColors.accent),
              onPressed: () => Navigator.of(ctx).pop(true),
              child: Text(t.t('accountSignOut', {'default': 'Sign out'})),
            ),
          ],
        ),
      ),
    );
    if (ok != true || !context.mounted) return;
    if (!await VaultUnlockScreen.requireAuth(context)) return;
    if (!context.mounted) return;

    final nav = Navigator.of(context, rootNavigator: true);
    final messenger = ScaffoldMessenger.maybeOf(context);
    unawaited(showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => const PopScope(
        canPop: false,
        child: Center(child: CircularProgressIndicator()),
      ),
    ));
    if (erase) {
      LocalDataWipeResult result;
      try {
        result = await deleteLocalData(); // signs out first
      } catch (e) {
        _log.e('Sign out with erase failed', e);
        result = const LocalDataWipeResult(failed: ['wipe']);
      }
      nav.pushAndRemoveUntil(
        MaterialPageRoute(
            builder: (_) => AccountDeletedScreen(email: null, result: result)),
        (_) => false,
      );
      return;
    }
    try {
      await signOut();
    } catch (e) {
      _log.e('Sign out failed', e);
      nav.pop(); // the progress dialog
      messenger?.showSnackBar(SnackBar(
          content: Text(t.t('accountSignOutFailed',
              {'default': 'Could not sign out. Try again.'}))));
      return;
    }
    nav.pushAndRemoveUntil(
        MaterialPageRoute(builder: signInScreen), (_) => false);
  }
}

/// A Settings row that runs an action (the screens' _NavTile opens a page).
class AccountActionTile extends StatelessWidget {
  const AccountActionTile({
    super.key,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
    this.danger = false,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;
  final bool danger;

  @override
  Widget build(BuildContext context) {
    final color = danger ? GuardianColors.danger : GuardianColors.accent;
    return GestureDetector(
      onTap: onTap,
      child: Container(
        margin: const EdgeInsets.only(bottom: 10),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        decoration: BoxDecoration(
          color: GuardianColors.surface,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
              color: danger
                  ? GuardianColors.danger.withOpacity(0.4)
                  : GuardianColors.glassBorder),
        ),
        child: Row(
          children: [
            Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                color: color.withOpacity(0.15),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Icon(icon, size: 20, color: color),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title,
                      style: GuardianTextStyles.bodyPrimary.copyWith(
                          color: danger ? GuardianColors.danger : null)),
                  const SizedBox(height: 2),
                  Text(subtitle,
                      style: GuardianTextStyles.caption
                          .copyWith(color: GuardianColors.textTertiary)),
                ],
              ),
            ),
            const Icon(Icons.chevron_right,
                size: 20, color: GuardianColors.textTertiary),
          ],
        ),
      ),
    );
  }
}

// ─── Delete account: explanation ─────────────────────────────────────────────

class DeleteAccountScreen extends StatefulWidget {
  const DeleteAccountScreen({super.key});

  @override
  State<DeleteAccountScreen> createState() => _DeleteAccountScreenState();
}

class _DeleteAccountScreenState extends State<DeleteAccountScreen> {
  bool _ack = false;
  bool _busy = false;

  Future<void> _start() async {
    if (!await VaultUnlockScreen.requireAuth(context)) return;
    if (!mounted) return;
    final typed = await showDialog<bool>(
      context: context,
      builder: (_) => const _TypeToDeleteDialog(),
    );
    if (typed != true || !mounted) return;

    // The addresses are gone from the vault after the wipe.
    final email = AccountDeletionEmail.fromVault(IBITIVaultService.instance);
    setState(() => _busy = true);
    LocalDataWipeResult result;
    try {
      result = await AccountActions.deleteLocalData();
    } catch (e) {
      _log.e('Local data wipe failed', e);
      result = const LocalDataWipeResult(failed: ['wipe']);
    }
    if (!mounted) return;
    Navigator.of(context, rootNavigator: true).pushAndRemoveUntil(
      MaterialPageRoute(
          builder: (_) => AccountDeletedScreen(email: email, result: result)),
      (_) => false,
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = LocalizationService.instance;
    Widget point(IconData icon, String text) => Padding(
          padding: const EdgeInsets.only(bottom: 14),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(icon, size: 20, color: GuardianColors.textSecondary),
              const SizedBox(width: 12),
              Expanded(
                child: Text(text,
                    style: GuardianTextStyles.bodySecondary
                        .copyWith(height: 1.45)),
              ),
            ],
          ),
        );

    return PopScope(
      canPop: !_busy,
      child: Scaffold(
        backgroundColor: GuardianColors.background,
        appBar: AppBar(
          backgroundColor: GuardianColors.background,
          surfaceTintColor: Colors.transparent,
          title: Text(t.t('accountDelete', {'default': 'Delete account'}),
              style: GuardianTextStyles.headline),
        ),
        body: _busy
            ? Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const CircularProgressIndicator(),
                    const SizedBox(height: 16),
                    Text(
                        t.t('accountDeleteWorking',
                            {'default': 'Erasing data…'}),
                        style: GuardianTextStyles.bodySecondary),
                  ],
                ),
              )
            : SingleChildScrollView(
                padding: EdgeInsets.fromLTRB(
                    16, 16, 16, MediaQuery.of(context).padding.bottom + 24),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Container(
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(
                        color: GuardianColors.danger.withOpacity(0.12),
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(color: GuardianColors.danger),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              const Icon(Icons.warning_amber_rounded,
                                  color: GuardianColors.danger),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Text(
                                  t.t('accountDeleteFundsTitle', {
                                    'default': 'First, move all your funds out'
                                  }),
                                  style: GuardianTextStyles.bodyPrimary
                                      .copyWith(
                                          color: GuardianColors.danger,
                                          fontWeight: FontWeight.w700),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          Text(
                            t.t('accountDeleteFundsBody', {
                              'default': 'After your sign-in account is '
                                  'deleted, the wallet cannot be restored. '
                                  'Anything left in it is lost. Nobody, '
                                  'including IBITI Labs, can get it back.'
                            }),
                            style: GuardianTextStyles.bodySecondary
                                .copyWith(height: 1.45),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 24),
                    Text(
                      t.t('accountDeleteWhatTitle',
                          {'default': 'What happens'}),
                      style: GuardianTextStyles.titleMedium,
                    ),
                    const SizedBox(height: 14),
                    point(
                        Icons.phone_android,
                        t.t('accountDeletePhone', {
                          'default': 'On this phone, all app data is erased '
                              'right away: settings, PIN, address book, '
                              'history, exchange API keys, AI memory and '
                              'dApp connections.'
                        })),
                    point(
                        Icons.mail_outline,
                        t.t('accountDeletePrivy', {
                          'default': 'Then an email to IBITI Labs opens with '
                              'your wallet address. Send it from the email '
                              'you sign in with, and we delete your sign-in '
                              'account within 30 days.'
                        })),
                    point(
                        Icons.link,
                        t.t('accountDeleteChain', {
                          'default': 'Blockchain transactions are public and '
                              'permanent. Nobody can delete them.'
                        })),
                    point(
                        Icons.currency_exchange,
                        t.t('accountDeleteExchanges', {
                          'default': 'Exchange accounts are separate. Delete '
                              'them, or their API keys, on the exchange '
                              'itself.'
                        })),
                    point(
                        Icons.logout,
                        t.t('accountDeleteOnlyPhone', {
                          'default': 'Only want to leave this phone? Use '
                              'Sign out: your wallet stays and you can sign '
                              'in again.'
                        })),
                    const SizedBox(height: 8),
                    CheckboxListTile(
                      key: const ValueKey('accountDeleteAck'),
                      value: _ack,
                      onChanged: (v) => setState(() => _ack = v ?? false),
                      controlAffinity: ListTileControlAffinity.leading,
                      contentPadding: EdgeInsets.zero,
                      activeColor: GuardianColors.danger,
                      title: Text(
                        t.t('accountDeleteAck', {
                          'default': 'I understand that funds left in the '
                              'wallet will be lost'
                        }),
                        style: GuardianTextStyles.bodyPrimary,
                      ),
                    ),
                    const SizedBox(height: 16),
                    FilledButton(
                      key: const ValueKey('accountDeleteStart'),
                      style: FilledButton.styleFrom(
                        backgroundColor: GuardianColors.danger,
                        disabledBackgroundColor:
                            GuardianColors.danger.withOpacity(0.3),
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12)),
                      ),
                      onPressed: _ack ? _start : null,
                      child: Text(
                          t.t('accountDelete', {'default': 'Delete account'}),
                          style: const TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.bold)),
                    ),
                  ],
                ),
              ),
      ),
    );
  }
}

/// "Type DELETE to confirm" (the word is translated; DELETE always works).
class _TypeToDeleteDialog extends StatefulWidget {
  const _TypeToDeleteDialog();

  @override
  State<_TypeToDeleteDialog> createState() => _TypeToDeleteDialogState();
}

class _TypeToDeleteDialogState extends State<_TypeToDeleteDialog> {
  final _controller = TextEditingController();
  bool _matches = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = LocalizationService.instance;
    final word = t.t('accountDeleteTypeWord', {'default': 'DELETE'});
    return AlertDialog(
      backgroundColor: GuardianColors.surface,
      title: Text(
          t.t('accountDeleteTypeTitle', {'default': 'Confirm deletion'}),
          style: const TextStyle(color: Colors.white)),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            t.t('accountDeleteTypeBody', {
              'word': word,
              'default':
                  'Type {word} to delete your account. This cannot be undone.'
            }),
            style: const TextStyle(color: Colors.white70, height: 1.4),
          ),
          const SizedBox(height: 14),
          TextField(
            key: const ValueKey('accountDeleteTypeField'),
            controller: _controller,
            autofocus: true,
            autocorrect: false,
            enableSuggestions: false,
            textCapitalization: TextCapitalization.characters,
            style: const TextStyle(color: Colors.white),
            decoration: InputDecoration(
              hintText: word,
              hintStyle: const TextStyle(color: GuardianColors.textTertiary),
            ),
            onChanged: (v) => setState(
                () => _matches = AccountActions.matchesDeleteWord(v, word)),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: Text(t.t('accountCancel', {'default': 'Cancel'}),
              style: const TextStyle(color: GuardianColors.textSecondary)),
        ),
        FilledButton(
          key: const ValueKey('accountDeleteConfirm'),
          style: FilledButton.styleFrom(
              backgroundColor: GuardianColors.danger,
              disabledBackgroundColor: GuardianColors.danger.withOpacity(0.3)),
          onPressed: _matches ? () => Navigator.of(context).pop(true) : null,
          child: Text(t.t('accountDeleteConfirm', {'default': 'Delete'}),
              style: const TextStyle(color: Colors.white)),
        ),
      ],
    );
  }
}

// ─── Delete account: done on the phone, the email is the last step ──────────

class AccountDeletedScreen extends StatefulWidget {
  const AccountDeletedScreen(
      {super.key, required this.email, required this.result});

  /// The deletion request; null after "Sign out + erase this phone" (the
  /// account stays, nothing to send).
  final AccountDeletionEmail? email;
  final LocalDataWipeResult result;

  @override
  State<AccountDeletedScreen> createState() => _AccountDeletedScreenState();
}

class _AccountDeletedScreenState extends State<AccountDeletedScreen> {
  late final AppLifecycleListener _lifecycle;
  bool _closing = false;

  @override
  void initState() {
    super.initState();
    // Services still running may write again; erase on every trip to the
    // background (the mail app opening is one).
    _lifecycle = AppLifecycleListener(onHide: () {
      unawaited(AccountActions.wipeAgain());
    });
    if (widget.email != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _sendEmail());
    }
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
  }

  Future<void> _sendEmail() async {
    final email = widget.email;
    if (email == null) return;
    final t = LocalizationService.instance;
    if (await AccountActions.launchEmail(email.uri(t))) return;
    await Clipboard.setData(ClipboardData(text: email.plainText(t)));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      duration: const Duration(seconds: 6),
      content: Text(t.t('accountDeletedNoMail', {
        'email': AccountDeletionEmail.address,
        'default': 'No email app opened. The request is copied: send it to '
            '{email}.'
      })),
    ));
  }

  Future<void> _close() async {
    if (_closing) return;
    setState(() => _closing = true);
    await AccountActions.closeApp(context);
  }

  @override
  Widget build(BuildContext context) {
    final t = LocalizationService.instance;
    final clean = widget.result.clean;
    final email = widget.email;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _close();
      },
      child: Scaffold(
        backgroundColor: GuardianColors.background,
        body: SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 32, 20, 24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Icon(clean ? Icons.check_circle_outline : Icons.error_outline,
                    size: 56,
                    color: clean
                        ? GuardianColors.success
                        : GuardianColors.warning),
                const SizedBox(height: 16),
                Text(
                  t.t('accountDeletedTitle',
                      {'default': 'Data erased from this phone'}),
                  textAlign: TextAlign.center,
                  style: GuardianTextStyles.titleLarge,
                ),
                if (email == null) ...[
                  const SizedBox(height: 12),
                  Text(
                    t.t('accountSignedOutErased', {
                      'default': 'You are signed out. To use the wallet '
                          'again, sign in with the same Google account or '
                          'email.'
                    }),
                    textAlign: TextAlign.center,
                    style:
                        GuardianTextStyles.bodySecondary.copyWith(height: 1.4),
                  ),
                ],
                if (!clean) ...[
                  const SizedBox(height: 12),
                  Text(
                    t.t('accountDeletedPartial', {
                      'default': 'Some data could not be erased. To finish, '
                          'clear the app data in phone settings: Apps → '
                          'IBITI Guardian → Storage → Clear data.'
                    }),
                    key: const ValueKey('accountDeletedPartial'),
                    textAlign: TextAlign.center,
                    style: GuardianTextStyles.bodySecondary
                        .copyWith(color: GuardianColors.warning, height: 1.4),
                  ),
                ],
                const SizedBox(height: 28),
                if (email != null) ...[
                  Container(
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: GuardianColors.surface,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: GuardianColors.glassBorder),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          t.t('accountDeletedEmailTitle',
                              {'default': 'Last step: send the email'}),
                          style: GuardianTextStyles.titleMedium,
                        ),
                        const SizedBox(height: 8),
                        Text(
                          t.t('accountDeletedEmailBody', {
                            'default': 'Send it from the email you sign in '
                                'with. We delete your sign-in account within '
                                '30 days. Never put your seed phrase, private '
                                'key or PIN in the email.'
                          }),
                          style: GuardianTextStyles.bodySecondary
                              .copyWith(height: 1.45),
                        ),
                        const SizedBox(height: 12),
                        SelectableText(
                          [
                            AccountDeletionEmail.address,
                            AccountDeletionEmail.subject,
                            ...email.walletLines,
                          ].join('\n'),
                          style: GuardianTextStyles.mono.copyWith(
                              color: GuardianColors.textSecondary,
                              fontSize: 12),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 20),
                  FilledButton.icon(
                    key: const ValueKey('accountDeletedSend'),
                    style: FilledButton.styleFrom(
                      backgroundColor: GuardianColors.accent,
                      padding: const EdgeInsets.symmetric(vertical: 14),
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12)),
                    ),
                    onPressed: _sendEmail,
                    icon: const Icon(Icons.mail_outline, color: Colors.white),
                    label: Text(
                        t.t('accountDeletedSend', {'default': 'Send email'}),
                        style: const TextStyle(
                            color: Colors.white, fontWeight: FontWeight.bold)),
                  ),
                  const SizedBox(height: 12),
                ],
                OutlinedButton(
                  key: const ValueKey('accountDeletedClose'),
                  style: OutlinedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    side: const BorderSide(color: GuardianColors.glassBorder),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12)),
                  ),
                  onPressed: _closing ? null : _close,
                  child: Text(
                      t.t('accountDeletedClose', {'default': 'Close app'}),
                      style:
                          const TextStyle(color: GuardianColors.textPrimary)),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
