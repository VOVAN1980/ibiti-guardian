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
    '',
    'а',
    'я',
    'у',
    'ю',
    'е',
    'и',
    'ы',
    'о',
    'й',
    'ой',
    'ей',
    'ою',
    'ею',
    'ом',
    'ем',
    'ым',
    'им',
    'ам',
    'ям',
    'ах',
    'ях',
    'ами',
    'ями',
    'ий',
    'ия',
    'ию',
    'ии',
    'ием',
  };

  static List<String> _words(String s) =>
      RegExp(r'[\p{L}\p{N}]+', unicode: true)
          .allMatches(s.toLowerCase().replaceAll('ё', 'е'))
          .map((m) => m.group(0)!)
          .toList();

  /// True when [word] from the request is [labelWord] or one of its case
  /// forms.
  static bool sameWord(String labelWord, String word) {
    if (labelWord == word) return true;
    // Speech recognition writes a Latin name in Russian letters: «ЛВС» is
    // the contact «LVS», «мекс» is «MEKS».
    if (_isLatin(labelWord) != _isLatin(word) &&
        _latin(labelWord) == _latin(word)) {
      return true;
    }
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
  static List<AddressEntry> match(
      String input, Iterable<AddressEntry> entries) {
    final words = _words(input);
    final hits = <AddressEntry, int>{};
    for (final entry in entries) {
      final labelWords = _words(entry.label);
      // «Мой LVS» is found by «на LVS» too: «мой» alone names nobody.
      final named = labelWords.where((w) => !_possessive.contains(w)).toList();
      if (named.isEmpty) continue;
      final all = named.every((lw) => words.any((w) => sameWord(lw, w)));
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

  static const _possessive = {
    'мой',
    'моя',
    'мое',
    'мои',
    'моего',
    'моему',
    'моей',
    'my',
    'mine',
  };

  static bool _isLatin(String w) => RegExp(r'^[a-z0-9]+$').hasMatch(w);

  static const _cyrToLat = {
    'а': 'a',
    'б': 'b',
    'в': 'v',
    'г': 'g',
    'д': 'd',
    'е': 'e',
    'ж': 'zh',
    'з': 'z',
    'и': 'i',
    'й': 'y',
    'к': 'k',
    'л': 'l',
    'м': 'm',
    'н': 'n',
    'о': 'o',
    'п': 'p',
    'р': 'r',
    'с': 's',
    'т': 't',
    'у': 'u',
    'ф': 'f',
    'х': 'h',
    'ц': 'ts',
    'ч': 'ch',
    'ш': 'sh',
    'щ': 'sch',
    'ъ': '',
    'ы': 'y',
    'ь': '',
    'э': 'e',
    'ю': 'yu',
    'я': 'ya',
  };

  /// [w] in Latin letters («лвс» → «lvs»); a Latin word as it is.
  static String _latin(String w) =>
      w.split('').map((c) => _cyrToLat[c] ?? c).join();

  /// The contact among [options] that [answer] names, or null.
  static AddressEntry? pick(String answer, List<AddressEntry> options) {
    final found = match(answer, options);
    return found.length == 1 ? found.single : null;
  }
}
