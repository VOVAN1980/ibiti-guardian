import 'package:flutter/foundation.dart';
import 'package:ibiti_guardian/services/localization_service.dart';

class LanguageDetector {
  LanguageDetector._();

  /// Detect the PRIMARY conversational language from user input.
  /// Returns a language code like 'ru', 'en', 'de', 'uk', etc.
  ///
  /// This is used to tell the AI "respond in this language",
  /// NOT to restrict which languages the AI can mention or translate.
  /// The language of the last phrase that had words in it.
  static String? _lastWithWords;

  @visibleForTesting
  static void resetForTest() => _lastWithWords = null;

  static String detect(String input) {
    // Remove known crypto/tech symbols that are always in Latin, and any
    // all-caps ticker («1 USDT», «LVS»).
    final cleaned = input
        .replaceAll(
          RegExp(
              r'\b(BTC|ETH|USDT|SOL|BNB|XRP|MATIC|DOGE|ADA|AVAX|LINK|UNI|DAI|TRX|DOT|SHIB|USDC)\b',
              caseSensitive: false),
          '',
        )
        .replaceAll(RegExp(r'\b[A-Z]{2,6}\b'), '');

    // Count character types
    final cyrillicCount = RegExp(r'[а-яА-ЯёЁ]').allMatches(cleaned).length;
    final latinCount = RegExp(r'[a-zA-Z]').allMatches(cleaned).length;

    // Only numbers and tickers («1 USDT», «$5»): no language of its own.
    // The conversation goes on in its language — a short answer to
    // «Какой токен?» was answered in English before.
    // («はい», «是的» are words: they keep the old answer below.)
    if (!RegExp(r'\p{L}', unicode: true).hasMatch(cleaned)) {
      return _lastWithWords ??
          (LocalizationService.instance.currentLang == 'ru' ? 'ru' : 'en');
    }

    // Cyrillic majority → Russian
    // Latin majority → English by default
    // (We don't restrict to only ru/en — the AI handles other languages from context)
    final lang = cyrillicCount > 0 && cyrillicCount >= latinCount ? 'ru' : 'en';
    _lastWithWords = lang;
    return lang;
  }

  /// DISABLED: The strict language check was blocking legitimate multilingual responses.
  /// For example, if user asks "как по-немецки дом?" in Russian, the AI MUST include
  /// German text in its response. The old check would flag this as "wrong language".
  ///
  /// Now this always returns false — the AI is trusted to mirror the user's language.
  static bool isWrongLanguage(String text, String expectedLang) {
    // Intentionally disabled. The AI system prompt now handles language mirroring.
    return false;
  }
}
