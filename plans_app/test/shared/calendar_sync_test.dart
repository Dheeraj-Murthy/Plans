import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plans_app/features/tasks/models/task.dart';
import 'package:plans_app/features/tasks/providers/task_provider.dart';
import 'package:plans_app/shared/calendar/calendar_sync.dart';
import 'package:plans_app/shared/calendar/google_calendar_api.dart';
import 'package:plans_app/shared/database/database_service.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../shared/fake_database_service.dart';

class FakeCalendarClient implements CalendarClient {
  bool signedIn = true;
  bool grant = true;
  final events = <String, Map<String, dynamic>>{};
  int upserts = 0;
  int deletes = 0;
  int calendarsCreated = 0;

  @override
  bool get isSignedIn => signedIn;

  @override
  Future<bool> requestAccess() async => grant;

  @override
  Future<String> ensurePlansCalendar({String? knownId}) async {
    if (knownId != null) return knownId;
    calendarsCreated++;
    return 'plans-cal';
  }

  @override
  Future<void> upsertEvent(String calendarId, String eventId, Map<String, dynamic> body) async {
    upserts++;
    events[eventId] = body;
  }

  @override
  Future<void> deleteEvent(String calendarId, String eventId) async {
    deletes++;
    events.remove(eventId);
  }
}

void main() {
  group('calendarEventFor', () {
    test('untagged or undated tasks have no event', () {
      expect(calendarEventFor(Task(id: 'a', title: 'wake up', dueDate: DateTime(2026, 12, 5, 9))), isNull);
      expect(calendarEventFor(Task(id: 'b', title: 'x', calendarExport: true)), isNull);
    });

    test('timed task → 30 min event in UTC', () {
      final due = DateTime(2026, 12, 5, 15, 0);
      final e = calendarEventFor(Task(id: 'c', title: 'Presentation', dueDate: due, calendarExport: true))!;
      expect(e['summary'], 'Presentation');
      expect(e['start'], {'dateTime': due.toUtc().toIso8601String()});
      expect(e['end'], {'dateTime': due.add(const Duration(minutes: 30)).toUtc().toIso8601String()});
    });

    test('midnight due date → all-day event', () {
      final e = calendarEventFor(Task(id: 'd', title: 'Deadline', dueDate: DateTime(2026, 12, 31), calendarExport: true))!;
      expect(e['start'], {'date': '2026-12-31'});
      expect(e['end'], {'date': '2027-01-01'});
    });

    test('completed task keeps its event, marked ✓', () {
      final e = calendarEventFor(Task(
        id: 'e', title: 'Meeting', dueDate: DateTime(2026, 12, 5, 10),
        calendarExport: true, isCompleted: true,
      ))!;
      expect(e['summary'], '✓ Meeting');
    });
  });

  test('calendarEventIdFor is stable and valid base32hex', () {
    final a = calendarEventIdFor('c19e2a85-1111_next_1764563400000_next_1764649800000');
    expect(a, calendarEventIdFor('c19e2a85-1111_next_1764563400000_next_1764649800000'));
    expect(RegExp(r'^[0-9a-v]{5,1024}$').hasMatch(a), true);
    expect(a, isNot(calendarEventIdFor('other')));
  });

  group('CalendarSyncNotifier', () {
    late FakeDatabaseService db;
    late FakeCalendarClient cal;
    late ProviderContainer c;

    Future<void> start({bool enabled = true}) async {
      SharedPreferences.setMockInitialValues({'calendar_sync_enabled': enabled});
      db = FakeDatabaseService();
      cal = FakeCalendarClient();
      c = ProviderContainer(overrides: [
        databaseServiceProvider.overrideWithValue(db),
        calendarClientProvider.overrideWithValue(cal),
      ]);
      c.read(tasksProvider);
      c.read(calendarSyncProvider);
      await c.read(tasksProvider.notifier).firstLoad;
      await Future(() {});
    }

    tearDown(() => c.dispose());

    Future<Task> add(String title, {bool cal = false, DateTime? due}) =>
        c.read(tasksProvider.notifier).addTask(
              title: title,
              dueDate: due ?? DateTime.now().add(const Duration(days: 1)),
              calendarExport: cal,
            );

    test('pushes only #cal tasks, once', () async {
      await start();
      await add('wake up');
      final meeting = await add('meeting', cal: true);
      await c.read(calendarSyncProvider.notifier).syncNow();

      expect(cal.events.keys, [calendarEventIdFor(meeting.id)]);
      expect(cal.upserts, 1);

      await c.read(calendarSyncProvider.notifier).syncNow();
      expect(cal.upserts, 1, reason: 'unchanged task is not re-sent');
    });

    test('edit re-sends, complete keeps event, delete removes it', () async {
      await start();
      final t = await add('meeting', cal: true);
      final n = c.read(calendarSyncProvider.notifier);
      await n.syncNow();
      final id = calendarEventIdFor(t.id);

      c.read(tasksProvider.notifier).updateTask(t.id, t.copyWith(title: 'team meeting'));
      await n.syncNow();
      expect(cal.events[id]!['summary'], 'team meeting');

      c.read(tasksProvider.notifier).toggleTask(t.id);
      await n.syncNow();
      expect(cal.events[id]!['summary'], '✓ team meeting');

      c.read(tasksProvider.notifier).deleteTask(t.id);
      await n.syncNow();
      expect(cal.events.containsKey(id), false);
      expect(cal.deletes, 1);
    });

    test('removing the #cal flag deletes the event', () async {
      await start();
      final t = await add('demo', cal: true);
      final n = c.read(calendarSyncProvider.notifier);
      await n.syncNow();
      c.read(tasksProvider.notifier).updateTask(t.id, t.copyWith(calendarExport: false));
      await n.syncNow();
      expect(cal.events, isEmpty);
    });

    test('disabled: sends nothing', () async {
      await start(enabled: false);
      await add('meeting', cal: true);
      await c.read(calendarSyncProvider.notifier).syncNow();
      expect(cal.upserts, 0);
    });

    test('enabling asks for access, then catches up existing tasks', () async {
      await start(enabled: false);
      await add('meeting', cal: true);
      await c.read(calendarSyncProvider.notifier).setEnabled(true);
      expect(c.read(calendarSyncProvider).enabled, true);
      expect(cal.events.length, 1);
    });

    test('access refused: stays off with an error', () async {
      await start(enabled: false);
      cal.grant = false;
      await c.read(calendarSyncProvider.notifier).setEnabled(true);
      final s = c.read(calendarSyncProvider);
      expect(s.enabled, false);
      expect(s.error, isNotNull);
    });

    test('not signed in yet: skips quietly, no error', () async {
      await start();
      cal.signedIn = false;
      await add('meeting', cal: true);
      await c.read(calendarSyncProvider.notifier).syncNow();
      expect(cal.upserts, 0);
      expect(c.read(calendarSyncProvider).error, isNull);
    });
  });
}
