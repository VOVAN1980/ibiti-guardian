// Short yes / no answers, spoken or typed, in the app's 17 languages.
//
// Tests: flutter test test/services/assistant/answer_words_test.dart

import 'package:flutter/foundation.dart';

/// Reads a short spoken or typed answer as yes or no, in any of the app's
/// 17 languages: the answer to an AI confirmation card («да» = «Подтвердить»,
/// the PIN still follows) and to the one question the assistant asked last
/// turn («нет» = drop it).
///
/// These answers confirm money movements, so the match is strict:
/// - the WHOLE answer must be answer words («да», "yes please",
///   «はい、お願いします»). One other word and it is no answer at all
///   (null): "yes, 50", "no problem", «có thể» (maybe) are neither;
/// - whole words only, never a part of a word: "no" is not in "now",
///   "nein" not in "ein", "ja" not in "jak". Chinese, Japanese and Korean,
///   written without spaces, must split COMPLETELY into answer words
///   («是的», «はいお願いします»), else it is no answer;
/// - a no wins over a yes in the same answer: "no, not yes", «dạ không»
///   (a polite «không»), «是不是» are no;
/// - a word that is yes in one language and no in another is read by the
///   app language: "tak" is yes in Polish, no in Indonesian, and never a
///   yes with any other app language. A word that is an answer in another
///   language but not in the app language («ya» = "already" in Spanish)
///   is never a yes there.
class AnswerWords {
  AnswerWords._();

  /// true = a clear yes, false = a clear no, null = anything else.
  /// [lang]: the app language ('pl', 'pt-BR'); it only decides words that
  /// mean different things in different languages.
  static bool? yesOrNo(String text, {String? lang}) {
    final words =
        _normalize(text).split(' ').where((w) => w.isNotEmpty).toList();
    if (words.isEmpty || words.length > _maxWords) return null;
    final own = _own[_baseLang(lang)];
    var yes = false;
    var no = false;
    var unclear = false;
    var i = 0;
    while (i < words.length) {
      _Kind? kind;
      var used = 1;
      // The longest fixed phrase first: «не надо», "do not", «ठीक है».
      for (var n = _maxPhraseWords; n >= 1; n--) {
        if (i + n > words.length) continue;
        final phrase = words.sublist(i, i + n).join(' ');
        final k = own?[phrase] ?? _union[phrase];
        if (k != null) {
          kind = k;
          used = n;
          break;
        }
      }
      kind ??= _segmentCjk(words[i]);
      switch (kind) {
        case null:
          return null; // another word: not a short answer
        case _Kind.unclear:
          unclear = true;
        case _Kind.yes:
          yes = true;
        case _Kind.no:
          no = true;
        case _Kind.neutral:
          break;
      }
      i += used;
    }
    if (no) return false; // a no always wins
    if (unclear) return null; // "tak" in an English app: maybe not a yes
    if (yes) return true;
    return null; // only «пожалуйста» / "thanks"
  }

  /// A clear yes ([yesOrNo] is true).
  static bool isYes(String text, {String? lang}) =>
      yesOrNo(text, lang: lang) == true;

  /// A clear no / cancel ([yesOrNo] is false).
  static bool isNo(String text, {String? lang}) =>
      yesOrNo(text, lang: lang) == false;

  /// Tests: the words of each language, as written in [_languages].
  @visibleForTesting
  static Map<String, ({List<String> yes, List<String> no, List<String> neutral})>
      get wordsForTest => {
            for (final e in _languages.entries)
              e.key: (yes: e.value.yes, no: e.value.no, neutral: e.value.neutral),
          };

  /// Tests: words that are yes in one language and no in another.
  @visibleForTesting
  static Set<String> get ambiguousWordsForTest => {
        for (final e in _union.entries)
          if (e.value == _Kind.unclear) e.key,
      };

  /// Tests: [text] as the matcher sees it.
  @visibleForTesting
  static String normalizeForTest(String text) => _normalize(text);

  // ── Matching ───────────────────────────────────────────────────────────────

  /// A longer text is a new request, not an answer.
  static const _maxWords = 12;

  static String? _baseLang(String? lang) {
    final l = lang?.trim().toLowerCase();
    if (l == null || l.isEmpty) return null;
    return l.split(RegExp('[-_]')).first;
  }

  /// Each language's own reading of its words.
  static final Map<String, Map<String, _Kind>> _own = {
    for (final e in _languages.entries) e.key: _readingOf(e.value),
  };

  static Map<String, _Kind> _readingOf(_Words w) => {
        for (final s in w.neutral) _normalize(s): _Kind.neutral,
        for (final s in w.yes) _normalize(s): _Kind.yes,
        for (final s in w.no) _normalize(s): _Kind.no,
        for (final s in w.notAnAnswer) _normalize(s): _Kind.unclear,
      };

  /// All languages together. Yes in one language and no in another =
  /// [_Kind.unclear]; a language's [_Words.notAnAnswer] only counts there.
  static final Map<String, _Kind> _union = () {
    final all = <String, _Kind>{};
    for (final reading in _own.values) {
      reading.forEach((word, kind) {
        if (kind == _Kind.unclear) return;
        final had = all[word];
        if (had == null || had == _Kind.neutral) {
          all[word] = kind;
        } else if (kind != _Kind.neutral && kind != had) {
          all[word] = _Kind.unclear;
        }
      });
    }
    return all;
  }();

  static final int _maxPhraseWords = _union.keys
      .map((p) => p.split(' ').length)
      .fold(1, (a, b) => a > b ? a : b);

  /// Single CJK / Hangul words: the pieces a word without spaces is split
  /// into («是的确认» = «是的» + «确认»).
  static final Map<String, _Kind> _cjkWords = {
    for (final e in _union.entries)
      if (e.value != _Kind.unclear &&
          !e.key.contains(' ') &&
          e.key.runes.every(_isCjk))
        e.key: e.value,
  };

  static final int _cjkMaxLen =
      _cjkWords.keys.map((w) => w.runes.length).fold(1, (a, b) => a > b ? a : b);

  /// A word of Chinese / Japanese / Korean letters read as answer words
  /// that cover it COMPLETELY. Any way of splitting it that has a no makes
  /// it a no. Null = it cannot be split into answer words.
  static _Kind? _segmentCjk(String word) {
    final runes = word.runes.toList();
    final n = runes.length;
    if (n == 0 || n > 40 || !runes.every(_isCjk)) return null;
    final covered = List<bool>.filled(n + 1, false);
    final withNo = List<bool>.filled(n + 1, false);
    final withYes = List<bool>.filled(n + 1, false);
    covered[n] = true;
    for (var i = n - 1; i >= 0; i--) {
      for (var len = 1; len <= _cjkMaxLen && i + len <= n; len++) {
        final j = i + len;
        if (!covered[j]) continue;
        final kind = _cjkWords[String.fromCharCodes(runes, i, j)];
        if (kind == null) continue;
        covered[i] = true;
        if (kind == _Kind.no || withNo[j]) withNo[i] = true;
        if (kind == _Kind.yes || withYes[j]) withYes[i] = true;
      }
    }
    if (!covered[0]) return null;
    if (withNo[0]) return _Kind.no;
    if (withYes[0]) return _Kind.yes;
    return _Kind.neutral;
  }

  static bool _isCjk(int r) =>
      r == 0x3005 || // 々
      (r >= 0x3040 && r <= 0x30FF) || // hiragana, katakana, ー
      (r >= 0x31F0 && r <= 0x31FF) ||
      (r >= 0x3400 && r <= 0x4DBF) ||
      (r >= 0x4E00 && r <= 0x9FFF) ||
      (r >= 0xF900 && r <= 0xFAFF) ||
      (r >= 0xFF66 && r <= 0xFF9F) || // half-width katakana
      (r >= 0x1100 && r <= 0x11FF) || // Hangul jamo
      (r >= 0x3130 && r <= 0x318F) ||
      (r >= 0xAC00 && r <= 0xD7AF); // Hangul syllables

  static final _punctuation = RegExp(r'[\p{P}\p{S}ʼ]', unicode: true);
  static final _arabicMarks = RegExp('[ً-ٰٟـ]');
  static final _arabicAlef = RegExp('[أإآٱ]');
  static final _nuktaLetters = RegExp('[क़-य़]');
  static const _nuktaBase = {
    'क़': 'क', // क़ → क
    'ख़': 'ख',
    'ग़': 'ग',
    'ज़': 'ज', // ज़ → ज
    'ड़': 'ड',
    'ढ़': 'ढ',
    'फ़': 'फ',
    'य़': 'य',
  };

  /// Lower case, punctuation → spaces, and the spellings of one word made
  /// one: «ＯＫ» = ok, «HAYIR» = «hayır», «İptal» = «iptal», «всё» = «все»,
  /// «نَعَم» = «نعم», «हाँ» = «हां», «ज़रूर» = «जरूर». The word lists go
  /// through the same steps.
  static String _normalize(String text) {
    final wide = StringBuffer();
    for (final r in text.runes) {
      // Full-width Latin letters and digits («ＯＫ») → ASCII.
      wide.writeCharCode(r >= 0xFF01 && r <= 0xFF5E ? r - 0xFEE0 : r);
    }
    final s = wide
        .toString()
        .toLowerCase()
        .replaceAll('̇', '') // «İ».toLowerCase() = i + a dot above
        .replaceAll('ı', 'i')
        .replaceAll('ё', 'е')
        .replaceAll(_arabicMarks, '')
        .replaceAll(_arabicAlef, 'ا')
        .replaceAll('ى', 'ي') // ى → ي
        .replaceAll('ة', 'ه') // ة → ه
        .replaceAll('ؤ', 'و') // ؤ → و
        .replaceAll('ئ', 'ي') // ئ → ي
        .replaceAll('ँ', 'ं') // chandrabindu → anusvara
        .replaceAll('़', '') // nukta
        .replaceAllMapped(_nuktaLetters, (m) => _nuktaBase[m[0]]!);
    return s.replaceAll(_punctuation, ' ').replaceAll(RegExp(r'\s+'), ' ').trim();
  }
}

/// How one word (or fixed phrase) of an answer reads.
enum _Kind {
  /// «да», "yes", «はい».
  yes,

  /// «нет», "cancel", «いいえ».
  no,

  /// Politeness that changes nothing: «пожалуйста», "thanks", «お願いします».
  /// Alone it is no answer.
  neutral,

  /// Yes in one language, no in another (or not an answer in the app
  /// language): never a yes; a no beside it still makes the answer a no.
  unclear,
}

/// The answer words of one language. [notAnAnswer]: words that are an
/// answer in another language but mean something else in this one.
class _Words {
  const _Words({
    required this.yes,
    required this.no,
    this.neutral = const [],
    this.notAnAnswer = const [],
  });

  final List<String> yes;
  final List<String> no;
  final List<String> neutral;
  final List<String> notAnAnswer;
}

/// Every word is matched whole, after [AnswerWords._normalize]; a phrase
/// («не надо») only as those words in a row. The card's own buttons
/// («Подтвердить» / «Отмена», "Confirm" / "Cancel" in every language) are
/// answers too, as is every word the hints tell the user to say
/// (aiActionCardVoiceHint, asstCardOnScreen, asstCexCardBuy / Sell).
const _languages = <String, _Words>{
  'en': _Words(
    yes: [
      'yes', 'yeah', 'yea', 'yep', 'yup', 'ya', 'sure', 'confirm',
      'confirmed', 'i confirm', 'ok', 'okay', 'okey', 'go ahead', 'do it',
      'proceed', 'correct', 'absolutely', 'of course', 'alright',
      'all right', 'affirmative',
    ],
    no: [
      'no', 'nope', 'nah', 'not', 'cancel', 'cancel it', 'stop', 'stop it',
      'abort', 'do not',
      "don't", 'dont', 'never', 'never mind', 'nevermind', 'forget it',
      'no way', 'not now', 'negative', 'changed my mind',
      'i changed my mind',
    ],
    neutral: ['please', 'pls', 'plz', 'thanks', 'thank you', 'guardian'],
  ),
  'ru': _Words(
    yes: [
      'да', 'ага', 'угу', 'давай', 'подтверждаю', 'подтверди',
      'подтвердить', 'верно', 'ок', 'окей', 'хорошо', 'конечно',
      'выполняй', 'ладно', 'согласен', 'согласна', 'разумеется', 'вперёд',
      'делай', 'так точно',
    ],
    no: [
      'нет', 'не', 'не надо', 'не нужно', 'не делай', 'не стоит',
      'не хочу', 'не буду', 'не будем', 'отмена', 'отмени', 'отменить',
      'отменяй', 'стоп', 'стой', 'хватит', 'остановись', 'никогда',
      'ни за что', 'ни в коем случае', 'передумал', 'передумала',
      'я передумал', 'я передумала',
    ],
    neutral: ['пожалуйста', 'спасибо', 'гардиан'],
    // Russian «так» is "so" («так, подожди»), not the Ukrainian yes.
    notAnAnswer: ['так'],
  ),
  'uk': _Words(
    yes: [
      'так', 'ага', 'угу', 'авжеж', 'звісно', 'звичайно', 'підтверджую',
      'підтверди', 'підтвердити', 'гаразд', 'добре', 'давай', 'виконуй',
      'згоден', 'згодна', 'вірно', 'ок', 'окей',
    ],
    no: [
      'ні', 'не', 'не треба', 'не потрібно', 'не роби', 'скасувати',
      'скасуй', 'скасовуй', 'відміна', 'відмінити', 'відміни', 'стоп',
      'стій', 'зупини', 'зупинись', 'ніколи', 'передумав', 'передумала',
    ],
    neutral: ['будь ласка', 'дякую', 'гардіан'],
  ),
  'de': _Words(
    yes: [
      'ja', 'jawohl', 'jo', 'jup', 'jep', 'klar', 'sicher', 'natürlich',
      'genau', 'richtig', 'bestätigen', 'bestätige', 'ich bestätige',
      'bestätigt', 'ok', 'okay', 'in ordnung', 'einverstanden', 'mach es',
      'mach das', 'mach weiter', 'ausführen', 'gerne', 'gern',
      'selbstverständlich', 'auf jeden fall',
    ],
    no: [
      'nein', 'nee', 'nö', 'ne', 'nicht', 'kein', 'keine', 'abbrechen',
      'abbruch', 'stopp', 'stop', 'halt', 'lass es', 'lass das',
      'lieber nicht', 'doch nicht', 'jetzt nicht', 'auf keinen fall',
      'stornieren', 'niemals',
    ],
    neutral: ['bitte', 'danke', 'danke schön', 'dankeschön'],
  ),
  'fr': _Words(
    yes: [
      'oui', 'ouais', 'ouaip', 'si', "d'accord", 'dac', 'ok', 'okay',
      'bien sûr', 'bien sur', 'je confirme', 'confirme', 'confirmer',
      'confirmé', 'vas-y', 'allez-y', "c'est bon", 'parfait', 'exactement',
      'absolument', 'volontiers', 'carrément',
    ],
    no: [
      'non', 'nan', 'pas', 'ne', 'surtout pas', 'pas question',
      'pas maintenant', 'annule', 'annuler', 'annulez', 'arrête', 'arrete',
      'arrêtez', 'stop', 'laisse tomber', 'ne fais pas', 'ne le fais pas',
      'jamais',
    ],
    neutral: [
      "s'il vous plaît", "s'il vous plait", "s'il te plaît",
      "s'il te plait", 'svp', 'stp', 'merci',
    ],
  ),
  'es': _Words(
    yes: [
      'sí', 'si', 'claro', 'claro que sí', 'claro que si', 'vale', 'dale',
      'de acuerdo', 'confirmo', 'confirma', 'confirmar', 'adelante',
      'hazlo', 'ok', 'okey', 'okay', 'por supuesto', 'correcto',
      'perfecto', 'está bien', 'esta bien',
    ],
    no: [
      'no', 'cancela', 'cancelar', 'cancelo', 'para', 'detente', 'nada',
      'ni hablar', 'déjalo', 'dejalo', 'mejor no', 'no lo hagas', 'nunca',
      'basta',
    ],
    neutral: ['por favor', 'gracias'],
    // Spanish «ya» is "already" / "enough", not the Indonesian yes.
    notAnAnswer: ['ya'],
  ),
  'it': _Words(
    yes: [
      'sì', 'si', 'certo', 'certamente', 'va bene', "d'accordo",
      'daccordo', 'confermo', 'conferma', 'confermare', 'procedi',
      'vai avanti', 'esatto', 'giusto', 'perfetto', 'fallo', 'ok', 'okay',
      'assolutamente', 'volentieri',
    ],
    no: [
      'no', 'non', 'annulla', 'annullare', 'ferma', 'fermati', 'stop',
      'basta', 'lascia stare', 'lascia perdere', 'niente', 'non farlo',
    ],
    neutral: ['per favore', 'grazie'],
  ),
  'pt': _Words(
    yes: [
      'sim', 'claro', 'confirmo', 'confirma', 'confirmar', 'pode',
      'pode fazer', 'ok', 'okay', 'tá bom', 'ta bom', 'tá bem', 'está bem',
      'esta bem', 'beleza', 'certo', 'isso', 'isso mesmo', 'com certeza',
      'positivo', 'vai em frente', 'perfeito', 'exato',
    ],
    no: [
      'não', 'nao', 'cancela', 'cancelar', 'cancele', 'para', 'pare',
      'parar', 'nada', 'negativo', 'deixa', 'deixa pra lá',
      'deixa para lá', 'nunca', 'de jeito nenhum', 'não faça',
    ],
    neutral: ['por favor', 'obrigado', 'obrigada'],
  ),
  'pl': _Words(
    yes: [
      'tak', 'tak jest', 'jasne', 'oczywiście', 'oczywiscie',
      'potwierdzam', 'potwierdź', 'potwierdz', 'zgoda', 'dobrze', 'ok',
      'okej', 'okay', 'pewnie', 'na pewno', 'dawaj', 'wykonaj', 'zrób to',
      'zrob to', 'śmiało', 'smialo',
    ],
    no: [
      'nie', 'anuluj', 'anulować', 'anuluję', 'stop', 'przestań',
      'przestan', 'stój', 'nie rób', 'nie rob', 'nie rób tego',
      'nie trzeba', 'rezygnuję', 'rezygnuje', 'wstrzymaj', 'nigdy',
    ],
    neutral: ['proszę', 'prosze', 'dziękuję', 'dziekuje', 'dzięki'],
  ),
  'tr': _Words(
    yes: [
      'evet', 'tamam', 'olur', 'tabii', 'tabi', 'elbette', 'kesinlikle',
      'onayla', 'onaylıyorum', 'onaylamak', 'onay', 'devam', 'devam et',
      'yap', 'aynen', 'doğru', 'ok', 'okey',
    ],
    no: [
      'hayır', 'yok', 'iptal', 'iptal et', 'iptal etmek', 'dur', 'durdur',
      'vazgeç', 'vazgeçtim', 'istemiyorum', 'yapma', 'onaylama',
      'onaylamıyorum', 'değil', 'asla', 'olmaz',
    ],
    neutral: [
      'lütfen', 'lutfen', 'teşekkürler', 'teşekkür ederim', 'sağ ol',
      'sağol', 'sağolun',
    ],
    // Turkish «ya» is "or" / "really?!".
    notAnAnswer: ['ya'],
  ),
  'ar': _Words(
    yes: [
      'نعم', 'أجل', 'ايوه', 'ايوا', 'أيوة', 'أكيد', 'بالتأكيد', 'موافق',
      'حسنا', 'طيب', 'تمام', 'اوكي', 'تأكيد', 'أكد', 'أؤكد', 'نفذ', 'صح',
      'بالطبع', 'طبعا', 'أكمل', 'استمر',
    ],
    no: [
      'لا', 'لأ', 'كلا', 'إلغاء', 'ألغ', 'ألغي', 'يلغي', 'توقف', 'قف',
      'لا تفعل', 'ليس', 'لن', 'لم', 'مش', 'أبدا',
    ],
    neutral: ['من فضلك', 'لو سمحت', 'رجاء', 'شكرا'],
  ),
  'hi': _Words(
    yes: [
      'हाँ', 'जी', 'जी हाँ', 'हाँ जी', 'ठीक है', 'ठीक', 'बिल्कुल', 'बिलकुल',
      'ज़रूर', 'पुष्टि', 'पुष्टि करें', 'पुष्टि करो', 'करो', 'कर दो', 'कीजिए',
      'चलो', 'ओके', 'haan', 'haa', 'ji', 'ji haan', 'haan ji', 'theek hai',
      'thik hai', 'bilkul', 'zaroor', 'zarur', 'kar do', 'karo', 'ok',
      'okay',
    ],
    no: [
      'नहीं', 'नही', 'ना', 'न', 'मत', 'मत करो', 'मत करें', 'मत कीजिए', 'रद्द',
      'रद्द करें', 'रद्द करो', 'रद्द करना', 'रुको', 'रोको', 'बंद करो', 'कैंसल',
      'nahi', 'nahin', 'nai', 'na', 'mat', 'mat karo', 'ruko', 'roko',
      'radd', 'radd karo', 'cancel',
    ],
    neutral: [
      'कृपया', 'धन्यवाद', 'शुक्रिया', 'kripya', 'dhanyavaad', 'dhanyavad',
      'shukriya',
    ],
  ),
  'id': _Words(
    yes: [
      'ya', 'iya', 'yup', 'oke', 'ok', 'okay', 'baik', 'baiklah', 'betul',
      'benar', 'setuju', 'lanjut', 'lanjutkan', 'konfirmasi',
      'konfirmasikan', 'boleh', 'tentu', 'tentu saja', 'siap', 'jalankan',
    ],
    no: [
      'tidak', 'tdk', 'nggak', 'ngga', 'gak', 'ga', 'enggak', 'engga',
      'ndak', 'tak', 'bukan', 'jangan', 'batal', 'batalkan', 'berhenti',
      'stop', 'tidak usah', 'gak usah', 'nggak usah', 'ga usah',
      'tidak jadi', 'gak jadi', 'nggak jadi',
    ],
    neutral: [
      'tolong', 'silakan', 'silahkan', 'terima kasih', 'makasih', 'deh',
      'dong',
    ],
  ),
  'vi': _Words(
    yes: [
      'có', 'vâng', 'dạ', 'ừ', 'đúng', 'đúng rồi', 'được', 'được rồi',
      'đồng ý', 'xác nhận', 'tôi xác nhận', 'ok', 'oke', 'tiếp tục',
      'làm đi', 'chắc chắn', 'có chứ',
    ],
    no: [
      'không', 'ko', 'khong', 'không phải', 'hủy', 'huỷ', 'hủy bỏ',
      'huỷ bỏ', 'dừng', 'dừng lại', 'thôi', 'đừng', 'chưa', 'không cần',
    ],
    neutral: [
      'ạ', 'nhé', 'nha', 'đi', 'rồi', 'làm ơn', 'vui lòng', 'cảm ơn',
      'cám ơn',
    ],
  ),
  'ja': _Words(
    yes: [
      'はい', 'ハイ', 'ええ', 'うん', '了解', '了解です', '了解しました',
      'わかりました', '分かりました', 'わかった', '分かった', '承知しました',
      'かしこまりました', 'オーケー', 'オッケー', '確定', '確定します', '確定して',
      '確認', '確認します', '実行', '実行して', '実行します', '進めて', '進めます',
      'いいよ', 'いいですよ', 'どうぞ', 'そうです',
    ],
    no: [
      'いいえ', 'いえ', 'いや', 'ううん', 'だめ', 'ダメ', '駄目', 'やめて',
      'やめ', 'やめる', 'やめます', '止めて', 'キャンセル', 'キャンセルして',
      'キャンセルします', '中止', '中止して', '取り消し', '取り消して', '取消',
      'ストップ', 'しない', 'しないで', 'しません', '違う', '違います', 'ちがう',
      'いらない', 'いりません', '不要', 'ノー', '拒否',
    ],
    // «結構です» / «大丈夫です» are "fine" — yes or no by the word beside
    // them («はい、大丈夫です» / «いいえ、結構です»), nothing alone.
    neutral: [
      'お願いします', 'おねがいします', 'お願い', 'ください', '下さい',
      'ありがとう', 'ありがとうございます', 'どうも', '結構です', '大丈夫',
      '大丈夫です',
    ],
  ),
  'ko': _Words(
    yes: [
      '네', '넵', '네네', '예', '응', '그래', '그래요', '좋아', '좋아요',
      '좋습니다', '확인', '확인해', '확인해요', '확인합니다', '확인하다', '진행',
      '진행해', '진행해요', '진행합니다', '진행하세요', '알겠어요', '알겠습니다',
      '맞아', '맞아요', '맞습니다', '오케이', '물론', '물론이죠', '당연하죠',
      '실행', '실행해',
    ],
    no: [
      '아니', '아니요', '아니오', '아뇨', '아니야', '아니에요', '아닙니다', '취소',
      '취소해', '취소해요', '취소합니다', '그만', '그만해', '멈춰', '중지', '중단',
      '하지 마', '하지마', '하지 마세요', '싫어', '싫어요', '안 돼', '안돼',
      '안 해', '안해', '안',
    ],
    // «괜찮아요» is "it's fine": yes or no by the word beside it.
    neutral: [
      '주세요', '해 주세요', '해주세요', '해 줘', '해줘', '감사합니다',
      '고마워요', '고맙습니다', '괜찮아요', '괜찮습니다', '괜찮아',
    ],
  ),
  'zh': _Words(
    yes: [
      '是', '是的', '对', '对的', '對', '好', '好的', '好吧', '行', '行吧', '可以',
      '确认', '確認', '确定', '確定', '没问题', '沒問題', '当然', '當然', '同意',
      '执行', '執行', '继续', '繼續',
    ],
    no: [
      '不', '不是', '不要', '不用', '不用了', '不行', '不了', '否', '取消', '停',
      '停止', '别', '別', '算了', '没有', '沒有', '拒绝', '拒絕', '不确认',
    ],
    neutral: ['请', '請', '谢谢', '謝謝', '啊', '呀', '嗯'],
  ),
};
