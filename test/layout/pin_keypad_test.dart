// The PIN setup keypad must be fully usable on the smallest supported phone
// (320×568 with 3-button navigation, 48 px bar) at 100 % and 130 % system
// font: every key above the navigation bar, at least 48 px, and tappable —
// a 6-digit PIN typed with the keys reaches the «repeat PIN» step.
//
// Run: flutter test test/layout/pin_keypad_test.dart

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ibiti_guardian/screens/settings/pin_setup_screen.dart';

import '../helpers/i18n_test_strings.dart';
import 'layout_fixtures.dart';
import 'layout_harness.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    loadTestStrings(appLang: kLayoutLang);
    await loadRobotoFonts();
    mockPluginChannels();
  });
  setUp(() async {
    mockPluginChannels();
    await fakeWalletState();
  });

  for (final size in [kDeviceSizes[0], kDeviceSizes[1]]) {
    for (final scale in kTextScales) {
      testWidgets('${size.id} x$scale: every key on screen and usable',
          (tester) async {
        tester.view.physicalSize = size.size;
        tester.view.devicePixelRatio = 1;
        final insets = FakeViewPadding(top: size.top, bottom: size.bottom);
        tester.view.padding = insets;
        tester.view.viewPadding = insets;
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(tester.view.reset);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

        await tester.pumpWidget(layoutApp(const PinSetupScreen()));
        await tester.pump(const Duration(milliseconds: 300));
        expect(tester.takeException(), isNull);

        final navBarTop = size.height - size.bottom;
        for (final digit in '1234567890'.split('')) {
          final key = find.ancestor(
              of: find.text(digit), matching: find.byType(GestureDetector));
          expect(key, findsOneWidget, reason: 'key $digit');
          final rect = tester.getRect(key);
          expect(rect.bottom, lessThanOrEqualTo(navBarTop),
              reason: 'key $digit is above the navigation bar');
          expect(rect.top, greaterThanOrEqualTo(size.top));
          expect(rect.width, greaterThanOrEqualTo(48),
              reason: 'key $digit is a usable tap target');
          expect(find.text(digit).hitTestable(), findsOneWidget,
              reason: 'key $digit can be tapped');
        }

        final repeat = tr('scrPinRepeat');
        expect(find.text(repeat), findsNothing);
        for (final digit in '135790'.split('')) {
          await tester.tap(find.text(digit));
          await tester.pump();
        }
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.text(repeat), findsOneWidget,
            reason: 'six taps on the keys entered the PIN');

        await tester.pumpWidget(const SizedBox());
        await tester.pump(const Duration(seconds: 2));
      });
    }
  }
}
