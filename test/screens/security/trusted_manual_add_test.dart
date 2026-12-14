// Trusted addresses → «Add» → «Enter an address»: the owner types (pastes,
// scans) an address and names it. The form refuses an empty name, text that
// is not a wallet address, an address already trusted and one on the scam
// list; a good address comes back to the screen, which then asks the PIN.
//
// Also: contacts the app named itself in an English build ("Recent 0x3471")
// show in the app language, and payment links give their bare address.
//
// Run: flutter test test/screens/security/trusted_manual_add_test.dart

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ibiti_guardian/screens/security/trusted_addresses_screen.dart';
import 'package:ibiti_guardian/screens/vault/vault_unlock_screen.dart';
import 'package:ibiti_guardian/services/localization_service.dart';
import 'package:ibiti_guardian/services/policy/policy_profile_store.dart';
import 'package:ibiti_guardian/services/threat_intelligence_service.dart';
import 'package:ibiti_guardian/services/vault/ibiti_vault_service.dart';
import 'package:ibiti_guardian/services/wallet/address_book_service.dart';
import 'package:ibiti_guardian/utils/address_key.dart';
import 'package:ibiti_guardian/widgets/address_qr_scanner.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/i18n_test_strings.dart';

const _evm = '0x5555555555555555555555555555555555555555';
const _tron = 'TJYeasTPa6gpEEfYqFQDzaVdUgXqpLGb3G';
const _own = '0x7777777777777777777777777777777777777777';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final t = LocalizationService.instance;

  late List<String> checked;
  String? clipboard;

  setUpAll(() => SharedPreferences.setMockInitialValues({}));

  setUp(() {
    loadTestStrings(appLang: 'ru');
    checked = [];
    clipboard = null;
    TrustedAddressesScreen.threatCheck = (address) async {
      checked.add(address);
      return null;
    };
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.getData') return {'text': clipboard};
      return null;
    });
  });

  tearDown(() async {
    for (final a in [...PolicyProfileStore.instance.current.trustedAddresses]) {
      await PolicyProfileStore.instance.removeTrustedAddress(a);
    }
  });

  /// Opens the form; the returned list gets what the form hands back.
  Future<List<AddressEntry?>> openForm(WidgetTester tester) async {
    final result = <AddressEntry?>[];
    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (context) => Scaffold(
          body: Center(
            child: ElevatedButton(
              onPressed: () async => result.add(
                  await showModalBottomSheet<AddressEntry>(
                      context: context,
                      isScrollControlled: true,
                      builder: (_) => const ManualTrustedAddressSheet())),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    return result;
  }

  Future<void> fill(WidgetTester tester, String name, String address) async {
    await tester.enterText(find.byType(TextField).at(0), name);
    await tester.enterText(find.byType(TextField).at(1), address);
  }

  Future<void> save(WidgetTester tester) async {
    await tester.tap(find.text(t.t('trustedAddressesSaveWithPin')));
    await tester.pumpAndSettle();
  }

  testWidgets('a named wallet address comes back, after the scam check',
      (tester) async {
    final result = await openForm(tester);
    await fill(tester, 'Мой MetaMask', '  $_evm ');
    await save(tester);
    expect(result, hasLength(1));
    expect(result.single!.label, 'Мой MetaMask');
    expect(result.single!.address, _evm);
    expect(checked, [_evm]);
  });

  testWidgets('a Tron address is accepted too', (tester) async {
    final result = await openForm(tester);
    await fill(tester, 'Биржа', _tron);
    await save(tester);
    expect(result.single!.address, _tron);
  });

  testWidgets('empty name and a wrong address: both explained, nothing back',
      (tester) async {
    final result = await openForm(tester);
    await fill(tester, '   ', '0x123');
    await save(tester);
    expect(find.text(t.t('trustedAddressesNameRequired')), findsOneWidget);
    expect(find.text(t.t('trustedAddressesBadAddress')), findsOneWidget);
    expect(result, isEmpty);
    expect(checked, isEmpty);
    // Typing again clears the message.
    await tester.enterText(find.byType(TextField).at(1), _evm);
    await tester.pump();
    expect(find.text(t.t('trustedAddressesBadAddress')), findsNothing);
  });

  testWidgets('an address already trusted is not added twice', (tester) async {
    await PolicyProfileStore.instance.addTrustedAddress(_evm);
    final result = await openForm(tester);
    await fill(tester, 'Ещё раз', _evm.toUpperCase().replaceFirst('0X', '0x'));
    await save(tester);
    expect(find.text(t.t('trustedAddressesAlready')), findsOneWidget);
    expect(result, isEmpty);
  });

  testWidgets('an address on the scam list is refused', (tester) async {
    TrustedAddressesScreen.threatCheck = (address) async => ThreatRecord(
          chainId: 56,
          address: address,
          label: 'GoPlus: phishing',
          category: ThreatCategory.phishingContract,
          reasonKey: 'threatReasonFeed',
          baseRiskWeight: 100,
        );
    final result = await openForm(tester);
    await fill(tester, 'Подарок', _evm);
    await save(tester);
    expect(find.text(t.t('trustedAddressesScam')), findsOneWidget);
    expect(result, isEmpty);
  });

  testWidgets('«Paste» takes the address out of a payment link',
      (tester) async {
    clipboard = 'ethereum:$_evm@56?value=1e18';
    await openForm(tester);
    await tester.tap(find.byIcon(Icons.content_paste_rounded));
    await tester.pumpAndSettle();
    expect(find.text(_evm), findsOneWidget);
  });

  test('payment links and plain text give the bare address', () {
    expect(addressFromScan(_evm), _evm);
    expect(addressFromScan(' ethereum:$_evm@56?value=1 '), _evm);
    expect(addressFromScan('tron:$_tron?amount=5'), _tron);
    expect(addressFromScan(''), '');
  });

  group('the screen: «Add» → PIN → trusted and named', () {
    final vault = IBITIVaultService.instance;

    setUp(() async {
      FlutterSecureStorage.setMockInitialValues({});
      vault.setVaultCreatedForTest(evmAddress: _own);
      await vault.setPinEnabled(true);
      // Loaded here, outside the widget test's fake clock: a load still
      // running when testWidgets starts would never finish there. The book
      // is not emptied between tests (a write the screen left on the fake
      // clock would hold that up); each test uses its own addresses and the
      // book-only tests run first.
      await AddressBookService.instance.ready;
    });

    tearDown(() => vault.setVaultCreatedForTest(evmAddress: ''));

    /// The screen, «Add», then one of its two choices.
    Future<void> openScreen(WidgetTester tester, String choiceKey) async {
      await tester
          .pumpWidget(const MaterialApp(home: TrustedAddressesScreen()));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(FloatingActionButton));
      await tester.pumpAndSettle();
      expect(find.text(t.t('trustedAddressesAddTitle')), findsOneWidget);
      await tester.tap(find.text(t.t(choiceKey)));
      await tester.pumpAndSettle();
    }

    Future<void> answerPin(WidgetTester tester, bool ok) async {
      final pinScreen = find.byType(VaultUnlockScreen);
      expect(pinScreen, findsOneWidget);
      Navigator.of(tester.element(pinScreen)).pop(ok);
      await tester.pumpAndSettle();
      // The address book saves on the real clock (it was loaded there).
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pumpAndSettle();
    }

    bool trusted(String a) =>
        PolicyProfileStore.instance.current.trustedAddresses
            .contains(AddressKey.of(a));

    testWidgets('only «Recent» entries saved: the book says there is nothing',
        (tester) async {
      await tester.runAsync(() => AddressBookService.instance.add(
          'Недавний 0x4444', '0x4444444444444444444444444444444444444444'));
      await openScreen(tester, 'trustedAddressesFromBook');
      expect(find.text(t.t('trustedAddressesBookEmpty')), findsOneWidget);
      expect(find.textContaining('Недавний'), findsNothing);
    });

    testWidgets('only contacts the owner named are offered, never «Recent 0x…»',
        (tester) async {
      await tester.runAsync(() => AddressBookService.instance.add(
          'Недавний 0x4444', '0x4444444444444444444444444444444444444444'));
      await tester.runAsync(() => AddressBookService.instance
          .add('Recent 0x6666', '0x6666666666666666666666666666666666666666'));
      await tester
          .runAsync(() => AddressBookService.instance.add('Мама', _evm));
      await openScreen(tester, 'trustedAddressesFromBook');
      expect(find.text('Мама'), findsOneWidget);
      expect(find.textContaining('Недавний'), findsNothing);
      expect(find.textContaining('Recent'), findsNothing);
      // Picking her asks the PIN, then the AI may send there.
      await tester.tap(find.text('Мама'));
      await tester.pumpAndSettle();
      await answerPin(tester, true);
      expect(trusted(_evm), isTrue);
    });

    testWidgets('typed address + name: trusted after the PIN, saved by name',
        (tester) async {
      await openScreen(tester, 'trustedAddressesManual');
      expect(find.text(t.t('trustedAddressesManualTitle')), findsOneWidget);
      await fill(tester, 'Биржа MEXC', _evm);
      await save(tester);
      await answerPin(tester, true);
      expect(trusted(_evm), isTrue);
      final saved = AddressBookService.instance.entries
          .where((e) => AddressKey.same(e.address, _evm));
      expect(saved.single.label, 'Биржа MEXC');
      expect(find.text('Биржа MEXC'), findsOneWidget); // in the list
    });

    testWidgets('a closed PIN screen trusts and saves nothing', (tester) async {
      await openScreen(tester, 'trustedAddressesManual');
      const fresh = '0x5656565656565656565656565656565656565656';
      await fill(tester, 'Биржа MEXC', fresh);
      await save(tester);
      await answerPin(tester, false);
      expect(trusted(fresh), isFalse);
      expect(
          AddressBookService.instance.entries
              .where((e) => AddressKey.same(e.address, fresh)),
          isEmpty);
    });
  });

  test('«Recent 0x…» in any language is the app\'s own name, not a contact',
      () {
    for (final label in [
      'Recent 0x5555',
      'Недавний 0x5555',
      'Zuletzt 0x5555',
      '最近 0x5555',
      'Gần đây 0x5555'
    ]) {
      expect(AddressEntry(label: label, address: _evm).isAutoRecent, isTrue,
          reason: label);
    }
    for (final label in [
      'Мама',
      'Недавний 0x9999',
      'Recent buyer',
      'Недавний 0x5555 (биржа)'
    ]) {
      expect(AddressEntry(label: label, address: _evm).isAutoRecent, isFalse,
          reason: label);
    }
  });

  test('names the app gave in an English build follow the app language', () {
    const auto = AddressEntry(
        label: 'Recent 0x3471',
        address: '0x347198c5aaaaaaaaaaaaaaaaaaaaaaaaaaad228d7');
    expect(auto.displayLabel, 'Недавний 0x3471');
    // A name the owner typed stays as typed, even if it starts the same way.
    const typed = AddressEntry(label: 'Recent buyer', address: _evm);
    expect(typed.displayLabel, 'Recent buyer');
    // "Recent" + someone else's address prefix was typed, not generated.
    const other = AddressEntry(label: 'Recent 0x9999', address: _evm);
    expect(other.displayLabel, 'Recent 0x9999');
  });
}
