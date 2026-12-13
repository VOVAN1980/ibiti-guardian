import 'dart:convert';
import 'dart:io';

import 'package:ibiti_guardian/services/localization_service.dart';

Map<String, String> _read(String lang) {
  final raw = File('assets/i18n/$lang.json').readAsStringSync();
  final text = raw.startsWith('﻿') ? raw.substring(1) : raw;
  return (json.decode(text) as Map<String, dynamic>)
      .map((k, v) => MapEntry(k, v.toString()));
}

/// Loads the real translation files without the asset bundle (which can hang
/// inside widget tests): [appLang] becomes the app language (English
/// underneath), and Russian and English are ready for spoken replies
/// ([LocalizationService.tIn]).
void loadTestStrings({String appLang = 'en'}) {
  final en = _read('en');
  Map<String, String> withEn(String lang) =>
      lang == 'en' ? en : {...en, ..._read(lang)};
  LocalizationService.instance.debugSetStrings(appLang, withEn(appLang),
      others: {
        for (final lang in const ['en', 'ru'])
          if (lang != appLang) lang: withEn(lang),
      });
}
