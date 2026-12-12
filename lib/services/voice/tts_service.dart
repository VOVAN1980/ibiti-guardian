import 'dart:async';
import 'dart:io';
import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/foundation.dart';
import 'package:ibiti_guardian/utils/guardian_logger.dart';
import 'package:ibiti_guardian/services/voice/realtime_speech.dart';
import 'package:path_provider/path_provider.dart';
import 'package:ibiti_guardian/services/settings/settings_service.dart';
import 'package:ibiti_guardian/services/assistant/api_key_provider.dart';
import 'package:ibiti_guardian/models/jarvis_personality.dart';
import 'package:ibiti_guardian/services/assistant/voice_greeting_service.dart';
import 'package:ibiti_guardian/services/voice/ai_voice.dart';

/// Converts text to speech with OpenAI gpt-realtime-2.1-mini
/// ([RealtimeSpeechSession]) and plays it back.
///
/// tts-1 and gpt-4o-mini-tts, used before, shut down on 2027-01-06; the
/// "stable voice" (tts-1) switch went with them.
///
/// Supports two modes:
///   1. `speak(text)` — plays full text as single chunk.
///   2. `speakStream(chunks)` — streaming, plays chunks as they arrive
///      while the next chunk is already being voiced.
///
/// Cost: about $0.024 per minute of speech (audio output) plus $0.60/1M
/// text input tokens.
class TtsService {
  TtsService._();
  static final instance = TtsService._();

  static const _log = GuardianLogger('TTS');

  /// The approved conversational pace (sent as the realtime voice speed).
  static const double speechRate = 0.98;

  /// How long to wait for a WAV reply to finish playing: its own length plus
  /// 5 s. A fixed wait cut long replies or kept the mic closed too long.
  @visibleForTesting
  static Duration playbackTimeoutFor(Uint8List wav) {
    final pcmBytes = wav.length > 44 ? wav.length - 44 : 0;
    final ms = pcmBytes * 1000 ~/ (RealtimeSpeechSession.sampleRate * 2);
    return Duration(milliseconds: ms + 5000);
  }

  // The two voices offered in Settings (AiVoice): male cedar, female marin.
  // An older saved id is mapped to one of them by AiVoice.normalize. The
  // personality never picks the voice.
  static const _validVoices = {AiVoice.male, AiVoice.female};

  /// The voice sent to OpenAI for the saved [voiceId]: one of the two
  /// Settings voices.
  @visibleForTesting
  static String voiceFor(String? voiceId) {
    final voice = AiVoice.normalize(voiceId);
    return _validVoices.contains(voice) ? voice : AiVoice.male;
  }

  /// Voice style instructions. [character] is the personality
  /// description. In Russian the voice is described in the grammatical
  /// gender of the chosen voice ([female]); the English text is neutral.
  @visibleForTesting
  static String instructionsFor({
    required bool russian,
    required bool female,
    required String character,
  }) {
    // Earlier instructions asked for pauses between words, every syllable
    // pronounced separately and an even tone, which is exactly what made
    // the voice sound robotic. Numbers already arrive as words
    // (SpeechFormatter), so the voice only has to read them naturally.
    if (russian) {
      final person = female
          ? 'тёплая, уверенная, внимательная собеседница'
          : 'тёплый, уверенный, внимательный собеседник';
      return 'Ты — голос ассистента IBITI Guardian. '
          'Характер: $character. '
          'Говори как живой человек: $person, а не диктор и не робот. '
          'Интонация идёт от смысла: в вопросе голос поднимается, в '
          'утверждении спокойно опускается; суммы, итоги и предупреждения '
          'чуть выделяй голосом. '
          'Паузы делай только там, где в тексте точка, запятая или тире, а '
          'внутри фразы говори слитно и плавно, без остановок между словами. '
          'Темп обычный разговорный: не торопись и не растягивай слова. '
          'Числа в тексте уже записаны словами — читай их как написано, '
          'ясно и до конца, с естественным ударением: «три целых восемьдесят '
          'семь сотых», «шестнадцать центов», «плюс двенадцать процентов». '
          'Названия монет латиницей произноси так, как их называют трейдеры. '
          'Читай русский текст естественно, как носитель языка: с '
          'правильными ударениями и живой русской интонацией, без акцента и '
          'не переходи на английский. '
          'Сохраняй один и тот же голос и манеру во всех ответах.';
    }
    return 'You are the voice of the IBITI Guardian assistant. '
        'Character: $character. '
        'Sound like a real person: warm, confident and attentive, not a '
        'newsreader and not a robot. '
        'Let the meaning drive the intonation: rise on questions, settle on '
        'statements, and give amounts, totals and warnings a little emphasis. '
        'Pause only where the text has a period, comma or dash; within a '
        'phrase, speak smoothly with no gaps between words. '
        'Normal conversational pace: never rushed, never drawn out. '
        'Numbers are already written as words; read them as written, clearly '
        'and completely, with natural stress. '
        'Pronounce IBITI as "ih-BIT-ee" and coin tickers the way traders say '
        'them. '
        'Speak natural English only, and keep the same voice and manner in '
        'every reply.';
  }

  final AudioPlayer _player = AudioPlayer();
  bool _isSpeaking = false;
  ValueNotifier<bool> isSpeaking = ValueNotifier(false);

  /// Cancel flag — checked at every step to enable instant stop.
  bool _cancelled = false;

  /// Audio chunk queue for streaming playback.
  StreamController<Uint8List>? _chunkQueue;

  /// The realtime voice connection of the current [speak]/[speakStream].
  RealtimeSpeechSession? _session;

  JarvisPersonality get _activePersonality {
    try {
      final mode = VoiceGreetingService.instance.currentPersonaMode;
      switch (mode) {
        case VoicePersonaMode.companion:
          return SettingsService.instance.settings.jarvisPersonality;
        case VoicePersonaMode.analyst:
          return JarvisPersonality.analyst;
        case VoicePersonaMode.operator:
          return JarvisPersonality.silent;
        case VoicePersonaMode.alert:
          return JarvisPersonality.jarvis;
      }
    } catch (_) {
      return SettingsService.instance.settings.jarvisPersonality;
    }
  }

  /// Always the voice chosen in Settings ([AiVoice.current]).
  String _resolveVoice() {
    final voice = voiceFor(AiVoice.current);
    _log.d('_resolveVoice: saved='
        '${SettingsService.instance.settings.preferredAiVoiceId} '
        '→ using=$voice');
    return voice;
  }

  /// A new voice connection for one [speak]/[speakStream]; [stop] closes it.
  RealtimeSpeechSession _openSession(
      String apiKey, String voice, String instructions) {
    final session = RealtimeSpeechSession(
      apiKey: apiKey,
      voice: voice,
      style: instructions,
      speed: speechRate,
    );
    _session = session;
    return session;
  }

  Future<void> _closeSession(RealtimeSpeechSession session) async {
    if (identical(_session, session)) _session = null;
    await session.close();
  }

  String _resolveInstructions({String? languageCode}) {
    final appLang =
        (languageCode ?? SettingsService.instance.settings.languageCode)
            .trim()
            .toLowerCase();
    final personality = _activePersonality;
    final isRu = appLang.startsWith('ru');
    return instructionsFor(
      russian: isRu,
      female: AiVoice.isFemale,
      character:
          isRu ? personality.descriptionRu() : personality.descriptionEn(),
    );
  }

  // ── Streaming TTS ─────────────────────────────────────────────────────────
  // Accepts a stream of text chunks, voices each one while the previous one
  // plays, and plays audio chunks in order via a StreamController queue.

  /// Play speech from a stream of text chunks.
  /// The voice connection opens at once, while the first chunk is still
  /// being written; each chunk plays as soon as it is voiced.
  Future<void> speakStream(
    Stream<String> chunks, {
    String? languageCode,
  }) async {
    final apiKey = await ApiKeyProvider.getOpenAiKey();
    if (apiKey == null) {
      _log.w('No API key — cannot speak');
      return;
    }

    await stop();
    _cancelled = false;
    _isSpeaking = true;

    final queue = StreamController<Uint8List>();
    _chunkQueue = queue;

    // Start the playback consumer (plays chunks in order).
    final playbackDone = _consumeQueue(queue.stream);

    // Voice each chunk, add results to queue.
    final voice = _resolveVoice();
    final instructions = _resolveInstructions(languageCode: languageCode);
    final session = _openSession(apiKey, voice, instructions);
    unawaited(session.warmUp());
    final personality = _activePersonality.name;
    final language =
        languageCode ?? SettingsService.instance.settings.languageCode;

    _log.i('==== TTS STREAM REQUEST AUDIT ====');
    _log.i('Model: ${RealtimeSpeechSession.model}');
    _log.i('Voice: $voice');
    _log.i('Personality: $personality');
    _log.i('Language: $language');
    _log.i('Instructions: "$instructions"');
    _log.i('Engine: OpenAI TTS (no system fallback)');
    _log.i('==================================');

    int chunkIndex = 0;

    try {
      final iterator = StreamIterator(chunks);
      Future<Uint8List?>? nextTtsFuture;

      if (await iterator.moveNext()) {
        nextTtsFuture = _fetchTts(session, iterator.current);
      }

      while (nextTtsFuture != null) {
        if (_cancelled) break;

        final currentFuture = nextTtsFuture;
        nextTtsFuture = null;

        if (await iterator.moveNext()) {
          nextTtsFuture = _fetchTts(session, iterator.current);
        }

        chunkIndex++;
        _log.d('TTS chunk #$chunkIndex completed');

        final audioBytes = await currentFuture;
        if (_cancelled) break;

        if (audioBytes != null) {
          queue.add(audioBytes);
        }
      }
    } catch (e) {
      _log.e('speakStream chunk loop error', e);
    }

    // Signal end of chunks.
    if (!queue.isClosed) {
      await queue.close();
    }

    // Wait for all audio to finish playing.
    await playbackDone;
    await _closeSession(session);

    if (!_cancelled) {
      _isSpeaking = false;
      isSpeaking.value = false;
    }
  }

  /// Consumes audio chunks from the queue and plays them sequentially.
  Future<void> _consumeQueue(Stream<Uint8List> audioStream) async {
    bool firstChunk = true;

    await for (final bytes in audioStream) {
      if (_cancelled) break;

      try {
        // Try BytesSource first (works on Android).
        // Falls back to file-based playback if it fails.
        try {
          await _player.play(BytesSource(bytes));
        } catch (_) {
          // BytesSource not supported — write to temp file.
          final dir = await getTemporaryDirectory();
          final file = File('${dir.path}/guardian_tts_chunk.wav');
          await file.writeAsBytes(bytes);
          await _player.play(DeviceFileSource(file.path));
        }

        if (firstChunk) {
          // NOW audio is actually playing → signal mouth animation.
          isSpeaking.value = true;
          firstChunk = false;
        }

        // Wait for this chunk to finish playing.
        try {
          await _player.onPlayerComplete.first.timeout(
            playbackTimeoutFor(bytes),
          );
        } on TimeoutException {
          _log.d('Chunk playback timeout — continuing');
        }
      } catch (e) {
        _log.e('_consumeQueue playback error', e);
      }
    }
  }

  /// Voiced audio (WAV bytes) for one text chunk, or null on failure.
  Future<Uint8List?> _fetchTts(
      RealtimeSpeechSession session, String text) async {
    try {
      final truncated =
          text.length > 1000 ? '${text.substring(0, 1000)}…' : text;
      return await session.synthesize(truncated);
    } catch (e) {
      _log.e('_fetchTts error', e);
      return null;
    }
  }

  // ── Single-shot TTS ───────────────────────────────────────────────────────

  /// Speak [text]. Returns after playback completes.
  /// Truncates to 1000 chars to keep latency and cost bounded.
  Future<void> speak(String text, {String? languageCode}) async {
    if (text.isEmpty) return;
    final apiKey = await ApiKeyProvider.getOpenAiKey();
    if (apiKey == null) {
      _log.w('No API key — cannot speak');
      return;
    }

    // Stop any existing playback.
    await stop();

    final truncated = text.length > 1200 ? '${text.substring(0, 1200)}…' : text;
    final voice = _resolveVoice();
    final instructions = _resolveInstructions(languageCode: languageCode);
    final personality = _activePersonality.name;
    final language =
        languageCode ?? SettingsService.instance.settings.languageCode;

    _log.i('==== TTS REQUEST AUDIT ====');
    _log.i('Model: ${RealtimeSpeechSession.model}');
    _log.i('Voice: $voice');
    _log.i('Personality: $personality');
    _log.i('Language: $language');
    _log.i('Instructions: "$instructions"');
    _log.i('Engine: OpenAI TTS (no system fallback)');
    _log.i('===========================');

    _log.d('Speaking (${truncated.length} chars, voice=$voice)');

    final session = _openSession(apiKey, voice, instructions);
    _cancelled = false;
    try {
      _isSpeaking = true;
      // NOTE: isSpeaking.value stays false here intentionally.
      // We only set it to true AFTER audio actually starts playing,
      // so the Orb mouth animation is synchronized with real audio.

      final audio = await session.synthesize(truncated);
      if (audio == null || _cancelled) return;

      // Write the WAV to a temp file then play — audioplayers needs a file.
      final dir = await getTemporaryDirectory();
      final file = File('${dir.path}/guardian_tts.wav');
      await file.writeAsBytes(audio);
      if (_cancelled) return;

      await _player.play(DeviceFileSource(file.path));
      // NOW audio is actually playing → signal mouth animation.
      isSpeaking.value = true;

      // Wait for playback to complete (with timeout safety net).
      try {
        await _player.onPlayerComplete.first.timeout(
          playbackTimeoutFor(audio),
        );
      } on TimeoutException catch (_) {
        _log.d('Playback timeout — continuing');
      }

      _log.d('Playback complete');
    } catch (e) {
      _log.e('speak() error', e);
    } finally {
      await _closeSession(session);
      _isSpeaking = false;
      isSpeaking.value = false;
    }
  }

  /// Stop current playback immediately.
  /// Cancels streaming queue, stops player, resets state.
  Future<void> stop() async {
    _cancelled = true;

    // Close the chunk queue to unblock _consumeQueue.
    if (_chunkQueue != null && !_chunkQueue!.isClosed) {
      _chunkQueue!.close();
    }
    _chunkQueue = null;

    final session = _session;
    _session = null;
    if (session != null) unawaited(session.close());

    try {
      await _player.stop();
    } catch (e) {
      _log.w('player stop failed', e);
    }
    _isSpeaking = false;
    isSpeaking.value = false;
  }

  bool get isCurrentlySpeaking => _isSpeaking;

  void dispose() {
    _player.dispose();
    isSpeaking.dispose();
  }
}
