// Live check of the assistant's voice against the real OpenAI Realtime API.
// Skipped unless OPENAI_LIVE_KEY_FILE points at a JSON file with "apiKey".
// Costs about one cent. Writes the WAVs to OPENAI_LIVE_OUT (optional).
//
// Run: OPENAI_LIVE_KEY_FILE=secrets/openai.json OPENAI_LIVE_OUT=<dir> \
//      flutter test test/services/voice/realtime_speech_live_test.dart

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ibiti_guardian/services/voice/realtime_speech.dart';
import 'package:ibiti_guardian/services/voice/speech_formatter.dart';
import 'package:ibiti_guardian/services/voice/tts_service.dart';

void main() {
  final keyFile = Platform.environment['OPENAI_LIVE_KEY_FILE'];
  final outDir = Platform.environment['OPENAI_LIVE_OUT'];

  test('voices Russian and English replies through gpt-realtime-2.1-mini',
      () async {
    final key = (jsonDecode(File(keyFile!).readAsStringSync())
        as Map<String, dynamic>)['apiKey'] as String;

    final cases = [
      (
        'ru_cedar',
        'cedar',
        SpeechFormatter.normalize(
            'На счёте 15,08 USDT. Комиссия сети 0,3 доллара. Отправить?',
            lang: 'ru'),
        TtsService.instructionsFor(
            russian: true,
            female: false,
            character: 'Объясняет ясно и точно, без выдумок'),
      ),
      (
        'en_marin',
        'marin',
        SpeechFormatter.normalize(
            'Your balance is 15.08 USDT. The network fee is 0.3 dollars.',
            lang: 'en'),
        TtsService.instructionsFor(
            russian: false,
            female: true,
            character: 'Clear, accurate answers, never guesses'),
      ),
      (
        'ru_marin_swap',
        'marin',
        SpeechFormatter.normalize(
            'Обменять 0,00972158 BTC на 1250,75 USDT? Курс 128 657,4 доллара, '
            'изменение за сутки плюс 2,4%.',
            lang: 'ru'),
        TtsService.instructionsFor(
            russian: true,
            female: true,
            character: 'Объясняет ясно и точно, без выдумок'),
      ),
      (
        'ru_cedar_warning',
        'cedar',
        SpeechFormatter.normalize(
            'Осторожно: этот сайт просит безлимитный доступ к вашим USDT. '
            'Я бы отклонил запрос.',
            lang: 'ru'),
        TtsService.instructionsFor(
            russian: true,
            female: false,
            character: 'Объясняет ясно и точно, без выдумок'),
      ),
    ];

    for (final (id, voice, text, style) in cases) {
      final session = RealtimeSpeechSession(
        apiKey: key,
        voice: voice,
        style: style,
        speed: TtsService.speechRate,
      );
      final started = DateTime.now();
      final wav = await session.synthesize(text);
      final ms = DateTime.now().difference(started).inMilliseconds;
      await session.close();

      // Null here would mean the reading did not match the text twice.
      expect(wav, isNotNull, reason: id);
      final seconds = (wav!.length - 44) / (RealtimeSpeechSession.sampleRate * 2);
      // ignore: avoid_print
      print('$id: ${seconds.toStringAsFixed(1)} s of audio in $ms ms\n'
          '  text: $text\n  said: ${session.lastTranscript}');
      expect(seconds, greaterThan(2), reason: id);
      if (outDir != null) {
        File('$outDir/$id.wav')
          ..createSync(recursive: true)
          ..writeAsBytesSync(wav);
      }
    }
  }, skip: keyFile == null ? 'set OPENAI_LIVE_KEY_FILE to run' : false,
      timeout: const Timeout(Duration(minutes: 2)));
}
