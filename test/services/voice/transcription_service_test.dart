// TranscriptionService.transcriptFrom: only the "text" of a gpt-transcribe
// reply ever reaches the assistant as the user's words.
//
// Run: flutter test test/services/voice/transcription_service_test.dart

import 'package:flutter_test/flutter_test.dart';
import 'package:ibiti_guardian/services/voice/transcription_service.dart';

void main() {
  group('TranscriptionService.transcriptFrom', () {
    test('takes the text of a gpt-transcribe reply', () {
      expect(
          TranscriptionService.transcriptFrom(
              '{"text":" Сколько у меня USDT? ","languages":[{"code":"ru"}]}'),
          'Сколько у меня USDT?');
    });

    test('a reply without a text field gives nothing', () {
      expect(
          TranscriptionService.transcriptFrom(
              '{"error":{"message":"server busy"}}'),
          isNull);
      expect(TranscriptionService.transcriptFrom('{"text":null}'), isNull);
      expect(TranscriptionService.transcriptFrom('{"text":42}'), isNull);
      expect(TranscriptionService.transcriptFrom('[]'), isNull);
    });

    test('an empty text gives nothing', () {
      expect(TranscriptionService.transcriptFrom('{"text":"   "}'), isNull);
    });

    test('a body that is not JSON is never passed on', () {
      expect(TranscriptionService.transcriptFrom('Internal error'), isNull);
      expect(TranscriptionService.transcriptFrom(''), isNull);
    });
  });
}
