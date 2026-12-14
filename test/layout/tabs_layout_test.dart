// The main screen (GuardianAppShell) on each bottom-navigation tab — AI,
// Chat, Protection (Command Center), Wallet, Market, Settings — at every
// phone / tablet size, with system bar insets and the system font at 100 %
// and 130 %. The real shell is pumped (its NavigationBar, its IndexedStack
// of all six tabs), so the bottom inset handling is the app's own.
//
// Run: flutter test test/layout/tabs_layout_test.dart
// Survey (all cases, report only):
//   flutter test test/layout/tabs_layout_test.dart --dart-define=LAYOUT_SURVEY=true
// Report: build/layout_report/tabs.md

import 'package:ibiti_guardian/app/guardian_app_shell.dart';

import 'layout_fixtures.dart';
import 'layout_harness.dart';

const _tabs = <String>[
  'ai', // 0 AssistantHomeScreen (voice)
  'chat', // 1 AssistantChatScreen
  'protection', // 2 SecurityCenterScreen («Командный центр»)
  'wallet', // 3 WalletSpaceScreen
  'market', // 4 MarketCommandScreen
  'settings', // 5 SettingsScreen
];

Future<void> _setUp() async {
  await fakeWalletState();
  fakeLastScan();
  fakeMarketMovers();
  // The market tab's country strip, with its longest text.
  fakeRestrictedRegion();
}

Future<void> _tearDown() async {
  await stopMarketServices();
  await resetWalletState();
  resetRegion();
}

void main() {
  layoutSuite(
    'tabs',
    [
      for (var i = 0; i < _tabs.length; i++)
        LayoutScreen(
          id: 'tab_${_tabs[i]}',
          title: 'GuardianAppShell(initialIndex: $i)',
          setUp: _setUp,
          tearDown: _tearDown,
          build: () => GuardianAppShell(initialIndex: i),
        ),
    ],
    warmUp: warmUpWallet,
  );
}
