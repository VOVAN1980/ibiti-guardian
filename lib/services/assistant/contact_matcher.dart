import 'package:ibiti_guardian/services/wallet/address_book_service.dart';

/// Finds address-book contacts named in a request, in any Russian case
/// form: «отправь Васе», «перевод для Васи», «скинь Ивану» all find the
/// contacts «Вася» and «Иван». Never guesses between two contacts: the
/// caller asks when [match] returns more than one.
class ContactMatcher {
  ContactMatcher._();

  static const _vowelEnds = 'аяоеёиыуюьй';

  /// Case endings a name can take after its stem.
  static const _endings = {
    '', 'а', 'я', 'у', 'ю', 'е', 'и', 'ы', 'о', 'й', 'ой', 'ей', 'ою', 'ею',
    'ом', 'ем', 'ым', 'им', 'ам', 'ям', 'ах', 'ях', 'ами', 'ями', 'ий', 'ия',
    'ию', 'ии', 'ием',
  };

  static List<String> _words(String s) => RegExp(r'[\p{L}\p{N}]+',
          unicode: true)
      .allMatches(s.toLowerCase().replaceAll('ё', 'е'))
      .map((m) => m.group(0)!)
      .toList();

  /// True when [word] from the request is [labelWord] or one of its case
  /// forms.
  static bool sameWord(String labelWord, String word) {
    if (labelWord == word) return true;
    if (labelWord.length < 3 || word.length < 3) return false;
    final stem = _vowelEnds.contains(labelWord[labelWord.length - 1])
        ? labelWord.substring(0, labelWord.length - 1)
        : labelWord;
    if (stem.length < 2 || !word.startsWith(stem)) return false;
    final ending = word.substring(stem.length);
    // The bare stem of a name ending in a vowel is another word: «вас» is
    // not «Вася» («как у вас дела»).
    if (ending.isEmpty && stem != labelWord) return false;
    return _endings.contains(ending);
  }

  /// The contacts named in [input]. A contact counts when every word of its
  /// label is in the request (in any case form); when one label is part of
  /// another («Вася» and «Вася Работа») and both match, the longer one wins.
  static List<AddressEntry> match(String input, Iterable<AddressEntry> entries) {
    final words = _words(input);
    final hits = <AddressEntry, int>{};
    for (final entry in entries) {
      final labelWords = _words(entry.label);
      if (labelWords.isEmpty) continue;
      final all = labelWords.every((lw) => words.any((w) => sameWord(lw, w)));
      if (all) hits[entry] = labelWords.length;
    }
    if (hits.isEmpty) return const [];
    final best = hits.values.reduce((a, b) => a > b ? a : b);
    // Labels saved for one address («Алиса», «Алисе») are one contact.
    final byAddress = <String, AddressEntry>{};
    for (final e in hits.entries.where((e) => e.value == best)) {
      byAddress.putIfAbsent(e.key.address.trim().toLowerCase(), () => e.key);
    }
    return byAddress.values.toList();
  }

  /// The contact among [options] that [answer] names, or null.
  static AddressEntry? pick(String answer, List<AddressEntry> options) {
    final found = match(answer, options);
    return found.length == 1 ? found.single : null;
  }
}
