// Short yes / no answers in the app's 17 languages: an AI confirmation card
// («да» = «Подтвердить», the PIN follows) and the assistant's one question
// («нет» drops it). These answers confirm money movements: whole words and
// whole answers only, and a no always wins over a yes.
//
// Run: flutter test test/services/assistant/answer_words_test.dart

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ibiti_guardian/services/assistant/answer_words.dart';

bool? answer(String text, [String? lang]) =>
    AnswerWords.yesOrNo(text, lang: lang);

const _languages = [
  'en', 'ru', 'uk', 'de', 'fr', 'es', 'it', 'pt', 'pl', 'tr', 'ar', 'hi',
  'id', 'vi', 'ja', 'ko', 'zh',
];

/// Per language: answers that are yes, answers that are no, and texts that
/// are neither (other words, parts of words, questions).
const _cases = <String, ({List<String> yes, List<String> no, List<String> neither})>{
  'en': (
    yes: ['yes', 'Yes.', 'YES!', 'yeah', 'yep', 'sure', 'ok', 'okay',
        'yes please', 'yes, confirm', 'go ahead', 'do it', 'of course',
        'all right', 'Yes, thank you!'],
    no: ['no', 'No.', 'nope', 'cancel', 'stop', "don't", 'do not',
        'never mind', 'no thanks', 'no, cancel it' /* "it" alone is not */,
        'not now', 'I changed my mind', 'no, not yes'],
    neither: ['now', 'know', 'note', 'nobody', 'nothing', 'yesterday',
        'eyes', 'okx', 'token', 'no problem', 'yes, buy 50', 'please',
        'thanks', 'ok google', 'i do', 'notify me', 'yes sir'],
  ),
  'ru': (
    yes: ['да', 'Да.', 'ДА!', 'да, да', 'да, пожалуйста', 'давай',
        'подтверждаю', 'Подтвердить', 'ок', 'окей', 'хорошо', 'конечно',
        'ладно', 'вперёд', 'вперед', 'так точно', 'Гардиан, да'],
    no: ['нет', 'Нет.', 'нет, отмена', 'отмена', 'Отмена', 'не надо',
        'не нужно', 'не делай', 'стоп', 'нет, спасибо', 'не подтверждаю',
        'я передумал', 'да нет', 'нет, не надо, пожалуйста'],
    neither: ['данные', 'дата', 'нетто', 'интернет', 'да, купи ещё',
        'не знаю', 'так', 'пожалуйста', 'надо', 'отменили?.. что-то'],
  ),
  'uk': (
    yes: ['так', 'Так.', 'так, будь ласка', 'звісно', 'гаразд', 'добре',
        'підтверджую', 'Підтвердити', 'авжеж'],
    no: ['ні', 'Ні.', 'ні, дякую', 'не треба', 'скасувати', 'Скасувати',
        'стоп', 'так ні', 'ні, не так'],
    neither: ['також', 'нічого', 'така', 'так от я хотів', 'будь ласка'],
  ),
  'de': (
    yes: ['ja', 'Ja.', 'ja bitte', 'ja, danke', 'jawohl', 'klar', 'genau',
        'in Ordnung', 'Bestätigen', 'ich bestätige', 'mach es'],
    no: ['nein', 'Nein!', 'nein danke', 'abbrechen', 'Abbrechen', 'stopp',
        'lieber nicht', 'auf keinen Fall', 'ja nein', 'nö'],
    neither: ['ein', 'jahr', 'januar', 'kein Problem', 'jetzt', 'bitte',
        'ja, kauf 5', 'nicht mehr als 50 kaufen'],
  ),
  'fr': (
    yes: ['oui', 'Oui.', 'oui, merci', "d'accord", 'd’accord',
        'bien sûr', 'Confirmer', 'je confirme', 'vas-y', "oui, s'il vous plaît",
        'c’est bon'],
    no: ['non', 'Non.', 'non merci', 'Annuler', 'annule', 'arrête',
        'pas question', 'laisse tomber', 'oui non'],
    neither: ['nonante', 'ouille', 'pas mal du tout', 'merci', 'si possible'],
  ),
  'es': (
    yes: ['sí', 'Sí.', 'si', 'claro', 'claro que sí', 'vale', 'dale',
        'de acuerdo', 'Confirmar', 'sí, por favor', 'adelante'],
    no: ['no', 'No.', 'no, gracias', 'Cancelar', 'cancela', 'para',
        'no lo hagas', 'sí, no'],
    neither: ['ya', 'nos', 'noche', 'siempre', 'por favor', 'sí, compra 5'],
  ),
  'it': (
    yes: ['sì', 'Sì.', 'si', 'certo', 'va bene', "d'accordo", 'Conferma',
        'sì, grazie', 'procedi'],
    no: ['no', 'No.', 'no, grazie', 'Annulla', 'basta', 'non farlo',
        'lascia stare', 'sì no'],
    neither: ['nove', 'sito', 'grazie', 'non lo so'],
  ),
  'pt': (
    yes: ['sim', 'Sim.', 'sim, por favor', 'claro', 'pode', 'tá bom',
        'Confirmar', 'com certeza', 'isso mesmo'],
    no: ['não', 'Não.', 'nao', 'não, obrigado', 'Cancelar', 'pare',
        'deixa pra lá', 'sim, não'],
    neither: ['simples', 'nada disso', 'obrigado', 'pode ser que sim'],
  ),
  'pl': (
    yes: ['tak', 'Tak.', 'tak, proszę', 'jasne', 'oczywiście', 'Potwierdź',
        'potwierdzam', 'dobrze', 'na pewno', 'tak jest'],
    no: ['nie', 'Nie.', 'nie, dziękuję', 'Anuluj', 'nie rób tego',
        'tak nie', 'stop'],
    neither: ['taki', 'także', 'jak', 'jasno', 'proszę', 'nie wiem co'],
  ),
  'tr': (
    yes: ['evet', 'Evet.', 'EVET', 'tamam', 'olur', 'evet, lütfen',
        'Onaylamak', 'onaylıyorum', 'ONAYLIYORUM', 'kesinlikle'],
    no: ['hayır', 'Hayır.', 'HAYIR', 'hayir', 'İptal', 'İPTAL',
        'İptal etmek', 'iptal et', 'vazgeç', 'hayır, teşekkürler',
        'evet hayır', 'onaylama'],
    neither: ['ya', 'evetmiş', 'tamamen', 'iptaller', 'lütfen'],
  ),
  'ar': (
    yes: ['نعم', 'نعم.', 'نَعَم', 'أجل', 'اجل', 'حسنًا', 'حسنا', 'موافق',
        'تأكيد', 'نعم، من فضلك', 'تمام'],
    no: ['لا', 'لا.', 'لا، شكرًا', 'إلغاء', 'الغاء', 'يلغي', 'توقف',
        'لا تفعل', 'نعم لا'],
    neither: ['لاعب', 'نعمة', 'لا أعرف', 'شكرا', 'نعم اشتر ٥'],
  ),
  'hi': (
    yes: ['हाँ', 'हां', 'हाँ।', 'जी हाँ', 'हाँ जी', 'ठीक है', 'ज़रूर',
        'ज़रूर', 'पुष्टि करें', 'हाँ, कृपया', 'haan', 'haan ji',
        'theek hai'],
    no: ['नहीं', 'नहीं।', 'नही', 'ना', 'रद्द करें', 'रद्द करना', 'मत करो',
        'नहीं, धन्यवाद', 'हाँ नहीं', 'nahi', 'nahin', 'mat karo'],
    neither: ['हांगकांग', 'नहीं पता क्या', 'कृपया', 'nahi pata', 'haan bhai'],
  ),
  'id': (
    yes: ['ya', 'Ya.', 'iya', 'oke', 'baik', 'setuju', 'lanjutkan',
        'Konfirmasikan', 'ya, tolong', 'iya deh'],
    no: ['tidak', 'Tidak.', 'nggak', 'gak', 'Batalkan', 'batal', 'jangan',
        'tidak usah', 'tidak, terima kasih', 'ya tidak', 'tak'],
    neither: ['yang', 'tidaklah benar', 'tolong', 'ya, beli 5'],
  ),
  'vi': (
    yes: ['có', 'Có.', 'vâng', 'dạ', 'ừ', 'đúng rồi', 'được', 'đồng ý',
        'Xác nhận', 'vâng ạ', 'xác nhận đi'],
    no: ['không', 'Không.', 'Hủy', 'huỷ', 'hủy đi', 'dừng lại', 'thôi',
        'dạ không', 'có không', 'không, cảm ơn', 'khong'],
    neither: ['có thể', 'cô', 'cố', 'co', 'không biết', 'cảm ơn',
        'có mua 5'],
  ),
  'ja': (
    yes: ['はい', 'はい。', 'はい、お願いします', 'はいお願いします', 'ええ', 'うん',
        '了解', '了解しました', 'わかりました', '確認します', '確定',
        '確定してください', 'はい、大丈夫です', 'ＯＫ', 'オーケー'],
    no: ['いいえ', 'いいえ。', 'いいえ、結構です', 'キャンセル', 'キャンセルしてください',
        'やめて', 'やめてください', '中止', 'ううん', 'はい、いいえ', 'はいいいえ',
        '確定しない', 'だめ'],
    neither: ['はいって', 'はいる', 'いい', 'いいです', '結構です', '大丈夫',
        'お願いします', '確認して', 'うーん', 'そうですか', '是非'],
  ),
  'ko': (
    yes: ['네', '네.', '예', '네 네', '네네', '응', '좋아요', '확인', '확인하다',
        '진행해 주세요', '진행해주세요', '네, 괜찮아요', '알겠습니다'],
    no: ['아니요', '아니요.', '아니오', '아뇨', '취소', '취소해 주세요',
        '취소해주세요', '그만', '하지 마세요', '네 아니요', '아니요, 괜찮습니다',
        '확인 안 해'],
    neither: ['예약', '네가', '아니면', '안녕하세요', '안전', '괜찮아요', '주세요',
        '좋아해'],
  ),
  'zh': (
    yes: ['是', '是的', '是的。', '对', '好', '好的', '好啊', '可以', '确认',
        '確認', '确定', '没问题', '请确认', '嗯，好的', '是的确认'],
    no: ['否', '不', '不是', '不要', '取消', '請取消', '算了', '不用了', '不确认',
        '不确定', '是不是', '好不好', '确认取消'],
    neither: ['是吗', '好吗', '可以吗', '你好', '很好', '对吧', '谢谢', '嗯',
        '银行', '是非'],
  ),
};

/// The words between quotes in a translated text: «да», „ja“, “có”,
/// 「はい」, ‘예’, "yes".
List<String> _quoted(String text) => RegExp(
            r'[«“"„「‘]\s*([^«»“”"„「」‘’]+?)\s*[»”"“」’]')
        .allMatches(text)
        .map((m) => m[1]!.trim())
        .toList();

Map<String, String> _strings(String lang) {
  final raw = File('assets/i18n/$lang.json').readAsStringSync();
  final text = raw.startsWith('﻿') ? raw.substring(1) : raw;
  return (json.decode(text) as Map<String, dynamic>)
      .map((k, v) => MapEntry(k, v.toString()));
}

void main() {
  group('every language', () {
    for (final lang in _languages) {
      final c = _cases[lang]!;
      test('$lang: yes, no and neither', () {
        for (final t in c.yes) {
          expect(answer(t, lang), isTrue, reason: '$lang yes: «$t»');
        }
        for (final t in c.no) {
          expect(answer(t, lang), isFalse, reason: '$lang no: «$t»');
        }
        for (final t in c.neither) {
          expect(answer(t, lang), isNull, reason: '$lang neither: «$t»');
        }
      });
    }

    test('every language has cases', () {
      expect(_cases.keys.toSet(), _languages.toSet());
      expect(AnswerWords.wordsForTest.keys.toSet(), _languages.toSet());
    });

    test('each listed word, alone, is what its list says', () {
      AnswerWords.wordsForTest.forEach((lang, w) {
        for (final t in w.yes) {
          expect(answer(t, lang), isTrue, reason: '$lang yes: «$t»');
        }
        for (final t in w.no) {
          expect(answer(t, lang), isFalse, reason: '$lang no: «$t»');
        }
        for (final t in w.neutral) {
          expect(answer(t, lang), isNull, reason: '$lang neutral: «$t»');
        }
      });
    });

    test('an answer in another language than the app language is read too',
        () {
      // A Japanese speaker in an English app, a German one in a Russian app.
      expect(answer('はい', 'en'), isTrue);
      expect(answer('いいえ', 'en'), isFalse);
      expect(answer('ja', 'ru'), isTrue);
      expect(answer('nein', 'ru'), isFalse);
      expect(answer('evet', 'de'), isTrue);
      expect(answer('không', 'fr'), isFalse);
      expect(answer('نعم', null), isTrue);
      expect(answer('取消', null), isFalse);
      expect(answer('так', 'en'), isTrue); // Ukrainian yes
    });
  });

  group('words that mean different things in different languages', () {
    test('"tak": yes in Polish, no in Indonesian, never a yes otherwise', () {
      expect(answer('tak', 'pl'), isTrue);
      expect(answer('Tak.', 'pl-PL'), isTrue);
      expect(answer('tak', 'id'), isFalse);
      for (final lang in [null, 'en', 'ru', 'de', 'uk']) {
        expect(answer('tak', lang), isNull, reason: '$lang');
      }
      // Never a yes beside a yes; a no beside it is still a no.
      expect(answer('tak, yes', 'en'), isNull);
      expect(answer('tak nie', 'en'), isFalse);
      expect(answer('tak, nie', 'pl'), isFalse);
    });

    test('"ya": yes in Indonesian / English, not in Spanish or Turkish', () {
      expect(answer('ya', 'id'), isTrue);
      expect(answer('ya', 'en'), isTrue);
      expect(answer('ya', 'es'), isNull);
      expect(answer('ya, sí', 'es'), isNull);
      expect(answer('ya, basta', 'es'), isFalse);
      expect(answer('ya', 'tr'), isNull);
    });

    test('«так» is the Ukrainian yes, not the Russian "so"', () {
      expect(answer('так', 'uk'), isTrue);
      expect(answer('так', 'ru'), isNull);
      expect(answer('так точно', 'ru'), isTrue);
    });

    test('no other word is yes in one language and no in another', () {
      expect(AnswerWords.ambiguousWordsForTest, {'tak'});
    });
  });

  group('safety', () {
    test('a no always wins over a yes', () {
      for (final t in [
        'no, not yes', 'yes no', 'yes, cancel', 'да нет', 'да, отмена',
        'ja nein', 'oui non', 'sí, no', 'sim, não', 'evet hayır', 'نعم لا',
        'हाँ नहीं', 'ya tidak', 'dạ không', 'はい、いいえ', '네 아니요', '是不是',
        '确认取消', 'так ні', 'confirm stop', 'ok, abbrechen',
      ]) {
        expect(answer(t, 'en'), isFalse, reason: '«$t»');
      }
    });

    test('parts of words never match', () {
      for (final t in [
        'now', 'known', 'nobody', 'yesterday', 'eyes', 'ein', 'nine',
        'jak', 'jahr', 'nono', 'yesss', 'okk', 'siamo', 'nonna', 'tako',
        'данет', 'нетушки', 'дак', 'evetler', 'hayırlı', 'tidakk',
        'khôngkhí', 'iyaa', 'はいはいって', '네요', '예요', '不错', '好人',
      ]) {
        expect(answer(t, 'en'), isNull, reason: '«$t»');
      }
    });

    test('a request that only starts with yes is not a yes', () {
      for (final t in [
        'yes buy 100 SOL', 'да, купи на 100', 'ja, sende alles',
        'はい、全部送って', '是的，全部卖掉', 'evet hepsini sat',
        'ok send it to 0x1234', 'да 20',
      ]) {
        expect(answer(t, 'en'), isNull, reason: '«$t»');
      }
    });

    test('empty, punctuation only, politeness only and long texts', () {
      for (final t in [
        '', '   ', '...', '?!', '«»', '👍', 'please', 'спасибо', 'お願いします',
        'yes ' * 13,
      ]) {
        expect(answer(t, 'en'), isNull, reason: '«$t»');
      }
    });
  });

  group('spellings of one word are one word', () {
    test('case, punctuation and quotes', () {
      expect(AnswerWords.normalizeForTest('  «Да»!!!  '), 'да');
      expect(AnswerWords.normalizeForTest('Yes,please.'), 'yes please');
      expect(AnswerWords.normalizeForTest("Don't"), 'don t');
      expect(AnswerWords.normalizeForTest('はい、お願いします。'), 'はい お願いします');
      expect(AnswerWords.normalizeForTest('ＯＫ！'), 'ok');
    });

    test('Turkish İ / I, Arabic marks, Devanagari nukta / chandrabindu', () {
      expect(AnswerWords.normalizeForTest('İPTAL'), 'iptal');
      expect(AnswerWords.normalizeForTest('HAYIR'), 'hayir');
      expect(AnswerWords.normalizeForTest('hayır'), 'hayir');
      expect(AnswerWords.normalizeForTest('نَعَمْ'), 'نعم');
      expect(AnswerWords.normalizeForTest('إلغاء'), 'الغاء');
      expect(AnswerWords.normalizeForTest('हाँ'), AnswerWords.normalizeForTest('हां'));
      // ज़ written as one letter (U+095B) and as ज + nukta.
      expect(AnswerWords.normalizeForTest('ज़रूर'),
          AnswerWords.normalizeForTest('ज़रूर'));
      expect(AnswerWords.normalizeForTest('вперёд'), 'вперед');
    });
  });

  group('everything the app tells the user to say is understood', () {
    for (final lang in _languages) {
      test('$lang: the card hint, the «say yes» texts and the card buttons',
          () {
        final s = _strings(lang);

        // aiActionCardVoiceHint: «You can also say "yes" or "no"».
        final hint = _quoted(s['aiActionCardVoiceHint']!);
        expect(hint, hasLength(2), reason: '$lang: ${s['aiActionCardVoiceHint']}');
        expect(answer(hint[0], lang), isTrue, reason: '$lang «${hint[0]}»');
        expect(answer(hint[1], lang), isFalse, reason: '$lang «${hint[1]}»');

        // «Confirm it with the button or by saying "yes"».
        for (final key in [
          'asstCardOnScreen', 'asstCardOnScreenSpeech', 'asstCexCardBuy',
          'asstCexCardSell',
        ]) {
          for (final word in _quoted(s[key]!)) {
            expect(answer(word, lang), isTrue, reason: '$lang $key «$word»');
          }
        }
        for (final key in ['asstModeAutoPinOn', 'asstModeAutoPinOnF']) {
          expect(_quoted(s[key]!).any((w) => answer(w, lang) == true), isTrue,
              reason: '$lang $key: ${s[key]}');
        }

        // The card's own buttons, said aloud.
        expect(answer(s['aiControlConfirm']!, lang), isTrue,
            reason: '$lang ${s['aiControlConfirm']}');
        for (final key in ['policyEditCancel', 'cancel']) {
          expect(answer(s[key]!, lang), isFalse, reason: '$lang ${s[key]}');
        }
      });
    }
  });

  group('what the old Russian / English patterns matched is unchanged', () {
    // The patterns the assistant used before, word for word.
    final oldYes = RegExp(
      r'^(да|ага|угу|давай|подтверждаю|подтверди|подтвердить|верно|ок|окей|'
      r'хорошо|конечно|выполняй|yes|yeah|yep|sure|confirm|ok|okay|go ahead|'
      r'do it|proceed)'
      r'([\s,]+(да|давай|подтверждаю|подтверди|подтвердить|выполняй|конечно|'
      r'пожалуйста|yes|confirm|please|go ahead|do it))*$',
    );
    final oldNo = RegExp(
      r'^(нет|не надо|не нужно|не делай|отмена|отмени|отменить|отменяй|стоп|'
      r'стой|no|nope|cancel|stop|do not|dont)'
      r'([\s,]+(нет|не надо|не нужно|отмена|отмени|отменить|стоп|пожалуйста|'
      r'no|cancel|stop|please))*$',
    );
    final oldFollowUpCancel = RegExp(
        r'^(нет|не надо|не нужно|отмена|отмени|стоп|cancel|no|stop|never mind)'
        r'[\s.!]*$');
    String oldCard(String s) => s
        .toLowerCase()
        .replaceAll(RegExp('[.!?…«»"\'’]'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();

    const yesHeads = [
      'да', 'ага', 'угу', 'давай', 'подтверждаю', 'подтверди', 'подтвердить',
      'верно', 'ок', 'окей', 'хорошо', 'конечно', 'выполняй', 'yes', 'yeah',
      'yep', 'sure', 'confirm', 'ok', 'okay', 'go ahead', 'do it', 'proceed',
    ];
    const yesTails = [
      'да', 'давай', 'подтверждаю', 'подтверди', 'подтвердить', 'выполняй',
      'конечно', 'пожалуйста', 'yes', 'confirm', 'please', 'go ahead',
      'do it',
    ];
    const noHeads = [
      'нет', 'не надо', 'не нужно', 'не делай', 'отмена', 'отмени',
      'отменить', 'отменяй', 'стоп', 'стой', 'no', 'nope', 'cancel', 'stop',
      'do not', 'dont',
    ];
    const noTails = [
      'нет', 'не надо', 'не нужно', 'отмена', 'отмени', 'отменить', 'стоп',
      'пожалуйста', 'no', 'cancel', 'stop', 'please',
    ];

    List<String> corpus(List<String> heads, List<String> tails) => [
          for (final h in heads) ...[
            h,
            '${h[0].toUpperCase()}${h.substring(1)}.',
            '$h!',
            '«$h»',
            for (final t in tails) ...['$h, $t', '$h $t', '$h, $t, $t'],
          ],
        ];

    test('every old yes is still a yes', () {
      final texts = corpus(yesHeads, yesTails);
      for (final t in texts) {
        expect(oldYes.hasMatch(oldCard(t)), isTrue, reason: 'old: «$t»');
        for (final lang in ['ru', 'en', 'uk', 'de', 'ja']) {
          expect(answer(t, lang), isTrue, reason: '$lang «$t»');
        }
      }
    });

    test('every old no is still a no', () {
      final texts = corpus(noHeads, noTails);
      for (final t in texts) {
        expect(oldNo.hasMatch(oldCard(t)), isTrue, reason: 'old: «$t»');
        for (final lang in ['ru', 'en', 'uk', 'de', 'ja']) {
          expect(answer(t, lang), isFalse, reason: '$lang «$t»');
        }
      }
    });

    test('every old follow-up cancel is still a no', () {
      for (final w in [
        'нет', 'не надо', 'не нужно', 'отмена', 'отмени', 'стоп', 'cancel',
        'no', 'stop', 'never mind',
      ]) {
        for (final t in [w, '$w.', '$w!', '$w !..']) {
          expect(oldFollowUpCancel.hasMatch(t), isTrue, reason: 'old: «$t»');
          expect(AnswerWords.isNo(t, lang: 'ru'), isTrue, reason: '«$t»');
          expect(AnswerWords.isNo(t, lang: 'en'), isTrue, reason: '«$t»');
        }
      }
    });

    test('nothing the old patterns left alone became a yes', () {
      // Old: neither yes nor no. New: still not a yes (a no is safe).
      for (final t in [
        'да нет', 'yes no', 'да, купи', 'нет купи', 'ok google', 'okx',
        'данные', 'нетто', 'yesterday', 'now', 'подтверждаю 100',
      ]) {
        final o = oldCard(t);
        expect(oldYes.hasMatch(o) || oldNo.hasMatch(o), isFalse,
            reason: 'old: «$t»');
        expect(answer(t, 'ru'), isNot(isTrue), reason: '«$t»');
      }
    });
  });
}
