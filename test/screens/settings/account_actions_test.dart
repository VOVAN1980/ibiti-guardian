// Settings → Sign out and Settings → Security → Delete account.
//
// Sign out: warning (funds stay; same Google/email restores) → PIN → sign out
// → the sign-in screen. Cancel or a closed PIN screen keeps the account.
// Delete account: explanation → checkbox → PIN → typed word → local wipe →
// the "done" screen, which opens the deletion email and closes the app.
//
// The PIN screen is the real VaultUnlockScreen (a correct PIN pops it with
// true, as its _unlockAndGo does in the modal mode). Sign-out, the wipe, the
// mail app and closing the app are replaced through AccountActions' test
// hooks.
//
// Run: flutter test test/screens/settings/account_actions_test.dart

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ibiti_guardian/screens/settings/account_actions.dart';
import 'package:ibiti_guardian/screens/settings/settings_screen.dart';
import 'package:ibiti_guardian/screens/vault/vault_unlock_screen.dart';
import 'package:ibiti_guardian/services/account/account_session.dart';
import 'package:ibiti_guardian/services/account/local_data_wipe.dart';
import 'package:ibiti_guardian/services/localization_service.dart';
import 'package:ibiti_guardian/services/vault/ibiti_vault_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/i18n_test_strings.dart';

const _wallet = '0x7777777777777777777777777777777777777777';
const _sol = 'So11111111111111111111111111111111111111112';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final vault = IBITIVaultService.instance;
  final t = LocalizationService.instance;
  final signOutTile = find.byKey(const ValueKey('settingsSignOut'));
  final deleteTile = find.byKey(const ValueKey('settingsDeleteAccount'));

  late List<String> calls;
  late List<Uri> mails;
  late bool mailAppOpens;
  late String? clipboard;

  setUp(() {
    loadTestStrings();
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    vault.setVaultCreatedForTest(evmAddress: _wallet, solanaAddress: _sol);
    calls = [];
    mails = [];
    mailAppOpens = true;
    clipboard = null;
    AccountActions.signOut = () async => calls.add('signOut');
    AccountActions.deleteLocalData = () async {
      calls.add('wipe');
      return const LocalDataWipeResult();
    };
    AccountActions.wipeAgain = () async => calls.add('wipeAgain');
    AccountActions.launchEmail = (uri) async {
      mails.add(uri);
      return mailAppOpens;
    };
    AccountActions.closeApp = (_) async => calls.add('closeApp');
    AccountActions.signInScreen =
        (_) => const Scaffold(body: Text('SIGN-IN SCREEN'));
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        clipboard = (call.arguments as Map)['text'] as String?;
      }
      return null;
    });
  });

  tearDown(() {
    AccountActions.resetForTest();
    vault.setVaultCreatedForTest(evmAddress: '');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null);
  });

  /// Tall enough that the whole Settings list is built.
  void tallScreen(WidgetTester tester) {
    tester.view.physicalSize = const Size(1200, 4000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
  }

  Future<void> openSettings(WidgetTester tester) async {
    tallScreen(tester);
    await tester.pumpWidget(const MaterialApp(home: SettingsScreen()));
    await tester.pumpAndSettle();
  }

  /// The PIN screen answers: true = the right PIN, false = closed.
  Future<void> answerPin(WidgetTester tester, bool ok) async {
    final pinScreen = find.byType(VaultUnlockScreen);
    expect(pinScreen, findsOneWidget);
    Navigator.of(tester.element(pinScreen)).pop(ok);
    await tester.pumpAndSettle();
  }

  group('typed word', () {
    test('the translated word or DELETE, any case, accents optional', () {
      bool m(String typed, String word) =>
          AccountActions.matchesDeleteWord(typed, word);
      expect(m('DELETE', 'УДАЛИТЬ'), isTrue);
      expect(m(' delete ', 'УДАЛИТЬ'), isTrue);
      expect(m('удалить', 'УДАЛИТЬ'), isTrue);
      expect(m('sil', 'SİL'), isTrue, reason: 'Turkish dotted İ');
      expect(m('SIL', 'SİL'), isTrue);
      expect(m('usun', 'USUŃ'), isTrue);
      expect(m('xoá', 'XÓA'), isTrue, reason: 'both Vietnamese spellings');
      expect(m('xoa', 'XÓA'), isTrue);
      expect(m('loschen', 'LÖSCHEN'), isTrue);
      expect(m('हटाएँ', 'हटाएं'), isTrue);
      expect(m('削除', '削除'), isTrue);

      expect(m('', 'DELETE'), isFalse);
      expect(m('DELET', 'DELETE'), isFalse);
      expect(m('УДАЛИ', 'УДАЛИТЬ'), isFalse);
      expect(m('yes', 'DELETE'), isFalse);
    });

    test('every language has a word its own users can type', () {
      // DELETE always works; the translated word must not be empty.
      expect(t.t('accountDeleteTypeWord'), isNotEmpty);
      expect(t.t('accountDeleteTypeWord'), isNot('accountDeleteTypeWord'));
    });
  });

  group('Sign out', () {
    testWidgets('shown only while a wallet is signed in', (tester) async {
      await openSettings(tester);
      expect(signOutTile, findsOneWidget);
      expect(find.text(t.t('accountSignOutSub')), findsOneWidget);

      vault.setVaultCreatedForTest(evmAddress: '');
      await tester.pumpWidget(const SizedBox()); // open Settings anew
      await tester.pumpWidget(const MaterialApp(home: SettingsScreen()));
      await tester.pumpAndSettle();
      expect(signOutTile, findsNothing);
    });

    testWidgets('the warning says funds stay; Cancel keeps the account',
        (tester) async {
      await openSettings(tester);
      await tester.tap(signOutTile);
      await tester.pumpAndSettle();

      expect(find.text(t.t('accountSignOutTitle')), findsOneWidget);
      final body = t.t('accountSignOutBody');
      expect(find.text(body), findsOneWidget);
      expect(body, contains('funds stay in the wallet'));
      expect(body, contains('same Google account or email'));

      await tester.tap(find.text(t.t('accountCancel')));
      await tester.pumpAndSettle();
      expect(calls, isEmpty);
      expect(find.byType(VaultUnlockScreen), findsNothing);
      expect(signOutTile, findsOneWidget);
    });

    testWidgets('no PIN set: signs out and opens the sign-in screen',
        (tester) async {
      await openSettings(tester);
      await tester.tap(signOutTile);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('accountSignOutConfirm')));
      await tester.pumpAndSettle();

      expect(calls, ['signOut']);
      expect(find.text('SIGN-IN SCREEN'), findsOneWidget);
      expect(find.byType(SettingsScreen), findsNothing,
          reason: 'nothing to go back to');
    });

    testWidgets(
        'PIN set: a closed PIN screen keeps the account; the right '
        'PIN signs out', (tester) async {
      await vault.setPinEnabled(true);
      await openSettings(tester);

      await tester.tap(signOutTile);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('accountSignOutConfirm')));
      await tester.pumpAndSettle();
      await answerPin(tester, false);
      expect(calls, isEmpty);
      expect(find.text('SIGN-IN SCREEN'), findsNothing);

      await tester.tap(signOutTile);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('accountSignOutConfirm')));
      await tester.pumpAndSettle();
      await answerPin(tester, true);
      expect(calls, ['signOut']);
      expect(find.text('SIGN-IN SCREEN'), findsOneWidget);
    });

    testWidgets('a failed sign-out says so and stays', (tester) async {
      AccountActions.signOut = () async => throw Exception('storage');
      await openSettings(tester);
      await tester.tap(signOutTile);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('accountSignOutConfirm')));
      await tester.pumpAndSettle();

      expect(find.text(t.t('accountSignOutFailed')), findsOneWidget);
      expect(find.text('SIGN-IN SCREEN'), findsNothing);
      expect(find.byType(CircularProgressIndicator), findsNothing);
    });

    testWidgets(
        '"Also erase this phone\'s data": the local wipe (which signs out), '
        'no deletion email, then the app closes', (tester) async {
      await openSettings(tester);
      await tester.tap(signOutTile);
      await tester.pumpAndSettle();
      expect(find.text(t.t('accountSignOutEraseSub')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('accountSignOutErase')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('accountSignOutConfirm')));
      await tester.pumpAndSettle();

      expect(calls, ['wipe'], reason: 'the wipe signs out itself');
      expect(find.byType(AccountDeletedScreen), findsOneWidget);
      expect(find.text(t.t('accountSignedOutErased')), findsOneWidget);
      expect(mails, isEmpty, reason: 'the account stays: nothing to send');
      expect(find.byKey(const ValueKey('accountDeletedSend')), findsNothing);

      await tester.tap(find.byKey(const ValueKey('accountDeletedClose')));
      await tester.pumpAndSettle();
      expect(calls, ['wipe', 'closeApp']);
    });
  });

  group('Delete account', () {
    final startButton = find.byKey(const ValueKey('accountDeleteStart'));
    final confirmButton = find.byKey(const ValueKey('accountDeleteConfirm'));

    Future<void> openDeleteScreen(WidgetTester tester) async {
      tallScreen(tester);
      await tester.pumpWidget(const MaterialApp(home: DeleteAccountScreen()));
      await tester.pumpAndSettle();
    }

    bool enabled(WidgetTester tester, Finder button) =>
        tester.widget<ButtonStyleButton>(button).onPressed != null;

    testWidgets('Settings → Security has it', (tester) async {
      await openSettings(tester);
      await tester.tap(find.text(t.t('settingsSecurity')));
      await tester.pumpAndSettle();
      expect(deleteTile, findsOneWidget);

      await tester.tap(deleteTile);
      await tester.pumpAndSettle();
      expect(find.byType(DeleteAccountScreen), findsOneWidget);
    });

    testWidgets('explains funds, chain, exchanges; waits for the checkbox',
        (tester) async {
      await openDeleteScreen(tester);
      for (final key in [
        'accountDeleteFundsTitle',
        'accountDeleteFundsBody',
        'accountDeletePhone',
        'accountDeletePrivy',
        'accountDeleteChain',
        'accountDeleteExchanges',
        'accountDeleteOnlyPhone',
      ]) {
        expect(find.text(t.t(key)), findsOneWidget, reason: key);
      }
      expect(enabled(tester, startButton), isFalse);

      await tester.tap(find.byKey(const ValueKey('accountDeleteAck')));
      await tester.pumpAndSettle();
      expect(enabled(tester, startButton), isTrue);
    });

    testWidgets(
        'typed word → local wipe → done screen; the email opens with the '
        'wallet address', (tester) async {
      await openDeleteScreen(tester);
      await tester.tap(find.byKey(const ValueKey('accountDeleteAck')));
      await tester.pumpAndSettle();
      await tester.tap(startButton);
      await tester.pumpAndSettle();

      // No PIN set: straight to the typed word.
      final field = find.byKey(const ValueKey('accountDeleteTypeField'));
      expect(field, findsOneWidget);
      expect(enabled(tester, confirmButton), isFalse);
      await tester.enterText(field, 'DELET');
      await tester.pump();
      expect(enabled(tester, confirmButton), isFalse);
      await tester.enterText(field, t.t('accountDeleteTypeWord'));
      await tester.pump();
      expect(enabled(tester, confirmButton), isTrue);

      await tester.tap(confirmButton);
      await tester.pumpAndSettle();

      expect(calls, ['wipe']);
      expect(find.byType(AccountDeletedScreen), findsOneWidget);
      expect(find.byType(DeleteAccountScreen), findsNothing);
      expect(find.text(t.t('accountDeletedTitle')), findsOneWidget);
      expect(find.byKey(const ValueKey('accountDeletedPartial')), findsNothing);

      expect(mails, hasLength(1), reason: 'opened right away');
      final mail = mails.single.toString();
      expect(mail, startsWith('mailto:${AccountDeletionEmail.address}'));
      expect(Uri.decodeComponent(mail), contains(_wallet));
      expect(Uri.decodeComponent(mail), contains(_sol));
    });

    testWidgets('Cancel in the typed-word dialog erases nothing',
        (tester) async {
      await openDeleteScreen(tester);
      await tester.tap(find.byKey(const ValueKey('accountDeleteAck')));
      await tester.pumpAndSettle();
      await tester.tap(startButton);
      await tester.pumpAndSettle();
      await tester.tap(find.text(t.t('accountCancel')));
      await tester.pumpAndSettle();

      expect(calls, isEmpty);
      expect(find.byType(DeleteAccountScreen), findsOneWidget);
    });

    testWidgets('PIN set: a closed PIN screen erases nothing', (tester) async {
      await vault.setPinEnabled(true);
      await openDeleteScreen(tester);
      await tester.tap(find.byKey(const ValueKey('accountDeleteAck')));
      await tester.pumpAndSettle();
      await tester.tap(startButton);
      await tester.pumpAndSettle();

      await answerPin(tester, false);
      expect(
          find.byKey(const ValueKey('accountDeleteTypeField')), findsNothing);
      expect(calls, isEmpty);

      await tester.tap(startButton);
      await tester.pumpAndSettle();
      await answerPin(tester, true);
      expect(
          find.byKey(const ValueKey('accountDeleteTypeField')), findsOneWidget);
    });
  });

  group('Done screen', () {
    Future<void> openDone(WidgetTester tester,
        {LocalDataWipeResult result = const LocalDataWipeResult()}) async {
      tallScreen(tester);
      await tester.pumpWidget(MaterialApp(
        home: AccountDeletedScreen(
          email: const AccountDeletionEmail(evmAddresses: [_wallet]),
          result: result,
        ),
      ));
      await tester.pumpAndSettle();
    }

    testWidgets('something left: tells how to finish in phone settings',
        (tester) async {
      await openDone(tester,
          result: const LocalDataWipeResult(failed: ['webStorage']));
      expect(
          find.byKey(const ValueKey('accountDeletedPartial')), findsOneWidget);
      expect(find.text(t.t('accountDeletedPartial')), findsOneWidget);
    });

    testWidgets('no mail app: the request is copied and the address shown',
        (tester) async {
      mailAppOpens = false;
      await openDone(tester);

      expect(clipboard, contains(AccountDeletionEmail.address));
      expect(clipboard, contains(AccountDeletionEmail.subject));
      expect(clipboard, contains(_wallet));
      expect(
          find.text(t.t(
              'accountDeletedNoMail', {'email': AccountDeletionEmail.address})),
          findsOneWidget);
    });

    testWidgets('Send email opens it again; Close app and Back close the app',
        (tester) async {
      await openDone(tester);
      expect(mails, hasLength(1));
      await tester.tap(find.byKey(const ValueKey('accountDeletedSend')));
      await tester.pumpAndSettle();
      expect(mails, hasLength(2));

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(calls, ['closeApp'], reason: 'Back closes the app too');
      expect(find.byType(AccountDeletedScreen), findsOneWidget);
    });

    testWidgets('Close app button', (tester) async {
      await openDone(tester);
      await tester.tap(find.byKey(const ValueKey('accountDeletedClose')));
      await tester.pumpAndSettle();
      expect(calls, ['closeApp']);
    });

    testWidgets('going to the background (the mail app) erases again',
        (tester) async {
      final binding = tester.binding;
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      addTearDown(() {
        binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      });
      await openDone(tester);

      binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      await tester.pump();
      expect(calls, contains('wipeAgain'));
      binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    });
  });
}
