// Layout harness: pumps a screen at phone / tablet sizes, with system bar
// insets (Android 16, targetSdk 36: edge-to-edge is enforced) and with the
// system font at 100 % and 130 %, and collects every layout problem:
//
//  * overflow  — "A RenderFlex overflowed …" and other rendering errors
//                (these fail the test unless listed in known_layout_issues);
//  * exception — any other error while building / laying out the screen;
//  * insets    — text or a button under the status bar or the navigation
//                bar, or the end of a scroll view that can never be scrolled
//                clear of the navigation bar;
//  * clipped   — text cut off or ellipsized, a button partly off screen;
//  * text      — a doubled "$$" or an unfilled {placeholder} on screen;
//  * note      — a native view (the dApp browser's WebView) that a widget
//                test cannot draw; the screen around it is still checked.
//
// The report: build/layout_report/<suite>.md and .json (survey), or
// <suite>_test_run.md / .json (a plain test run, known failures skipped).
//
// Full survey (runs the known failures too, never fails, writes the report):
//   flutter test test/layout --dart-define=LAYOUT_SURVEY=true
// Another app language (default ru, the owner's):
//   flutter test test/layout --dart-define=LAYOUT_LANG=de
//
// Text is measured with the real Roboto font from the Flutter SDK (the
// default test font draws every glyph as a 1 em square, ~1.8x wider than
// Roboto, which would report overflows a phone never shows).

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ibiti_guardian/services/localization_service.dart';
import 'package:ibiti_guardian/theme/guardian_theme.dart';

import '../helpers/i18n_test_strings.dart';
import 'known_layout_issues.dart';

/// `--dart-define=LAYOUT_SURVEY=true`: run every case (known failures too),
/// never fail, only write the report.
const bool kLayoutSurvey = bool.fromEnvironment('LAYOUT_SURVEY');

/// App language for the texts (default Russian: long words, the owner's).
const String kLayoutLang =
    String.fromEnvironment('LAYOUT_LANG', defaultValue: 'ru');

/// `--dart-define=LAYOUT_DUMP=true`: also write where every visible text is
/// (build/layout_report/<suite>_rects.json), to compare a screen before and
/// after a layout change (does it look the same on a normal phone?).
const bool kLayoutDump = bool.fromEnvironment('LAYOUT_DUMP');

/// A screen size with its system bars (logical px, devicePixelRatio 1).
class DeviceSize {
  const DeviceSize(this.id, this.label, this.width, this.height,
      {required this.top, required this.bottom});

  final String id;
  final String label;
  final double width;
  final double height;

  /// Status bar (with a display cutout it is up to 48).
  final double top;

  /// Navigation bar: 48 = 3-button navigation, 24 = gesture navigation.
  final double bottom;

  Size get size => Size(width, height);
}

const kDeviceSizes = <DeviceSize>[
  DeviceSize('320x568', 'small phone, 3-button nav', 320, 568,
      top: 24, bottom: 48),
  DeviceSize('360x640', 'phone, 3-button nav', 360, 640, top: 24, bottom: 48),
  DeviceSize('393x852', 'phone, gesture nav, punch-hole', 393, 852,
      top: 48, bottom: 24),
  DeviceSize('412x915', 'phone, gesture nav, cutout', 412, 915,
      top: 48, bottom: 24),
  DeviceSize('600x960', 'small tablet / foldable', 600, 960,
      top: 32, bottom: 48),
  DeviceSize('800x1280', 'tablet portrait', 800, 1280, top: 24, bottom: 48),
  DeviceSize('1280x800', 'tablet landscape', 1280, 800, top: 24, bottom: 48),
];

const kTextScales = <double>[1.0, 1.3];

/// One screen or window to check.
class LayoutScreen {
  const LayoutScreen({
    required this.id,
    required this.title,
    this.build,
    this.open,
    this.setUp,
    this.tearDown,
    this.cannotPump,
    this.frames = 8,
  });

  /// Short id used in the report and in known_layout_issues.dart.
  final String id;

  /// What it is (class name, how it is opened).
  final String title;

  /// The app's home widget (default: an empty Scaffold to open [open] on).
  final Widget Function()? build;

  /// Opens the window (a modal, a pushed sub-screen) once [build] is shown.
  /// Gets the context of the home page (inside MaterialApp).
  final Future<void> Function(WidgetTester tester, BuildContext home)? open;

  /// Fakes / service state for this screen, run before every pump.
  final Future<void> Function()? setUp;
  final Future<void> Function()? tearDown;

  /// Set when the screen cannot be pumped without real services: why.
  final String? cannotPump;

  /// 250 ms frames pumped after building / opening (animations, futures).
  final int frames;
}

/// One problem found.
class LayoutFinding {
  LayoutFinding(this.kind, this.message, {this.location});

  /// overflow | exception | insets | clipped | text | note
  final String kind;
  final String message;

  /// lib/…dart:line of the widget that caused it, when known.
  final String? location;

  /// Everything but a note fails the test: text under a system bar or cut
  /// off is as broken for the user as an overflow (a sheet's last line hid
  /// under the navigation bar on a real phone while only the report saw it).
  bool get fails => kind != 'note';

  Map<String, Object?> toJson() =>
      {'kind': kind, 'message': message, 'location': location};
}

class LayoutResult {
  LayoutResult(this.screen, this.size, this.scale, this.findings,
      [this.texts = const []]);
  final LayoutScreen screen;
  final DeviceSize size;
  final double scale;
  final List<LayoutFinding> findings;

  /// With [kLayoutDump]: every visible text and its rect on screen.
  final List<String> texts;

  String get key => layoutKey(screen.id, size.id, scale);
  Iterable<LayoutFinding> get failures => findings.where((f) => f.fails);

  String describe() => [
        '$key:',
        for (final f in findings)
          '  [${f.kind}] ${f.message}'
              '${f.location == null ? '' : '  (${f.location})'}',
      ].join('\n');
}

String layoutKey(String screenId, String sizeId, double scale) =>
    '$screenId@$sizeId@x${scale.toStringAsFixed(1)}';

// ── Fonts ──────────────────────────────────────────────────────────────────

String fontNote = 'FlutterTest (every glyph a 1 em square)';

/// Loads Roboto (all weights in the SDK) as 'Roboto' and, as the closest
/// stand-in, as 'RobotoMono'. Call from setUpAll (not inside testWidgets).
Future<void> loadRobotoFonts() async {
  final dir = _materialFontsDir();
  if (dir == null) return;
  const files = [
    'roboto-regular.ttf',
    'roboto-medium.ttf',
    'roboto-bold.ttf',
    'roboto-black.ttf',
    'roboto-light.ttf',
    'roboto-thin.ttf',
    'roboto-italic.ttf',
    'roboto-mediumitalic.ttf',
    'roboto-bolditalic.ttf',
  ];
  // 'monospace' / 'Courier' are Droid Sans Mono on Android (~0.6 em per
  // glyph); Roboto (~0.55 em) is the closest font the SDK ships.
  for (final family in const ['Roboto', 'RobotoMono', 'monospace', 'Courier']) {
    final loader = FontLoader(family);
    for (final f in files) {
      final file = File('${dir.path}/$f');
      if (!file.existsSync()) continue;
      final bytes = file.readAsBytesSync();
      loader.addFont(Future.value(ByteData.view(bytes.buffer)));
    }
    await loader.load();
  }
  fontNote = 'Roboto from ${dir.path} (monospace / RobotoMono / Courier '
      'texts measured as Roboto, ~8 % narrower than on a phone)';
}

Directory? _materialFontsDir() {
  final candidates = <String>[
    if (Platform.environment['FLUTTER_ROOT'] case final root?)
      '$root/bin/cache/artifacts/material_fonts',
  ];
  // flutter_tester runs from <flutter>/bin/cache/artifacts/engine/<os>/.
  var dir = File(Platform.resolvedExecutable).parent;
  for (var i = 0; i < 6; i++) {
    candidates.add('${dir.path}/artifacts/material_fonts');
    candidates.add('${dir.path}/bin/cache/artifacts/material_fonts');
    dir = dir.parent;
  }
  for (final c in candidates) {
    final d = Directory(c);
    if (File('${d.path}/roboto-regular.ttf').existsSync()) return d;
  }
  return null;
}

// ── Platform channels ─────────────────────────────────────────────────────

/// Answers the plugin channels the screens touch while they are built
/// (audio, notifications, package info, permissions…) with harmless values,
/// so a missing plugin is not reported as a layout problem.
void mockPluginChannels() {
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  Future<Object?> answer(MethodCall call) async {
    switch (call.method) {
      case 'getAll':
        return <String, Object?>{
          'appName': 'IBITI Guardian',
          'packageName': 'com.ibiti.guardian',
          'version': '1.0.0',
          'buildNumber': '1',
          'buildSignature': '',
          'installerStore': null,
        };
      case 'checkPermissionStatus':
        return 1; // granted
      case 'canAuthenticate':
      case 'isDeviceSupported':
      case 'deviceSupportsBiometrics':
        return false;
      case 'getAvailableBiometrics':
      case 'getEnrolledBiometrics':
        return <String>[];
      case 'getTemporaryDirectory':
      case 'getApplicationDocumentsDirectory':
      case 'getApplicationSupportDirectory':
        return Directory.systemTemp.path;
    }
    return null;
  }

  for (final name in const [
    'dev.fluttercommunity.plus/package_info',
    'flutter.baseflow.com/permissions/methods',
    'plugins.flutter.io/local_auth',
    'plugins.flutter.io/local_auth_android',
    'plugins.flutter.io/path_provider',
    'dexterous.com/flutter/local_notifications',
    'xyz.luan/audioplayers',
    'xyz.luan/audioplayers.global',
    'com.llfbandit.record/messages',
    'plugins.flutter.io/url_launcher',
    'plugins.flutter.io/url_launcher_android',
    'dev.fluttercommunity.plus/share',
    'com.llfbandit.app_links/messages',
    'com.llfbandit.app_links/events',
    'flutter.baseflow.com/permissions/handler',
    'ibiti/secure_screen',
    'ibiti/region',
  ]) {
    messenger.setMockMethodCallHandler(MethodChannel(name), answer);
  }
}

// ── The app around a screen ──────────────────────────────────────────────

/// On Android a TextStyle without a font family is drawn in Roboto; the
/// test engine draws it in its box font instead (every glyph 1 em wide).
/// The app's theme gives the AppBar title and the ElevatedButton label a
/// style without a family (GuardianTextStyles.headline / .button), and
/// those replace — not merge — the Roboto text theme: name Roboto there, as
/// the phone does. A button with its own styleFrom(textStyle:) still gets
/// the box font (epk_control_screen.dart:499, policy_limits_screen.dart:1037,
/// tx_detail_screen.dart:245): the clipped-text check measures such text
/// again in Roboto (_isClipped); a framework overflow error there would
/// still come from the box font.
ThemeData _androidDefaultFont(ThemeData theme) {
  TextStyle? roboto(TextStyle? s) =>
      s == null || s.fontFamily != null ? s : s.copyWith(fontFamily: 'Roboto');
  final button = theme.elevatedButtonTheme.style;
  return theme.copyWith(
    appBarTheme: theme.appBarTheme
        .copyWith(titleTextStyle: roboto(theme.appBarTheme.titleTextStyle)),
    elevatedButtonTheme: button == null
        ? null
        : ElevatedButtonThemeData(
            style: button.copyWith(
              textStyle: WidgetStateProperty.resolveWith(
                  (states) => roboto(button.textStyle?.resolve(states))),
            ),
          ),
  );
}

/// The app as main.dart builds it (theme, locale, LocalizationProvider).
Widget layoutApp(Widget home) {
  const locale = Locale(kLayoutLang);
  return LocalizationProvider(
    service: LocalizationService.instance,
    locale: locale,
    child: MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: _androidDefaultFont(GuardianTheme.darkTheme),
      locale: locale,
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      supportedLocales: const [locale],
      home: home,
    ),
  );
}

class _HomeCapture extends StatelessWidget {
  const _HomeCapture(this.child, this.onContext);
  final Widget child;
  final void Function(BuildContext) onContext;
  @override
  Widget build(BuildContext context) {
    onContext(context);
    return child;
  }
}

// ── Opening windows ───────────────────────────────────────────────────────

/// Opens [page] as a pushed screen (with its back button), as the app does.
Future<void> Function(WidgetTester, BuildContext) pushPage(
        Widget Function() page) =>
    (tester, home) async {
      unawaited(Navigator.of(home)
          .push(MaterialPageRoute<void>(builder: (_) => page())));
    };

/// Scrolls [text] into view (lazy lists build it only then) and taps it.
Future<void> tapText(WidgetTester tester, String text) async {
  final finder = find.text(text);
  if (finder.evaluate().isEmpty) {
    await tester.scrollUntilVisible(finder, 200,
        scrollable: find.byType(Scrollable).first, maxScrolls: 100);
  }
  await tester.ensureVisible(finder.first);
  await tester.pump(const Duration(milliseconds: 300));
  await tester.tap(finder.first, warnIfMissed: false);
  await tester.pump();
}

/// Scrolls [finder]'s first match into view and taps it (an icon button, a
/// switch: what [tapText] cannot name).
Future<void> tapFound(WidgetTester tester, Finder finder) async {
  if (finder.evaluate().isEmpty) {
    // Not built yet in a lazy list: scroll the topmost window's (the last
    // in the tree) vertical list until it is.
    final lists = find.byWidgetPredicate((w) =>
        w is Scrollable &&
        axisDirectionToAxis(w.axisDirection) == Axis.vertical);
    if (lists.evaluate().isNotEmpty) {
      await tester.scrollUntilVisible(finder, 200,
          scrollable: lists.last, maxScrolls: 50);
    }
  }
  if (finder.evaluate().isEmpty) {
    throw StateError('nothing to tap: $finder');
  }
  await tester.ensureVisible(finder.first);
  await tester.pump(const Duration(milliseconds: 300));
  await tester.tap(finder.first, warnIfMissed: false);
  await tester.pump();
}

/// Puts every scroll view back at its start. Reaching a button further
/// down a screen leaves that screen scrolled behind the sheet it opens (its
/// rows then sit under the status bar, behind the sheet's barrier); the
/// screen itself is checked at its start in its own case.
Future<void> scrollAllToStart(WidgetTester tester) async {
  for (final e in find.byType(Scrollable).evaluate()) {
    final s = (e as StatefulElement).state;
    if (s is ScrollableState && s.position.hasContentDimensions) {
      s.position.jumpTo(s.position.minScrollExtent);
    }
  }
  await tester.pump();
}

/// [n] frames of 250 ms: a pushed route or a sheet finishes opening.
Future<void> settleFrames(WidgetTester tester, [int n = 8]) async {
  for (var i = 0; i < n; i++) {
    await tester.pump(const Duration(milliseconds: 250));
  }
}

/// Fails the case when no text containing [text] is shown after a few
/// frames: the window under test did not open (a tap missed, a service
/// refused), so its layout would not be checked at all.
Future<void> expectShown(WidgetTester tester, String text) async {
  await settleFrames(tester, 4);
  if (find.textContaining(text).evaluate().isEmpty) {
    throw StateError('the window did not open: no text "$text"');
  }
}

/// Text of [key] in the app language.
String tr(String key) => LocalizationService.instance.t(key);

// ── The suite ─────────────────────────────────────────────────────────────

/// Registers one test per screen × size × text scale, and writes the
/// report for [suite] after the last one.
void layoutSuite(
  String suite,
  List<LayoutScreen> screens, {
  List<DeviceSize> sizes = kDeviceSizes,
  List<double> scales = kTextScales,
  Future<void> Function()? warmUp,
}) {
  TestWidgetsFlutterBinding.ensureInitialized();
  final results = <LayoutResult>[];
  final skipped = <String, String>{};

  setUpAll(() async {
    loadTestStrings(appLang: kLayoutLang);
    await loadRobotoFonts();
    mockPluginChannels();
    await warmUp?.call();
  });
  setUp(mockPluginChannels);
  tearDownAll(
      () => _writeReport(suite, screens, sizes, scales, results, skipped));

  for (final screen in screens) {
    for (final size in sizes) {
      for (final scale in scales) {
        final key = layoutKey(screen.id, size.id, scale);
        final known = kKnownLayoutIssues[key];
        final why = screen.cannotPump ?? known;
        final skip = !kLayoutSurvey && why != null;
        if (skip) skipped[key] = why;
        final label = '$key  (${size.label})'
            '${screen.cannotPump != null ? '  [cannot pump: ${screen.cannotPump}]' : ''}'
            '${known != null ? '  [known: $known]' : ''}';
        testWidgets(label, (tester) async {
          if (screen.cannotPump != null) {
            results.add(LayoutResult(screen, size, scale, [
              LayoutFinding('exception', 'cannot pump: ${screen.cannotPump}')
            ]));
            return;
          }
          final result = await runLayoutCase(tester, screen, size, scale);
          results.add(result);
          if (!kLayoutSurvey) {
            expect(result.failures, isEmpty, reason: result.describe());
          }
        }, skip: skip);
      }
    }
  }
}

/// Pumps [screen] at [size] with [scale] and collects its problems.
Future<LayoutResult> runLayoutCase(WidgetTester tester, LayoutScreen screen,
    DeviceSize size, double scale) async {
  final view = tester.view;
  view.physicalSize = size.size;
  view.devicePixelRatio = 1.0;
  final insets = FakeViewPadding(top: size.top, bottom: size.bottom);
  view.padding = insets;
  view.viewPadding = insets;
  tester.platformDispatcher.textScaleFactorTestValue = scale;
  addTearDown(view.reset);
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

  // Described at once, while the widgets that caused them are still mounted.
  final errors = <LayoutFinding>[];
  final findings = <LayoutFinding>[];
  final texts = <String>[];
  final previous = FlutterError.onError;
  FlutterError.onError = (d) => errors.add(_errorToFinding(d));
  try {
    await screen.setUp?.call();
    BuildContext? home;
    final page = screen.build?.call() ??
        const Scaffold(backgroundColor: Colors.black, body: SizedBox.expand());
    await tester.pumpWidget(layoutApp(_HomeCapture(page, (c) => home = c)));
    await _frames(tester, screen.frames);
    if (screen.open != null) {
      await screen.open!(tester, home!);
      await _frames(tester, screen.frames);
    }
    if (kLayoutDump) texts.addAll(_textRects(size));
    findings.addAll(inspectLayout(tester, size));
    findings.addAll(await inspectScrollEnds(tester, size));
  } catch (e, st) {
    errors.add(_errorToFinding(
        FlutterErrorDetails(exception: e, stack: st, library: 'layout test')));
  } finally {
    try {
      // Unmount: the screens' own timers and listeners are cancelled.
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 1));
      await screen.tearDown?.call();
      // Lets the services' own stop / disconnect futures and one-shot
      // timeouts (a voice reply's 10 s connect timeout…) finish.
      await tester.pump(const Duration(seconds: 30));
    } catch (e, st) {
      errors.add(_errorToFinding(FlutterErrorDetails(
          exception: e, stack: st, library: 'layout test teardown')));
    }
    FlutterError.onError = previous;
  }
  findings.insertAll(0, errors);
  return LayoutResult(screen, size, scale, _dedupe(findings), texts);
}

/// "text @ left,top widthxheight" for every visible text, top to bottom.
List<String> _textRects(DeviceSize d) {
  final out = <String>[];
  for (final el in find.byType(RichText).evaluate()) {
    final ro = el.renderObject;
    if (ro is! RenderParagraph) continue;
    final at = _onScreen(el, d.size);
    if (at == null) continue;
    final text = ro.text.toPlainText(includeSemanticsLabels: false).trim();
    if (text.isEmpty) continue;
    final r = at.rect;
    out.add('${_short(text)} @ ${r.left.toStringAsFixed(1)},'
        '${r.top.toStringAsFixed(1)} ${r.width.toStringAsFixed(1)}x'
        '${r.height.toStringAsFixed(1)}');
  }
  return out;
}

Future<void> _frames(WidgetTester tester, int n) async {
  await tester.pump();
  for (var i = 0; i < n; i++) {
    await tester.pump(const Duration(milliseconds: 250));
  }
}

// ── Errors → findings ─────────────────────────────────────────────────────

/// A file URI with a line in the project's lib/ ("file:///…/lib/x.dart:12").
final _fileLocation = RegExp(r'file:///(?:[A-Za-z]:)?[^\s:]*?\.dart:(\d+)');
final _pkgLocation =
    RegExp(r'package:ibiti_guardian/([\w/]+\.dart):(\d+)(?::\d+)?');

String? _locationIn(String text) {
  for (final m in _fileLocation.allMatches(text)) {
    final uri = m.group(0)!;
    final file = uri.substring(0, uri.lastIndexOf(':'));
    final rel = _projectRelative(file);
    if (rel != null && rel.startsWith('lib/')) return '$rel:${m.group(1)}';
  }
  final p = _pkgLocation.firstMatch(text);
  if (p != null) return 'lib/${p.group(1)}:${p.group(2)}';
  return null;
}

LayoutFinding _errorToFinding(FlutterErrorDetails d) {
  final message = d.exceptionAsString().split('\n').first.trim();
  String full;
  try {
    full = d.toString();
  } catch (_) {
    full = message;
  }
  final isLayout = message.contains('overflowed') ||
      d.library == 'rendering library' ||
      full.contains('RenderFlex') ||
      full.contains('BoxConstraints') ||
      full.contains('RenderBox was not laid out');
  final location = _locationIn('$full\n${d.stack ?? ''}');
  if (_noPlatformView.any(message.contains)) {
    return LayoutFinding(
        'note', 'native view not drawn in tests: ${_short(message)}',
        location: location);
  }
  return LayoutFinding(isLayout ? 'overflow' : 'exception', message,
      location: location);
}

/// Native views a widget test cannot create (the screen around them is
/// still checked): reported as a note, not as a failure.
const _noPlatformView = [
  'A platform implementation for `flutter_inappwebview` has not been set',
];

List<LayoutFinding> _dedupe(List<LayoutFinding> all) {
  final seen = <String>{};
  return [
    for (final f in all)
      if (seen.add('${f.kind}|${f.message}|${f.location}')) f
  ];
}

// ── Visual checks ─────────────────────────────────────────────────────────

/// Where a render object shows on screen: its visible rect (after the
/// clips of its ancestors) and the scroll view it sits in, if any.
class _OnScreen {
  _OnScreen(this.rect, this.visible, this.vertical, this.inViewport);
  final Rect rect;
  final Rect visible;

  /// In a vertical scroll view: it can be scrolled out from under a bar.
  final bool vertical;

  /// In any scroll view (a horizontal list too): being cut at its edge is
  /// how a list scrolls, not a layout problem.
  final bool inViewport;
}

/// Where [el]'s render box shows on screen: its visible rect (after the
/// clips of its ancestors) and the scroll views it sits in. Null when it is
/// not painted (offstage, transparent, another IndexedStack child, clipped
/// away).
_OnScreen? _onScreen(Element el, Size screen) {
  final box = el.renderObject;
  if (box is! RenderBox || !box.attached || !box.hasSize) return null;
  Rect rect;
  try {
    rect = MatrixUtils.transformRect(
        box.getTransformTo(null), Offset.zero & box.size);
  } catch (_) {
    return null;
  }
  var visible = rect.intersect(Offset.zero & screen);
  RenderObject? node = box.parent;
  RenderObject child = box;
  while (node != null) {
    if (node is RenderOffstage && node.offstage) return null;
    if (node is RenderOpacity && node.opacity == 0) return null;
    if (node is RenderAnimatedOpacity && node.opacity.value == 0) return null;
    if (node is RenderSliverOpacity && node.opacity == 0) return null;
    if (node is RenderIndexedStack) {
      final children = node.getChildrenAsList();
      final idx = node.index;
      if (idx == null ||
          idx >= children.length ||
          !identical(children[idx], child)) {
        return null;
      }
    }
    final clips = node is RenderClipRect ||
        node is RenderClipRRect ||
        node is RenderClipPath ||
        node is RenderAbstractViewport;
    if (clips && node is RenderBox && node.hasSize) {
      try {
        final clip = MatrixUtils.transformRect(
            node.getTransformTo(null), Offset.zero & node.size);
        visible = visible.intersect(clip);
      } catch (_) {}
    }
    child = node;
    node = node.parent;
  }
  if (visible.isEmpty || visible.width < 1 || visible.height < 1) return null;
  var vertical = false;
  var any = false;
  el.visitAncestorElements((e) {
    if (e is StatefulElement && e.state is ScrollableState) {
      any = true;
      final dir = (e.state as ScrollableState).axisDirection;
      if (dir == AxisDirection.down || dir == AxisDirection.up) {
        vertical = true;
      }
    }
    return true;
  });
  return _OnScreen(rect, visible, vertical, any);
}

bool _looksLikeId(String s) {
  final t = s.trim();
  if (RegExp(r'0x[0-9a-fA-F]{6,}').hasMatch(t)) return true;
  if (RegExp(r'^[A-Za-z0-9]{25,}$').hasMatch(t)) return true; // Tron / Solana
  if (t.contains('…') || t.contains('...')) return true; // already shortened
  return false;
}

String _short(String s) {
  final t = s.replaceAll('\n', ' ').trim();
  return t.length > 48 ? '${t.substring(0, 45)}…' : t;
}

/// The location in lib/ of the nearest widget above [element] that was
/// created in the app's own code (needs --track-widget-creation, the
/// default of flutter test).
String? _appLocation(Element element) {
  String? found;
  element.visitAncestorElements((e) {
    final loc = _widgetLocation(e.widget);
    if (loc != null) {
      found = loc;
      return false;
    }
    return true;
  });
  return found ?? _widgetLocation(element.widget);
}

String? _widgetLocation(Widget w) {
  final json = w.toDiagnosticsNode().toJsonMap(
      InspectorSerializationDelegate(service: WidgetInspectorService.instance));
  final loc = json['creationLocation'];
  if (loc is Map) {
    final file = loc['file']?.toString() ?? '';
    final rel = _projectRelative(file);
    if (rel != null && rel.startsWith('lib/')) return '$rel:${loc['line']}';
  }
  return null;
}

/// The project root as a file URI ('file:///d:/…/'), lower case.
final String _rootUri = Directory.current.uri.toString().toLowerCase();

/// [file] (a file URI) relative to the project root, or null when it is
/// outside the project (the Flutter SDK, pub packages).
String? _projectRelative(String file) {
  final lower = file.toLowerCase();
  if (!lower.startsWith(_rootUri)) return null;
  return file.substring(_rootUri.length);
}

/// Static checks at the first frame: text / buttons under the system bars,
/// clipped or ellipsized text, buttons off screen.
List<LayoutFinding> inspectLayout(WidgetTester tester, DeviceSize d) {
  final out = <LayoutFinding>[];
  final screen = d.size;
  final topBar = Rect.fromLTWH(0, 0, d.width, d.top);
  final bottomBar = Rect.fromLTWH(0, d.height - d.bottom, d.width, d.bottom);

  for (final el in find.byType(RichText).evaluate()) {
    final ro = el.renderObject;
    if (ro is! RenderParagraph) continue;
    final at = _onScreen(el, screen);
    if (at == null) continue;
    final text = ro.text.toPlainText(includeSemanticsLabels: false);
    if (text.trim().isEmpty) continue;
    // Icons are RichText too; their glyphs are not text.
    if (text.runes.length == 1 && text.runes.first >= 0xE000) continue;
    final where = _appLocation(el);

    // A translation that already has "$" before {price} plus code that adds
    // its own printed «Вход: $$0.0878» on a phone; an unfilled placeholder
    // shows the user a raw «{price}».
    if (text.contains(r'$$')) {
      out.add(LayoutFinding('text', 'doubled "\$": "${_short(text)}"',
          location: where));
    }
    final raw = RegExp(r'\{[A-Za-z_][A-Za-z0-9_]*\}').firstMatch(text);
    if (raw != null) {
      out.add(LayoutFinding(
          'text', 'unfilled placeholder ${raw[0]}: "${_short(text)}"',
          location: where));
    }

    if (at.visible.intersect(topBar).height > 2) {
      out.add(LayoutFinding(
          'insets', 'text under the status bar: "${_short(text)}"',
          location: where));
    }
    if (!at.vertical && at.visible.intersect(bottomBar).height > 2) {
      out.add(LayoutFinding(
          'insets', 'text under the navigation bar: "${_short(text)}"',
          location: where));
    }

    if (_looksLikeId(text)) continue;
    if (_isClipped(ro)) {
      out.add(LayoutFinding(
          'clipped', 'text cut / ellipsized: "${_short(text)}"',
          location: where));
    } else if (at.visible.width < at.rect.width - 2 && !at.inViewport) {
      out.add(LayoutFinding(
          'clipped', 'text partly outside its box: "${_short(text)}"',
          location: where));
    }
  }

  for (final finder in _buttonFinders()) {
    for (final el in finder.evaluate()) {
      final ro = el.renderObject;
      if (ro is! RenderBox) continue;
      final at = _onScreen(el, screen);
      if (at == null) continue;
      final area = at.rect.width * at.rect.height;
      if (area > screen.width * screen.height * 0.5) continue; // a backdrop
      final name = _buttonName(el);
      final where = _appLocation(el);
      if (!at.inViewport &&
          (at.rect.left < -1 || at.rect.right > screen.width + 1)) {
        out.add(LayoutFinding('clipped', 'button partly off screen: $name',
            location: where));
      }
      if (!at.vertical) {
        if (at.visible.intersect(topBar).height > 4 ||
            at.visible.intersect(bottomBar).height > 4) {
          out.add(LayoutFinding('insets', 'button under a system bar: $name',
              location: where));
        }
        final shown = at.visible.width * at.visible.height;
        if (!at.inViewport && shown < area * 0.6) {
          out.add(LayoutFinding('clipped', 'button cut off: $name',
              location: where));
        }
      }
    }
  }
  return out;
}

/// Scrolls every vertical scroll view to its end and reports text or
/// buttons that still sit under the navigation bar: the scroll view has no
/// bottom inset padding, so its last rows can never be read or tapped.
Future<List<LayoutFinding>> inspectScrollEnds(
    WidgetTester tester, DeviceSize d) async {
  final out = <LayoutFinding>[];
  final bottomBar = Rect.fromLTWH(0, d.height - d.bottom, d.width, d.bottom);
  final states = find
      .byType(Scrollable)
      .evaluate()
      .map((e) => (e as StatefulElement).state)
      .whereType<ScrollableState>()
      .where((s) => s.axisDirection == AxisDirection.down)
      .toList();
  if (states.isEmpty) return out;
  // A lazy list only estimates its length until its last rows are built:
  // jump until the end stops moving.
  for (var round = 0; round < 12; round++) {
    var moved = false;
    for (final s in states) {
      if (!s.mounted) continue;
      final p = s.position;
      if (p.hasContentDimensions &&
          p.maxScrollExtent.isFinite &&
          (p.pixels - p.maxScrollExtent).abs() > 0.5) {
        p.jumpTo(p.maxScrollExtent);
        moved = true;
      }
    }
    await tester.pump();
    if (!moved) break;
  }
  for (final el in find.byType(RichText).evaluate()) {
    final ro = el.renderObject;
    if (ro is! RenderParagraph) continue;
    final at = _onScreen(el, d.size);
    if (at == null || !at.vertical) continue;
    final text = ro.text.toPlainText(includeSemanticsLabels: false);
    if (text.trim().isEmpty) continue;
    if (text.runes.length == 1 && text.runes.first >= 0xE000) continue;
    if (at.visible.intersect(bottomBar).height > 2) {
      out.add(LayoutFinding(
          'insets',
          'scrolled to the end, text still under the navigation bar: '
              '"${_short(text)}"',
          location: _appLocation(el)));
    }
  }
  for (final s in states) {
    if (!s.mounted) continue;
    final p = s.position;
    if (p.hasContentDimensions) p.jumpTo(p.minScrollExtent);
  }
  await tester.pump();
  return out;
}

/// Whether [ro]'s text is cut: more lines than maxLines (ellipsized), a
/// single line wider than its box, or lines taller than its box.
///
/// A text whose style names no font family (a button's own
/// styleFrom(textStyle:) replaces the Roboto theme style) is drawn in the
/// test box font, ~1.8x wider than the phone's Roboto: it is measured again
/// here in Roboto, as the phone draws it.
bool _isClipped(RenderParagraph ro) {
  if (ro.text.style?.fontFamily == null) {
    final painter = TextPainter(
      text: _inRoboto(ro.text),
      textDirection: ro.textDirection,
      textAlign: ro.textAlign,
      textScaler: ro.textScaler,
      maxLines: ro.maxLines,
      ellipsis: ro.overflow == TextOverflow.ellipsis ? '\u2026' : null,
      locale: ro.locale,
      strutStyle: ro.strutStyle,
      textWidthBasis: ro.textWidthBasis,
      textHeightBehavior: ro.textHeightBehavior,
    );
    try {
      // Width only: the box font's lines are shorter than Roboto's, so the
      // box it was laid out in says nothing about the height Roboto needs.
      final singleLine = ro.maxLines == 1 || !ro.softWrap;
      painter.layout(maxWidth: singleLine ? double.infinity : ro.size.width);
      if (singleLine) return painter.width > ro.size.width + 1;
      return painter.didExceedMaxLines;
    } finally {
      painter.dispose();
    }
  }
  if (ro.didExceedMaxLines) return true;
  if (ro.maxLines == 1 || !ro.softWrap) {
    if (ro.getMaxIntrinsicWidth(double.infinity) > ro.size.width + 1) {
      return true;
    }
  }
  return ro.getMinIntrinsicHeight(ro.size.width) > ro.size.height + 1;
}

/// [span] with Roboto wherever it names no font family.
InlineSpan _inRoboto(InlineSpan span) {
  if (span is! TextSpan) return span;
  final style = span.style ?? const TextStyle();
  return TextSpan(
    text: span.text,
    style:
        style.fontFamily == null ? style.copyWith(fontFamily: 'Roboto') : style,
    children: span.children?.map(_inRoboto).toList(),
    locale: span.locale,
    spellOut: span.spellOut,
  );
}

List<Finder> _buttonFinders() => [
      find.byWidgetPredicate((w) => w is ButtonStyleButton),
      find.byType(IconButton),
      find.byType(FloatingActionButton),
    ];

String _buttonName(Element el) {
  final texts = <String>[];
  void visit(Element e) {
    final w = e.widget;
    if (w is Text) texts.add(w.data ?? w.textSpan?.toPlainText() ?? '');
    if (w is Tooltip) texts.add(w.message ?? '');
    e.visitChildElements(visit);
  }

  visit(el);
  final label = texts.where((t) => t.trim().isNotEmpty).join(' ');
  return '${el.widget.runtimeType}'
      '${label.isEmpty ? '' : ' "${_short(label)}"'}';
}

// ── Report ────────────────────────────────────────────────────────────────

void _writeReport(
  String suite,
  List<LayoutScreen> screens,
  List<DeviceSize> sizes,
  List<double> scales,
  List<LayoutResult> results,
  Map<String, String> skipped,
) {
  final dir = Directory('build/layout_report')..createSync(recursive: true);
  // The survey report (every case) is not overwritten by a test run (which
  // skips the known failures).
  final name = kLayoutSurvey ? suite : '${suite}_test_run';
  final b = StringBuffer()
    ..writeln('# Layout report: $suite')
    ..writeln()
    ..writeln('Language: $kLayoutLang. Font: $fontNote.')
    ..writeln('Mode: ${kLayoutSurvey ? 'survey (all cases)' : 'test'}.')
    ..writeln()
    ..writeln('Sizes: ${sizes.map((s) => '${s.id} (${s.label}, bars '
        '${s.top.toInt()}/${s.bottom.toInt()})').join('; ')}.')
    ..writeln()
    ..writeln('| Screen | Size | Text | Kind | What | Where |')
    ..writeln('|---|---|---|---|---|---|');
  var rows = 0;
  for (final r in results) {
    for (final f in r.findings) {
      rows++;
      b.writeln('| ${r.screen.id} | ${r.size.id} | '
          'x${r.scale.toStringAsFixed(1)} | ${f.kind} | '
          '${f.message.replaceAll('|', '/')} | ${f.location ?? ''} |');
    }
  }
  if (rows == 0) b.writeln('| — | — | — | — | no problems found | |');
  if (skipped.isNotEmpty) {
    b
      ..writeln()
      ..writeln('## Skipped (known / cannot pump)')
      ..writeln();
    skipped.forEach((k, v) => b.writeln('- $k: $v'));
  }
  b
    ..writeln()
    ..writeln('## Clean cases')
    ..writeln();
  for (final r in results.where((r) => r.findings.isEmpty)) {
    b.writeln('- ${r.key}');
  }
  File('${dir.path}/$name.md').writeAsStringSync(b.toString());
  File('${dir.path}/$name.json')
      .writeAsStringSync(const JsonEncoder.withIndent(' ').convert([
    for (final r in results)
      {
        'screen': r.screen.id,
        'title': r.screen.title,
        'size': r.size.id,
        'scale': r.scale,
        'findings': [for (final f in r.findings) f.toJson()],
      }
  ]));
  if (kLayoutDump) {
    File('${dir.path}/${name}_rects.json')
        .writeAsStringSync(const JsonEncoder.withIndent(' ').convert({
      for (final r in results) r.key: r.texts,
    }));
  }
  // ignore: avoid_print
  print('Layout report written: ${dir.path}/$name.md '
      '(${results.length} cases, $rows findings)');
}
