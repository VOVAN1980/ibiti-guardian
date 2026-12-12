import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:ibiti_guardian/utils/guardian_logger.dart';
import 'package:http/http.dart' as http;
import 'package:ibiti_guardian/services/assistant/openai_http.dart';
import 'package:ibiti_guardian/services/settings/settings_service.dart';
import 'package:ibiti_guardian/services/assistant/api_key_provider.dart';

/// Thrown when the transcription API returns 429 after all retries.
class SttRateLimitException implements Exception {
  const SttRateLimitException();
  @override
  String toString() => 'Transcription API rate limit (429) after retries';
}

/// Sends recorded audio to OpenAI gpt-transcribe and returns the recognised
/// text. (gpt-4o-mini-transcribe, used before, shuts down on 2027-02-26.)
///
/// Cost: $0.0045 / minute of audio.
class TranscriptionService {
  TranscriptionService._();
  static final instance = TranscriptionService._();

  static const _log = GuardianLogger('STT');

  static const _endpoint = 'https://api.openai.com/v1/audio/transcriptions';
  static const _model = 'gpt-transcribe';

  /// Transcribe [audioBytes] (m4a/aac format from MicRecorderService).
  /// [languageCode] is sent as the expected language (e.g. 'ru', 'en').
  /// When [autoDetectLanguage] is true no language hint is sent, allowing a
  /// user to switch languages without changing the app setting first.
  /// Returns the transcript text, or null on failure.
  Future<String?> transcribe(Uint8List audioBytes,
      {String? languageCode, bool autoDetectLanguage = false}) async {
    final apiKey = await ApiKeyProvider.getOpenAiKey();
    if (apiKey == null) {
      _log.w('No API key available');
      return null;
    }

    // Detect language from settings if not explicitly provided.
    final String? lang = autoDetectLanguage
        ? null
        : languageCode ??
            SettingsService.instance.settings.languageCode
                .trim()
                .toLowerCase()
                .split('_')
                .first;

    _log.d(
      'Uploading ${audioBytes.length}B to $_model '
      '(lang=${lang ?? 'auto'})',
    );

    try {
      http.MultipartRequest buildRequest() {
        final request = http.MultipartRequest('POST', Uri.parse(_endpoint))
          ..headers['Authorization'] = 'Bearer $apiKey'
          ..fields['model'] = _model
          ..files.add(http.MultipartFile.fromBytes(
            'file',
            audioBytes,
            filename: 'audio.m4a',
          ));
        // gpt-transcribe takes a list of expected languages ('languages[]')
        // instead of the single 'language' field; never send both.
        if (lang != null && lang.isNotEmpty) {
          request.fields['languages[]'] = lang;
        }
        return request;
      }

      final sttStarted = DateTime.now();
      final streamed = await OpenAiHttp.send(buildRequest)
          .timeout(const Duration(seconds: 30));
      final body = await streamed.stream.bytesToString();

      if (streamed.statusCode == 200) {
        final transcript = transcriptFrom(body);
        _log.d(transcript == null
            ? 'No transcript text in the reply'
            : 'Transcript received');
        _log.i('[AiLatency] stt ms='
            '${DateTime.now().difference(sttStarted).inMilliseconds} '
            'bytes=${audioBytes.length}');
        return transcript;
      } else if (streamed.statusCode == 429) {
        _log.w('HTTP 429 — rate limited, retrying...');
        // Retry with backoff: 1s, 3s
        for (final delay in const [1, 3]) {
          await Future<void>.delayed(Duration(seconds: delay));
          final retryRes = await OpenAiHttp.send(buildRequest)
              .timeout(const Duration(seconds: 30));
          final retryBody = await retryRes.stream.bytesToString();
          if (retryRes.statusCode == 200) {
            final transcript = transcriptFrom(retryBody);
            _log.d('Transcript received after retry');
            return transcript;
          }
          if (retryRes.statusCode != 429) {
            _log.e('HTTP ${retryRes.statusCode} on retry');
            return null;
          }
          _log.w('Still 429, waiting ${delay}s more...');
        }
        // All retries exhausted
        _log.e('429 persists after retries');
        throw const SttRateLimitException();
      } else {
        _log.e('HTTP ${streamed.statusCode}');
        return null;
      }
    } catch (e) {
      if (e is SttRateLimitException) rethrow;
      _log.e('Exception', e);
      return null;
    }
  }

  /// The text of a gpt-transcribe JSON reply (`{"text": ..., "languages":
  /// [...]}`), or null when the reply has no usable text. Anything else in
  /// the body is never passed on as the user's words.
  @visibleForTesting
  static String? transcriptFrom(String body) {
    try {
      final decoded = jsonDecode(body);
      if (decoded is Map && decoded['text'] is String) {
        final text = (decoded['text'] as String).trim();
        return text.isEmpty ? null : text;
      }
    } catch (_) {}
    return null;
  }
}
