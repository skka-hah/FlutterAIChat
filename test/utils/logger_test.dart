import 'package:ai_chat/utils/logger.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('Logger', () {
    test('formats local timestamps with explicit timezone offset', () {
      final timestamp = DateTime.parse('2026-04-18T18:01:27.417336+08:00');
      final local = timestamp.toLocal();
      final formatted = Logger.formatTimestampForLog(timestamp);

      expect(formatted, startsWith(local.toIso8601String()));
      final offset = formatted.substring(local.toIso8601String().length);
      expect(offset, matches(RegExp(r'^[+-]\d{2}:[0-5]\d$')));
      if (local.timeZoneOffset == Duration.zero) {
        expect(offset, '+00:00');
      }
      expect(DateTime.parse(formatted).isAtSameMomentAs(timestamp), isTrue);
    });
  });
}
