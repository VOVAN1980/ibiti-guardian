// Wallet windows and screens — Send, Receive, Swap, Buy, transaction
// history and its details, token details, wallet settings, address book —
// and their bottom sheets (network activation, token actions, new card,
// Send's contacts and preview, the token pickers, token info, «What is
// wrong», an exchange order) at every phone / tablet size, with system bar
// insets and the system font at 100 % and 130 %. Each window is opened the
// way the app opens it (WalletSendModal.show, a pushed route, a tap, …)
// over a home page.
//
// Run: flutter test test/layout/wallet_layout_test.dart
// Survey (all cases, report only):
//   flutter test test/layout/wallet_layout_test.dart --dart-define=LAYOUT_SURVEY=true
// Report: build/layout_report/wallet.md

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ibiti_guardian/models/assistant_directive.dart';
import 'package:ibiti_guardian/screens/wallet/components/network_create_modal.dart';
import 'package:ibiti_guardian/screens/wallet/components/token_management_sheet.dart';
import 'package:ibiti_guardian/screens/wallet/components/wallet_add_card_modal.dart';
import 'package:ibiti_guardian/screens/wallet/components/wallet_receive_modal.dart';
import 'package:ibiti_guardian/screens/wallet/components/wallet_send_modal.dart';
import 'package:ibiti_guardian/screens/wallet/components/wallet_swap_modal.dart';
import 'package:ibiti_guardian/screens/wallet/components/wallet_trade_modal.dart';
import 'package:ibiti_guardian/screens/wallet/token_detail_screen.dart';
import 'package:ibiti_guardian/screens/wallet/tx_detail_screen.dart';
import 'package:ibiti_guardian/screens/wallet/wallet_address_book_screen.dart';
import 'package:ibiti_guardian/screens/wallet/wallet_settings_screen.dart';
import 'package:ibiti_guardian/screens/wallet/wallet_space_screen.dart';
import 'package:ibiti_guardian/screens/wallet/wallet_transaction_history_screen.dart';
import 'package:ibiti_guardian/services/assistant/ui_command_bus.dart';
import 'package:ibiti_guardian/services/exchanges/exchange_order_history_store.dart';
import 'package:ibiti_guardian/services/execution/guardian_execution_controller.dart';
import 'package:ibiti_guardian/services/execution/rpc_transaction_simulator.dart';
import 'package:ibiti_guardian/services/security/system_status_service.dart';
import 'package:ibiti_guardian/services/wallet/address_book_service.dart';

import 'layout_fixtures.dart';
import 'layout_harness.dart';

/// [show] opens a window (a dialog); once it is shown, [then] taps what
/// opens the sheet under test over it.
LayoutScreen _over(String id, String title, void Function(BuildContext) show,
        Future<void> Function(WidgetTester tester) then,
        {Future<void> Function()? setUp, Future<void> Function()? tearDown}) =>
    LayoutScreen(
      id: id,
      title: title,
      setUp: setUp ?? fakeWalletState,
      tearDown: tearDown ?? resetWalletState,
      open: (tester, home) async {
        show(home);
        await settleFrames(tester);
        await then(tester);
        await scrollAllToStart(tester);
      },
    );

/// The red «System status» card: risky approvals left by the last Safe
/// Scan on two networks.
Future<void> _riskyStatus() async {
  await fakeWalletState();
  await SystemStatusService.instance.recordScan(kTestWallet, 56, 2);
  await SystemStatusService.instance.recordScan(kTestWallet, 1, 1);
}

/// The send preview needs a successful simulation (RPC is offline in
/// tests): the app's own MockRpcTransactionSimulator stands in for it.
Future<void> _simulationOk() async {
  await fakeWalletState();
  GuardianExecutionController.instance
      .overrideRpcSimulator(MockRpcTransactionSimulator.instance);
}

Future<void> _realSimulation() async {
  GuardianExecutionController.instance
      .overrideRpcSimulator(RpcTransactionSimulator.instance);
  await resetWalletState();
}

Future<void> _resetStatus() async {
  SystemStatusService.instance.resetForTest();
  await resetWalletState();
}

/// Exchange order the «ИИ выполнил» notification opens: a failed AI sell
/// (every row of its sheet, the reason too).
const _orderId = 'layout-order-1';

Future<void> _failedOrder() async {
  await fakeWalletState();
  final store = ExchangeOrderHistoryStore.instance;
  store.resetForTest();
  await store.record(
    exchange: 'binance',
    symbol: 'FARTCOIN',
    quote: 'USDT',
    isBuy: false,
    amount: 98765.4321,
    price: 1.2345,
    status: ExchangeOrderRecord.statusFailed,
    byAi: true,
    orderId: _orderId,
    error: 'Account has insufficient balance for requested action '
        '(code -2010): available 1234.5 FARTCOIN',
    time: DateTime.utc(2026, 12, 12, 9, 41),
  );
}

Future<void> _resetOrders() async {
  ExchangeOrderHistoryStore.instance.resetForTest();
  await resetWalletState();
}

Future<void> _warmUp() async {
  await warmUpWallet();
  final book = AddressBookService.instance;
  await book.addIfMissing('Binance — основной депозит (BNB Chain)',
      '0x3333333333333333333333333333333333333333');
  await book.addIfMissing('Мама', '0x4444444444444444444444444444444444444444');
  await book.addIfMissing('Холодный кошелёк Ledger Nano X', kTestTron);
}

LayoutScreen _window(String id, String title,
        Future<void> Function(WidgetTester tester, BuildContext home) open) =>
    LayoutScreen(
      id: id,
      title: title,
      setUp: fakeWalletState,
      tearDown: resetWalletState,
      open: open,
    );

void main() {
  layoutSuite(
    'wallet',
    [
      _window('send', 'WalletSendModal.show (dialog)',
          (t, home) async => WalletSendModal.show(home)),
      _window('receive', 'WalletReceiveModal.show (bottom sheet)',
          (t, home) async => WalletReceiveModal.show(home)),
      _window('swap', 'WalletSwapModal.show (dialog)',
          (t, home) async => WalletSwapModal.show(home)),
      _window('buy', 'WalletTradeModal.show(isBuy: true) (dialog)',
          (t, home) async => WalletTradeModal.show(home, isBuy: true)),
      LayoutScreen(
        id: 'history',
        title: 'WalletTransactionHistoryScreen (pushed)',
        setUp: fakeWalletState,
        tearDown: resetWalletState,
        open: pushPage(() =>
            const WalletTransactionHistoryScreen(walletAddress: kTestWallet)),
      ),
      LayoutScreen(
        id: 'tx_detail',
        title: 'TxDetailScreen (pushed from the history)',
        setUp: fakeWalletState,
        tearDown: resetWalletState,
        open: pushPage(() => TxDetailScreen(
            tx: testHistory().first, walletAddress: kTestWallet)),
      ),
      LayoutScreen(
        id: 'token_detail',
        title: 'TokenDetailScreen (pushed from an asset row)',
        setUp: fakeWalletState,
        tearDown: resetWalletState,
        open: pushPage(
            () => TokenDetailScreen(asset: testPortfolio().allAssets[3])),
      ),
      LayoutScreen(
        id: 'wallet_settings',
        title: 'WalletSettingsScreen (pushed)',
        setUp: fakeWalletState,
        tearDown: resetWalletState,
        open: pushPage(() => const WalletSettingsScreen()),
      ),
      LayoutScreen(
        id: 'address_book',
        title: 'WalletAddressBookScreen (pushed)',
        setUp: fakeWalletState,
        tearDown: resetWalletState,
        open: pushPage(() => const WalletAddressBookScreen()),
      ),
      LayoutScreen(
        id: 'address_book_add_errors',
        title: 'Address book → «Add address» saved empty: both errors shown',
        setUp: fakeWalletState,
        tearDown: resetWalletState,
        open: (tester, home) async {
          await pushPage(() => const WalletAddressBookScreen())(tester, home);
          await settleFrames(tester);
          await tapFound(tester, find.byType(FloatingActionButton));
          await tapFound(tester, find.text(tr('save')));
          await expectShown(tester, tr('trustedAddressesNameRequired'));
          await expectShown(tester, tr('trustedAddressesBadAddress'));
        },
      ),
      // ── Bottom sheets ──────────────────────────────────────────────────
      _window(
          'network_create',
          'NetworkCreateModal.show(tron) (a network tapped for the first time)',
          // Not awaited: the sheet's future ends only when it is closed.
          (t, home) async => unawaited(NetworkCreateModal.show(home, 'tron'))),
      _window(
          'token_management',
          'TokenManagementSheet.show (an asset row long-pressed)',
          (t, home) async => TokenManagementSheet.show(home,
              asset: testPortfolio().allAssets[3])),
      _window(
          'add_card',
          'WalletAddCardModal.show (all three colours left: black is the '
              'first card, never offered)',
          (t, home) async => WalletAddCardModal.show(home,
                  onSelect: (_) {},
                  availableAccents: const [
                    CardAccent.silver,
                    CardAccent.gold,
                    CardAccent.platinum,
                  ])),
      _over('send_contacts', 'Send → contacts icon → address book sheet',
          (home) => WalletSendModal.show(home), (tester) async {
        await tapFound(tester, find.byIcon(Icons.contacts_rounded));
        await expectShown(tester, tr('walletAddressBook'));
      }),
      _over(
          'send_preview',
          'Send → address + amount → «Send» → transaction preview sheet',
          (home) => WalletSendModal.show(home), (tester) async {
        await tester.enterText(find.widgetWithText(TextField, '0x...'),
            '0x2222222222222222222222222222222222222222');
        await tester.enterText(
            find.widgetWithText(TextField, '0.00'), '0.0123');
        await tester.pump();
        await tapText(tester, tr('walletSendExecuteTarget'));
        await settleFrames(tester, 20); // the preview (policy, simulation)
        await expectShown(tester, tr('txPreviewRejectCancel'));
      }, setUp: _simulationOk, tearDown: _realSimulation),
      _over('swap_token_picker', 'Swap → «From» token → token picker sheet',
          (home) => WalletSwapModal.show(home), (tester) async {
        await tapFound(tester, find.byIcon(Icons.keyboard_arrow_down_rounded));
        await expectShown(tester, tr('swapSelectToken'));
      }),
      _over(
          'buy_token_picker',
          'Buy → token picker sheet (opened by the voice command '
              '«swap_open_search», its only way in)',
          (home) => WalletTradeModal.show(home, isBuy: true), (tester) async {
        final bus = UICommandBus.instance;
        bus.dispatch(const UICommand(
            type: UICommandType.executeAction, target: 'swap_open_search'));
        // Not left pending for a window a later case opens.
        bus.consumePendingAction('swap_open_search');
        await tester.pump();
        await expectShown(tester, tr('swapSelectToken'));
      }),
      LayoutScreen(
        id: 'token_info',
        title: 'TokenDetailScreen → ⋮ → token info sheet',
        setUp: fakeWalletState,
        tearDown: resetWalletState,
        open: (tester, home) async {
          await pushPage(
                  () => TokenDetailScreen(asset: testPortfolio().allAssets[3]))(
              tester, home);
          await settleFrames(tester);
          await tapFound(tester, find.byIcon(Icons.more_vert_rounded));
          await expectShown(tester, tr('walletTokenInfo'));
          await scrollAllToStart(tester);
        },
      ),
      LayoutScreen(
        id: 'system_status_problems',
        title: 'WalletSpaceScreen → red «System status» card → «What is '
            'wrong» sheet',
        setUp: _riskyStatus,
        tearDown: _resetStatus,
        build: () => const WalletSpaceScreen(),
        open: (tester, home) async {
          await tapText(tester, tr('walletSysStatusSafe'));
          await expectShown(tester, tr('systemStatusSheetTitle'));
          await scrollAllToStart(tester);
        },
      ),
      LayoutScreen(
        id: 'exchange_order',
        title: 'WalletTransactionHistoryScreen(focusId) → exchange order '
            'sheet (the «ИИ выполнил» notification)',
        setUp: _failedOrder,
        tearDown: _resetOrders,
        open: (tester, home) async {
          await pushPage(() => const WalletTransactionHistoryScreen(
              walletAddress: kTestWallet, focusId: _orderId))(tester, home);
          await expectShown(tester, tr('txExchangeReason'));
        },
      ),
    ],
    warmUp: _warmUp,
  );
}
