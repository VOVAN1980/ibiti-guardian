import 'dart:convert';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:ibiti_guardian/utils/guardian_logger.dart';

/// Service to handle string translations using a JSON-based system.
class LocalizationService {
  static final LocalizationService _instance = LocalizationService._internal();
  static LocalizationService get instance => _instance;

  LocalizationService._internal();

  /// Map to store localized strings. Defaults to empty but populated via load().
  final Map<String, String> _localizedStrings = {};

  /// Keys already reported as missing (see [t]).
  final Set<String> _missingLogged = {};

  /// Language code of the loaded app language ('en', 'ru', 'de', ...).
  String _currentLang = 'en';
  String get currentLang => _currentLang;

  /// Texts of other languages the assistant may answer in (see [tIn]),
  /// each with English underneath. Russian and English are kept ready.
  final Map<String, Map<String, String>> _otherLangs = {};

  /// Loads the JSON file for the given locale.
  /// First loads 'en' as a baseline to ensure all keys have a value.
  Future<void> load(Locale locale) async {
    // 1. Load English as baseline
    if (locale.languageCode != 'en') {
      await _loadToMap('en', _localizedStrings);
    }

    // 2. Load target locale and overlay
    await _loadToMap(locale.languageCode, _localizedStrings);
    _currentLang = locale.languageCode;

    // 3. Keep Russian and English ready for spoken replies (see [tIn]).
    for (final lang in const ['en', 'ru']) {
      if (lang != _currentLang && !_otherLangs.containsKey(lang)) {
        final map = <String, String>{};
        if (lang != 'en') await _loadToMap('en', map);
        await _loadToMap(lang, map);
        _otherLangs[lang] = map;
      }
    }
  }

  /// The language a spoken or typed reply should use.
  ///
  /// The assistant only tells Cyrillic ('ru') from Latin ('en') input. The
  /// app language wins whenever it is written in the same script: a German
  /// app answers German to Latin input, a Ukrainian app answers Ukrainian to
  /// Cyrillic input. Otherwise the reply follows the script the user used.
  static String replyLang(String detected, String appLang) {
    const cyrillic = {'ru', 'uk'};
    final inputCyrillic = detected.startsWith('ru') || detected.startsWith('uk');
    if (inputCyrillic) return cyrillic.contains(appLang) ? appLang : 'ru';
    return cyrillic.contains(appLang) ? 'en' : appLang;
  }

  /// Like [t], but in the reply language for [lang] (see [replyLang]):
  /// for assistant and voice texts that follow the language the user spoke.
  String tIn(String lang, String key, [Map<String, dynamic>? args]) {
    final target = replyLang(lang, _currentLang);
    if (target == _currentLang) return t(key, args);
    final map = _otherLangs[target];
    if (map == null) return t(key, args);
    final found = map[key];
    if (found == null) return t(key, args);
    var text = found;
    args?.forEach((k, v) {
      if (k != 'default') text = text.replaceAll('{$k}', v.toString());
    });
    return text;
  }

  /// Text in exactly [lang] ('ru' or 'en'), ignoring the app language: for
  /// command sentences the assistant's own parser must read, which only
  /// understands Russian and English.
  String tExact(String lang, String key, [Map<String, dynamic>? args]) {
    final target = lang.startsWith('ru') ? 'ru' : 'en';
    if (target == _currentLang) return t(key, args);
    final found = _otherLangs[target]?[key];
    if (found == null) {
      return args != null && args.containsKey('default')
          ? _fill(args['default'].toString(), args)
          : t(key, args);
    }
    return _fill(found, args);
  }

  static String _fill(String text, Map<String, dynamic>? args) {
    var out = text;
    args?.forEach((k, v) {
      if (k != 'default') out = out.replaceAll('{$k}', v.toString());
    });
    return out;
  }

  /// Test hook: sets the app language and texts without asset loading.
  @visibleForTesting
  void debugSetStrings(String lang, Map<String, String> strings,
      {Map<String, Map<String, String>> others = const {}}) {
    _currentLang = lang;
    _localizedStrings
      ..clear()
      ..addAll(strings);
    _otherLangs
      ..clear()
      ..addAll(others);
  }

  Future<void> _loadToMap(String langCode, Map<String, String> into) async {
    final path = 'assets/i18n/$langCode.json';
    try {
      final jsonString = await rootBundle.loadString(path);
      final Map<String, dynamic> jsonMap = json.decode(jsonString);

      jsonMap.forEach((key, value) {
        into[key] = value.toString();
      });
      const log = GuardianLogger('Localization');
      log.d('Loaded: $path');
    } catch (e) {
      const log = GuardianLogger('Localization');
      log.e('Error loading $path', e);
      // If fails, we keep what we have (e.g. English baseline)
    }
  }

  /// Translates a key with optional dynamic arguments.
  /// Pass {'default': 'fallback text'} to show fallback when key is missing.
  String t(String key, [Map<String, dynamic>? args]) {
    String? found = _localizedStrings[key];

    // If key not found, use the 'default' from args as fallback; its
    // placeholders are filled the same way as a translation's.
    if (found == null) {
      if (args != null && args.containsKey('default')) {
        found = args['default'].toString();
      } else {
        // A screen asked for a text that no language file has: it shows the
        // key name. Logged once per key so it can be found and fixed.
        if (_localizedStrings.isNotEmpty && _missingLogged.add(key)) {
          const GuardianLogger('Localization').w('Missing text: $key');
        }
        return key; // last resort: show the key name
      }
    }

    String text = found;
    if (args != null && args.isNotEmpty) {
      args.forEach((k, v) {
        if (k != 'default') {
          text = text.replaceAll('{$k}', v.toString());
        }
      });
    }

    return text;
  }
}

/// Provider to make [LocalizationService] available to the widget tree.
class LocalizationProvider extends InheritedWidget {
  final LocalizationService service;
  final Locale locale;

  const LocalizationProvider({
    super.key,
    required this.service,
    required this.locale,
    required super.child,
  });

  static LocalizationService of(BuildContext context) {
    final provider =
        context.dependOnInheritedWidgetOfExactType<LocalizationProvider>();
    return provider?.service ?? LocalizationService.instance;
  }

  @override
  bool updateShouldNotify(LocalizationProvider oldWidget) =>
      locale != oldWidget.locale || service != oldWidget.service;
}
