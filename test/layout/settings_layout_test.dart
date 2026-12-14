// Menu / Settings sub-screens (opened by tapping their row, as the user
// does: AI settings, language, notifications, sounds, dApp browser,
// security, updates, About), the primary sign-in sheet, Sign out and
// Delete account (confirmation, explanation, typed word, done screen —
// nothing is really signed out or erased), PIN setup, the vault unlock
// screen and the first-start language choice — at every phone / tablet
// size, with system bar insets and the system font at 100 % and 130 %.
//
// Run: flutter test test/layout/settings_layout_test.dart
// Survey (all cases, report only):
//   flutter test test/layout/settings_layout_test.dart --dart-define=LAYOUT_SURVEY=true
// Report: build/layout_report/settings.md

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ibiti_guardian/screens/settings/account_actions.dart';
import 'package:ibiti_guardian/screens/settings/language_selection_screen.dart';
import 'package:ibiti_guardian/screens/settings/pin_setup_screen.dart';
import 'package:ibiti_guardian/screens/settings/settings_screen.dart';
import 'package:ibiti_guardian/screens/vault/vault_unlock_screen.dart';
import 'package:ibiti_guardian/services/account/account_session.dart';
import 'package:ibiti_guardian/services/account/local_data_wipe.dart';

import 'layout_fixtures.dart';
import 'layout_harness.dart';

/// Sign out / Delete account never act for real here: every step that
/// would sign out, erase, open the mail app or close the app is a no-op.
/// The mail app "opens" (no clipboard copy and snackbar).
Future<void> _fakeAccount() async {
  await fakeWalletState();
  AccountActions.signOut = () async {};
  AccountActions.deleteLocalData = () async => const LocalDataWipeResult();
  AccountActions.wipeAgain = () async {};
  AccountActions.launchEmail = (_) async => true;
  AccountActions.closeApp = (_) async {};
  AccountActions.signInScreen = (_) => const Scaffold();
}

Future<void> _resetAccount() async {
  AccountActions.resetForTest();
  await resetWalletState();
}

LayoutScreen _account(String id, String title,
        {Widget Function()? build,
        required Future<void> Function(WidgetTester, BuildContext) open}) =>
    LayoutScreen(
      id: id,
      title: title,
      setUp: _fakeAccount,
      tearDown: _resetAccount,
      build: build,
      open: open,
    );

/// The done screen after a wipe in which some data could not be erased
/// (its longest text): [email] null after Sign out + erase.
Widget _deleted(AccountDeletionEmail? email) => AccountDeletedScreen(
      email: email,
      result: const LocalDataWipeResult(failed: ['webStorage']),
    );

/// A settings row ([key] is its title) tapped on the Settings screen.
LayoutScreen _row(String id, String key, {String? cannotPump}) => LayoutScreen(
      id: 'settings_$id',
      title: 'Settings → row $key',
      setUp: fakeWalletState,
      tearDown: resetWalletState,
      build: () => const SettingsScreen(),
      open: (tester, home) => tapText(tester, tr(key)),
      cannotPump: cannotPump,
    );

void main() {
  layoutSuite(
    'settings',
    [
      _row('ai', 'settingsNeuralOperator'),
      _row('language', 'settingsLanguage'),
      _row('notifications', 'settingsNotifications'),
      _row('sounds', 'settingsSound'),
      _row('dapp_browser', 'scrDappBrowserTitle'),
      _row('security', 'settingsSecurity'),
      _row('updates', 'settingsUpdateTitle'),
      _row('about', 'settingsAboutTitle'),
      LayoutScreen(
        id: 'settings_biometric_primary',
        title: 'Settings → Security → biometrics switch on → «Primary '
            'sign-in method» sheet',
        setUp: fakeWalletState,
        tearDown: resetWalletState,
        build: () => const SettingsScreen(),
        open: (tester, home) async {
          await tapText(tester, tr('settingsSecurity'));
          await settleFrames(tester);
          // The switch in the «Biometrics» row (off: turning it on asks
          // which sign-in comes first).
          await tapFound(
              tester,
              find.descendant(
                  of: find.ancestor(
                      of: find.text(tr('settingsSecBiometricSub')),
                      matching: find.byType(Row)),
                  matching: find.byType(Switch)));
          await expectShown(tester, tr('scrSettingsPrimaryLogin'));
          await scrollAllToStart(tester);
        },
      ),
      _account(
        'sign_out_confirm',
        'Settings → Sign out → confirmation (AccountActions.confirmSignOut)',
        build: () => const SettingsScreen(),
        open: (tester, home) async {
          await tapText(tester, tr('accountSignOut'));
          await expectShown(tester, tr('accountSignOutTitle'));
          await scrollAllToStart(tester);
        },
      ),
      _account('delete_account', 'DeleteAccountScreen (pushed)',
          open: pushPage(() => const DeleteAccountScreen())),
      _account(
        'delete_account_type',
        'DeleteAccountScreen → checkbox → Delete account → type-to-delete '
            'dialog (no PIN set: straight to it)',
        open: (tester, home) async {
          await pushPage(() => const DeleteAccountScreen())(tester, home);
          await settleFrames(tester);
          await tapFound(
              tester, find.byKey(const ValueKey('accountDeleteAck')));
          await tapFound(
              tester, find.byKey(const ValueKey('accountDeleteStart')));
          await expectShown(tester, tr('accountDeleteTypeTitle'));
          await scrollAllToStart(tester);
        },
      ),
      _account('account_deleted',
          'AccountDeletedScreen (Delete account done, some data left)',
          open: pushPage(() => _deleted(const AccountDeletionEmail(
              evmAddresses: [kTestWallet], solanaAddress: kTestSolana)))),
      _account('account_signed_out_erased',
          'AccountDeletedScreen (Sign out + erase done, some data left)',
          open: pushPage(() => _deleted(null))),
      LayoutScreen(
        id: 'pin_setup',
        title: 'PinSetupScreen (pushed)',
        setUp: fakeWalletState,
        tearDown: resetWalletState,
        open: pushPage(() => const PinSetupScreen()),
      ),
      LayoutScreen(
        id: 'vault_unlock',
        title: 'VaultUnlockScreen (app start, PIN entry)',
        setUp: fakeWalletState,
        tearDown: resetWalletState,
        build: () => const VaultUnlockScreen(),
      ),
      LayoutScreen(
        id: 'language_first_start',
        title: 'LanguageSelectionScreen (first start)',
        setUp: fakeWalletState,
        tearDown: resetWalletState,
        build: () => const LanguageSelectionScreen(),
      ),
    ],
    warmUp: warmUpWallet,
  );
}
