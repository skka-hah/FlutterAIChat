import 'package:ai_chat/models/personal_task.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('PersonalTaskRecurrence parsing', () {
    test('parses valid wire values case-insensitively and rejects invalid ones',
        () {
      expect(PersonalTaskRecurrence.tryParse('once'),
          PersonalTaskRecurrence.once);
      expect(PersonalTaskRecurrence.tryParse('DAILY'),
          PersonalTaskRecurrence.daily);
      expect(PersonalTaskRecurrence.tryParse(' weekdays '),
          PersonalTaskRecurrence.weekdays);
      expect(PersonalTaskRecurrence.tryParse('weekly'),
          PersonalTaskRecurrence.weekly);
      expect(PersonalTaskRecurrence.tryParse('monthly'), isNull);
      expect(PersonalTaskRecurrence.tryParse(''), isNull);
      expect(PersonalTaskRecurrence.tryParse(42), isNull);
      expect(PersonalTaskRecurrence.tryParse(null), isNull);

      expect(PersonalTaskRecurrence.fromStorage('daily'),
          PersonalTaskRecurrence.daily);
      expect(PersonalTaskRecurrence.fromStorage('unknown'),
          PersonalTaskRecurrence.once);
      expect(PersonalTaskRecurrence.fromStorage(null),
          PersonalTaskRecurrence.once);
    });
  });

  group('PersonalTaskRecurrence.nextRunAt', () {
    test('once never computes a next run', () {
      final previous = DateTime(2026, 6, 1, 8, 30);
      expect(
        PersonalTaskRecurrence.once.nextRunAt(
          previous,
          previous.add(const Duration(minutes: 5)),
        ),
        isNull,
      );
    });

    test('daily preserves local wall-clock time and skips missed days offline',
        () {
      final monday = DateTime(2026, 6, 1, 8, 15, 30); // Monday

      // Normal run finishing shortly after scheduled time -> Tuesday 08:15:30
      expect(
        PersonalTaskRecurrence.daily.nextRunAt(
          monday,
          DateTime(2026, 6, 1, 8, 20),
        ),
        DateTime(2026, 6, 2, 8, 15, 30),
      );

      // Exact boundary -> advances to next day
      expect(
        PersonalTaskRecurrence.daily.nextRunAt(monday, monday),
        DateTime(2026, 6, 2, 8, 15, 30),
      );

      // Clock behind previousRunAt -> still strictly after previousRunAt
      expect(
        PersonalTaskRecurrence.daily.nextRunAt(
          monday,
          DateTime(2026, 5, 31, 22, 0),
        ),
        DateTime(2026, 6, 2, 8, 15, 30),
      );

      // Offline for 3 days, waking up Thursday before 08:15:30 -> Thursday 08:15:30
      expect(
        PersonalTaskRecurrence.daily.nextRunAt(
          monday,
          DateTime(2026, 6, 4, 7, 30),
        ),
        DateTime(2026, 6, 4, 8, 15, 30),
      );

      // Offline for 3 days, waking up Thursday after 08:15:30 -> Friday 08:15:30
      expect(
        PersonalTaskRecurrence.daily.nextRunAt(
          monday,
          DateTime(2026, 6, 4, 9, 0),
        ),
        DateTime(2026, 6, 5, 8, 15, 30),
      );
    });

    test('weekdays skips weekends and missed past windows cleanly', () {
      final friday = DateTime(2026, 6, 5, 9, 0); // Friday
      expect(friday.weekday, DateTime.friday);

      // Friday run completes -> Monday 09:00
      final nextFromFriday = PersonalTaskRecurrence.weekdays.nextRunAt(
        friday,
        DateTime(2026, 6, 5, 9, 5),
      )!;
      expect(nextFromFriday, DateTime(2026, 6, 8, 9, 0));
      expect(nextFromFriday.weekday, DateTime.monday);

      // Device wakes on Sunday morning -> Monday 09:00
      expect(
        PersonalTaskRecurrence.weekdays.nextRunAt(
          friday,
          DateTime(2026, 6, 7, 7, 0),
        ),
        DateTime(2026, 6, 8, 9, 0),
      );

      // Device offline until next Wednesday before 09:00 -> Wednesday 09:00
      expect(
        PersonalTaskRecurrence.weekdays.nextRunAt(
          friday,
          DateTime(2026, 6, 10, 8, 0),
        ),
        DateTime(2026, 6, 10, 9, 0),
      );

      // Device offline until next Wednesday after 09:00 -> Thursday 09:00
      expect(
        PersonalTaskRecurrence.weekdays.nextRunAt(
          friday,
          DateTime(2026, 6, 10, 10, 0),
        ),
        DateTime(2026, 6, 11, 9, 0),
      );

      // Edge case: initial anchor scheduled on Saturday -> Monday
      final saturday = DateTime(2026, 6, 6, 8, 0);
      expect(saturday.weekday, DateTime.saturday);
      expect(
        PersonalTaskRecurrence.weekdays.nextRunAt(
          saturday,
          DateTime(2026, 6, 6, 8, 5),
        ),
        DateTime(2026, 6, 8, 8, 0),
      );
    });

    test('weekly keeps the same local weekday and skips missed weeks', () {
      final wednesday = DateTime(2026, 6, 3, 7, 45); // Wednesday
      expect(wednesday.weekday, DateTime.wednesday);

      // Normal completion -> next Wednesday
      expect(
        PersonalTaskRecurrence.weekly.nextRunAt(
          wednesday,
          DateTime(2026, 6, 3, 8, 0),
        ),
        DateTime(2026, 6, 10, 7, 45),
      );

      // Offline 3 weeks, waking up on the 3rd Wednesday before 07:45
      expect(
        PersonalTaskRecurrence.weekly.nextRunAt(
          wednesday,
          DateTime(2026, 6, 24, 7, 0),
        ),
        DateTime(2026, 6, 24, 7, 45),
      );

      // Offline 3 weeks, waking up on the 3rd Wednesday after 07:45 -> 4th Wednesday
      expect(
        PersonalTaskRecurrence.weekly.nextRunAt(
          wednesday,
          DateTime(2026, 6, 24, 8, 0),
        ),
        DateTime(2026, 7, 1, 7, 45),
      );

      // Waking on Friday -> following Wednesday
      expect(
        PersonalTaskRecurrence.weekly.nextRunAt(
          wednesday,
          DateTime(2026, 6, 12, 12, 0),
        ),
        DateTime(2026, 6, 17, 7, 45),
      );
    });

    test('preserves local wall-clock time across UTC inputs and month/year ends',
        () {
      final yearEnd = DateTime(2026, 12, 31, 23, 30);
      expect(
        PersonalTaskRecurrence.daily.nextRunAt(
          yearEnd,
          DateTime(2026, 12, 31, 23, 35),
        ),
        DateTime(2027, 1, 1, 23, 30),
      );

      // UTC anchor converts to local wall-clock time and returns strictly future instant.
      final utcAnchor = DateTime.utc(2026, 3, 7, 16, 0);
      final localAnchor = utcAnchor.toLocal();
      final next = PersonalTaskRecurrence.daily.nextRunAt(
        utcAnchor,
        utcAnchor.add(const Duration(minutes: 10)),
      )!;
      expect(next.isUtc, isFalse);
      expect(next.hour, localAnchor.hour);
      expect(next.minute, localAnchor.minute);
      expect(next.isAfter(utcAnchor.add(const Duration(minutes: 10))), isTrue);
    });
  });
}
