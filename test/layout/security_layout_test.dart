// Protection screens and windows — Safe/Panic (the screen, both scan
// windows, a found approval's details), AI Center, policy limits (and its
// editor sheets), EPK, trusted addresses (and the contact picker), audit
// history, AI memory, the AI confirmation card — at every phone / tablet
// size, with system bar insets and the system font at 100 % and 130 %.
//
// Run: flutter test test/layout/security_layout_test.dart
// Survey (all cases, report only):
//   flutter test test/layout/security_layout_test.dart --dart-define=LAYOUT_SURVEY=true
// Report: build/layout_report/security.md

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ibiti_guardian/models/intent_data.dart';
import 'package:ibiti_guardian/screens/security/ai_control_screen.dart';
import 'package:ibiti_guardian/screens/security/ai_memory_screen.dart';
import 'package:ibiti_guardian/screens/security/audit_history_screen.dart';
import 'package:ibiti_guardian/screens/security/epk_control_screen.dart';
import 'package:ibiti_guardian/screens/security/guardian_control_screen.dart';
import 'package:ibiti_guardian/screens/security/policy_limits_screen.dart';
import 'package:ibiti_guardian/screens/security/trusted_addresses_screen.dart';
import 'package:ibiti_guardian/screens/security/widgets/ai_action_confirm_sheet.dart';
import 'package:ibiti_guardian/services/assistant/user_memory_service.dart';
import 'package:ibiti_guardian/services/audit_log_service.dart';
import 'package:ibiti_guardian/services/security/ai_action_gate.dart';
import 'package:ibiti_guardian/services/wallet/address_book_service.dart';

import 'layout_fixtures.dart';
import 'layout_harness.dart';

LayoutScreen _screen(String id, String title, Widget Function() page) =>
    LayoutScreen(
      id: id,
      title: '$title (pushed)',
      setUp: fakeWalletState,
      tearDown: resetWalletState,
      open: pushPage(page),
    );

/// A Safe / Panic scan window: the scan (the step animation moves one step
/// per 800 ms) ends on the review of [testApprovals].
LayoutScreen _scan(String id, String title,
        Future<void> Function(BuildContext home) show) =>
    LayoutScreen(
      id: id,
      title: title,
      setUp: fakeWalletState,
      tearDown: resetWalletState,
      open: (tester, home) async => unawaited(show(home)),
      frames: 40,
    );

/// [page] pushed; once it is shown, [then] taps what opens the window
/// under test (a sheet over the screen).
LayoutScreen _onScreen(String id, String title, Widget Function() page,
        Future<void> Function(WidgetTester tester) then,
        {int frames = 8}) =>
    LayoutScreen(
      id: id,
      title: title,
      setUp: fakeWalletState,
      tearDown: resetWalletState,
      open: (tester, home) async {
        await pushPage(page)(tester, home);
        await settleFrames(tester, frames);
        await then(tester);
        await scrollAllToStart(tester);
      },
    );

/// A row of the policy limits screen ([label] its title) tapped: its
/// editor sheet opens ([shows] a text in it).
LayoutScreen _policyRow(String id, String label, String shows) => _onScreen(
        id,
        'PolicyLimitsScreen → row «$label» → editor sheet',
        () => const PolicyLimitsScreen(), (tester) async {
      await tapText(tester, tr(label));
      await expectShown(tester, tr(shows));
    });

/// A long AI swap card: every row filled.
const _aiSwap = AiActionSummary(
  kind: AiActionKind.onChainSwap,
  title: 'Обменять 1250.5 USDT на PancakeSwap Token (CAKE) в BNB Chain',
  amountLabel: '1250.5 USDT → ≈534.2 CAKE',
  valueUsd: 1250.5,
  feeLabel: '≈0.00045 BNB (≈\$0.27) комиссия сети + 0.25% PancakeSwap',
  toAddress: '0x13f4EA83D0bd40E75C8222255bc855a974568Dd4',
  network: 'bsc',
  venue: 'pancakeswap',
  assetSymbol: 'USDT',
  targetSymbol: 'CAKE',
  source: 'voice',
);

/// Audit entries and AI memory rules, so their screens show long rows.
Future<void> _warmUp() async {
  await warmUpWallet();
  // The app's own audit codes (audit_history_screen.dart _auditLabel).
  final audit = AuditLogService.instance;
  audit.recordSystem(
      actionLabel: 'REVOKE',
      summary: 'Отзыв разрешения USDT для 0x3333…3333 '
          '(Unknown contract, unverified, 2 days old)');
  audit.recordPolicyBlock(
      intentType: IntentType.sendAsset,
      actionLabel: 'SEND',
      summary: 'Отправка 98765.4321 CAKE на 0x2222…2222',
      reason: 'Превышен дневной лимит отправки: \$50 (осталось \$0.00)');
  audit.recordPolicyBlock(
      intentType: IntentType.swapAsset,
      actionLabel: 'MARKET_SWAP_BLOCKED',
      summary: 'Обмен 1250.5 USDT → CAKE (PancakeSwap)',
      reason: 'Токен не входит в «AI Мандат»');
  audit.recordSystem(
      actionLabel: 'RECONCILIATION_CORRECTION',
      summary: 'Баланс BNB Chain пересчитан после подтверждения транзакции');
  audit.recordSystem(
      actionLabel: 'NETWORK',
      summary: 'Сеть переключена: Ethereum → BNB Smart Chain');
  final memory = UserMemoryService.instance;
  await memory.init();
  await memory.addVocab(
      phrase: 'закинь маме сотку',
      normalizedMeaning:
          'отправить 100 USDT на адрес «Мама» из адресной книги');
  await memory.addVocab(
      phrase: 'продай всё на панике',
      normalizedMeaning:
          'продать все позиции на бирже по рынку (MEXC, Binance)');
  // Contacts the trusted-address picker offers (not trusted yet).
  final book = AddressBookService.instance;
  await book.addIfMissing('Binance — основной депозит (BNB Chain)',
      '0x3333333333333333333333333333333333333333');
  await book.addIfMissing('Мама', '0x4444444444444444444444444444444444444444');
  await book.addIfMissing('Холодный кошелёк Ledger Nano X', kTestTron);
}

void main() {
  layoutSuite(
    'security',
    [
      _screen('safe_panic', 'GuardianControlScreen',
          () => const GuardianControlScreen()),
      _scan('safe_scan', 'Safe window (showUserModal safe, after the scan)',
          (home) => GuardianControlScreen.showUserModal(home, mode: 'safe')),
      _scan('panic_scan', 'Panic window (showUserModal panic, after the scan)',
          (home) => GuardianControlScreen.showUserModal(home, mode: 'panic')),
      _scan('safe_scan_ai', 'Safe window opened by the AI (showAiModal)',
          (home) => GuardianControlScreen.showAiModal(home, mode: 'safe')),
      LayoutScreen(
        id: 'safe_risk_details',
        title: 'Safe window → tap a found approval → risk details sheet',
        setUp: fakeWalletState,
        tearDown: resetWalletState,
        open: (tester, home) async {
          unawaited(GuardianControlScreen.showUserModal(home, mode: 'safe'));
          await settleFrames(tester, 40); // the scan's step animation
          // The dangerous USDT approval (spender 0x3333…3333).
          await tapFound(tester, find.textContaining('0x3333'));
          await expectShown(tester, tr('guardianInsightsTitle'));
        },
      ),
      _screen('ai_center', 'AIControlScreen («AI-Центр»)',
          () => const AIControlScreen()),
      _screen('policy_limits', 'PolicyLimitsScreen',
          () => const PolicyLimitsScreen()),
      // _editUsd: the USD number editor (_NumberEditorSheet).
      _policyRow('policy_edit_usd', 'policyLimitDaily', 'policyEditDailyTitle'),
      // _editDouble: the same editor with a unit (bps).
      _policyRow('policy_edit_bps', 'policyMandateMaxSlippage',
          'policyMandateEditSlippageTitle'),
      // _showWalletLimitEditor: the wallet limit with its expiry chips.
      _policyRow('policy_wallet_limit', 'policyWalletSendLimit',
          'policyWalletSheetTempToggle'),
      _screen('epk', 'EPKControlScreen', () => const EPKControlScreen()),
      _screen('trusted_addresses', 'TrustedAddressesScreen',
          () => const TrustedAddressesScreen()),
      _onScreen(
          'trusted_add_choice',
          'TrustedAddressesScreen → «Add» → «Create new» / «Choose from the '
              'address book»',
          () => const TrustedAddressesScreen(), (tester) async {
        await tapFound(tester, find.byType(FloatingActionButton));
        await expectShown(tester, tr('trustedAddressesAddTitle'));
        await expectShown(tester, tr('trustedAddressesFromBook'));
      }),
      _onScreen(
          'trusted_pick_contact',
          'TrustedAddressesScreen → «Add» → «Choose from the address book»',
          () => const TrustedAddressesScreen(), (tester) async {
        await tapFound(tester, find.byType(FloatingActionButton));
        await tapFound(tester, find.text(tr('trustedAddressesFromBook')));
        await expectShown(tester, 'Мама');
      }),
      _onScreen(
          'trusted_manual',
          'TrustedAddressesScreen → «Add» → «Enter an address» form',
          () => const TrustedAddressesScreen(), (tester) async {
        await tapFound(tester, find.byType(FloatingActionButton));
        await tapFound(tester, find.text(tr('trustedAddressesManual')));
        await expectShown(tester, tr('trustedAddressesManualTitle'));
      }),
      _onScreen(
          'trusted_manual_errors',
          'The «Enter an address» form saved empty: both errors shown',
          () => const TrustedAddressesScreen(), (tester) async {
        await tapFound(tester, find.byType(FloatingActionButton));
        await tapFound(tester, find.text(tr('trustedAddressesManual')));
        await tapFound(tester, find.text(tr('trustedAddressesSaveWithPin')));
        await expectShown(tester, tr('trustedAddressesNameRequired'));
        await expectShown(tester, tr('trustedAddressesBadAddress'));
      }),
      _screen('audit_history', 'AuditHistoryScreen',
          () => const AuditHistoryScreen()),
      _screen('ai_memory', 'AiMemoryScreen', () => const AiMemoryScreen()),
      LayoutScreen(
        id: 'ai_confirm_card',
        title: 'AiActionConfirmSheet.show (root bottom sheet)',
        setUp: fakeWalletState,
        tearDown: resetWalletState,
        open: (tester, home) async =>
            unawaited(AiActionConfirmSheet.show(home, _aiSwap)),
      ),
    ],
    warmUp: _warmUp,
  );
}
