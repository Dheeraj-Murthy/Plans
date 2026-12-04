import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plans_app/features/tasks/models/task.dart';
import 'package:plans_app/features/tasks/providers/task_provider.dart';
import 'package:plans_app/shared/database/database_service.dart';
import '../shared/fake_database_service.dart';

ProviderContainer createContainer(DatabaseService db) {
  return ProviderContainer(
    overrides: [
      databaseServiceProvider.overrideWithValue(db),
    ],
  );
}

Future<void> waitForTasks(ProviderContainer c) async {
  c.read(tasksProvider);
  await Future(() {});
  await Future(() {});
}

void main() {
  group('TasksNotifier', () {
    test('starts with empty list', () async {
      final db = FakeDatabaseService();
      final container = createContainer(db);
      await waitForTasks(container);
      expect(container.read(tasksProvider), isEmpty);
      container.dispose();
    });

    test('addTask adds a task', () async {
      final db = FakeDatabaseService();
      final container = createContainer(db);
      await waitForTasks(container);
      await container.read(tasksProvider.notifier).addTask(title: 'Test task');
      expect(container.read(tasksProvider).length, 1);
      container.dispose();
    });

    test('toggleTask flips isCompleted', () async {
      final db = FakeDatabaseService();
      final container = createContainer(db);
      await waitForTasks(container);
      await container.read(tasksProvider.notifier).addTask(title: 'Toggle me');
      final added = container.read(tasksProvider).first;
      expect(added.isCompleted, false);
      container.read(tasksProvider.notifier).toggleTask(added.id);
      expect(container.read(tasksProvider).first.isCompleted, true);
      container.read(tasksProvider.notifier).toggleTask(added.id);
      expect(container.read(tasksProvider).first.isCompleted, false);
      container.dispose();
    });

    test('deleteTask removes task', () async {
      final db = FakeDatabaseService();
      final container = createContainer(db);
      await waitForTasks(container);
      await container.read(tasksProvider.notifier).addTask(title: 'Delete me');
      final added = container.read(tasksProvider).first;
      container.read(tasksProvider.notifier).deleteTask(added.id);
      expect(container.read(tasksProvider), isEmpty);
      container.dispose();
    });

    test('updateTask replaces task fields', () async {
      final db = FakeDatabaseService();
      final container = createContainer(db);
      await waitForTasks(container);
      await container.read(tasksProvider.notifier).addTask(title: 'Original');
      final original = container.read(tasksProvider).first;
      final updated = original.copyWith(
        title: 'Updated', priority: TaskPriority.high,
      );
      container.read(tasksProvider.notifier).updateTask(original.id, updated);
      expect(container.read(tasksProvider).first.title, 'Updated');
      expect(container.read(tasksProvider).first.priority, TaskPriority.high);
      container.dispose();
    });

    test('advanceMissedRecurringTasks rolls a missed daily task forward', () async {
      final db = FakeDatabaseService();
      final missed = await db.insertTask(
        title: 'Take pills',
        dueDate: DateTime.now().subtract(const Duration(days: 3)),
        recurrence: 'daily|1',
        priority: TaskPriority.critical.index,
      );
      final container = createContainer(db);
      await waitForTasks(container);
      await waitForTasks(container);

      final tasks = container.read(tasksProvider);
      expect(tasks.length, 1,
          reason: 'a missed occurrence moves forward in place; no new row');
      final rolled = tasks.single;
      expect(rolled.id, missed.id);
      expect(rolled.title, 'Take pills');
      expect(rolled.recurrence, 'daily|1');
      expect(rolled.isCompleted, false);
      expect(rolled.dueDate!.isAfter(DateTime.now()), true,
          reason: 'due date must be rolled forward into the future');

      // A second sweep must not move it again or add rows.
      final due = rolled.dueDate;
      await container.read(tasksProvider.notifier).advanceMissedRecurringTasks();
      expect(container.read(tasksProvider).length, 1);
      expect(container.read(tasksProvider).single.dueDate, due);
      container.dispose();
    });

    test('advanceMissedRecurringTasks skips tasks overdue within the grace period', () async {
      final db = FakeDatabaseService();
      final fresh = await db.insertTask(
        title: 'Just rang',
        dueDate: DateTime.now().subtract(const Duration(minutes: 5)),
        recurrence: 'daily|1',
        priority: TaskPriority.critical.index,
      );
      final container = createContainer(db);
      await waitForTasks(container);
      await waitForTasks(container);

      final tasks = container.read(tasksProvider);
      expect(tasks.length, 1, reason: 'no next occurrence spawned yet');
      expect(tasks.first.id, fresh.id);
      expect(tasks.first.recurrence, 'daily|1');
      container.dispose();
    });

    test('completeTask is idempotent and does not un-complete', () async {
      final db = FakeDatabaseService();
      final container = createContainer(db);
      await waitForTasks(container);
      await container.read(tasksProvider.notifier).addTask(title: 'Once');
      final id = container.read(tasksProvider).first.id;
      final n = container.read(tasksProvider.notifier);
      n.completeTask(id);
      n.completeTask(id);
      expect(container.read(tasksProvider).first.isCompleted, true);
      container.dispose();
    });

    test('advanceMissedRecurringTasks leaves on-time recurring tasks alone', () async {
      final db = FakeDatabaseService();
      await db.insertTask(
        title: 'Future daily',
        dueDate: DateTime.now().add(const Duration(hours: 1)),
        recurrence: 'daily|1',
      );
      final container = createContainer(db);
      await waitForTasks(container);
      await waitForTasks(container);

      expect(container.read(tasksProvider).length, 1);
      expect(container.read(tasksProvider).first.recurrence, 'daily|1');
      container.dispose();
    });

    test('toggleTask on a recurring task detaches recurrence from the completed original', () async {
      final db = FakeDatabaseService();
      final container = createContainer(db);
      await waitForTasks(container);
      await container.read(tasksProvider.notifier).addTask(
        title: 'Daily standup',
        dueDate: DateTime.now().add(const Duration(hours: 1)),
        recurrence: 'daily|1',
      );
      final original = container.read(tasksProvider).first;

      container.read(tasksProvider.notifier).toggleTask(original.id);
      await Future(() {});
      await Future(() {});

      final tasks = container.read(tasksProvider);
      expect(tasks.length, 2);
      final completed = tasks.firstWhere((t) => t.id == original.id);
      expect(completed.isCompleted, true);
      expect(completed.recurrence, isNull,
          reason: 'completed occurrence must not still own the series, or a '
              'later missed-recurrence sweep could roll it forward again '
              'and create a duplicate "next" task');

      final next = tasks.firstWhere((t) => t.id != original.id);
      expect(next.recurrence, 'daily|1');
      expect(next.isCompleted, false);

      // A sweep right after completing must not create a second "next" task.
      await container.read(tasksProvider.notifier).advanceMissedRecurringTasks();
      expect(container.read(tasksProvider).length, 2);
      container.dispose();
    });

    test('toggleTask on a task overdue by several periods jumps straight to a future occurrence', () async {
      // Regression test: completing a critical recurring task that's been
      // overdue for days must not create a next occurrence that's itself
      // still overdue — that forced the user to tap "Complete" once per
      // missed period, each time seeing what looked like the same alarm
      // reappear, because the un-caught-up row re-alarmed on the next
      // resume sweep instead of landing in the future immediately.
      final db = FakeDatabaseService();
      final container = createContainer(db);
      await waitForTasks(container);
      await container.read(tasksProvider.notifier).addTask(
        title: 'Take pills',
        dueDate: DateTime.now().subtract(const Duration(days: 3)),
        recurrence: 'daily|1',
        priority: TaskPriority.critical,
      );
      final original = container.read(tasksProvider).first;

      container.read(tasksProvider.notifier).toggleTask(original.id);
      await Future(() {});
      await Future(() {});

      final tasks = container.read(tasksProvider);
      expect(tasks.length, 2);
      final next = tasks.firstWhere((t) => t.id != original.id);
      expect(next.dueDate!.isAfter(DateTime.now()), true,
          reason: 'one completion must catch up past every missed period, '
              'not advance by a single day at a time');
      container.dispose();
    });

    test('two devices racing to complete the same recurring task do not create duplicate next-occurrence rows', () async {
      // Two separate TasksNotifier instances sharing one DatabaseService
      // model two devices that both loaded the same incomplete recurring
      // task before either had seen the other's change (the actual race:
      // each toggles from its own stale in-memory copy). Both must compute
      // the same deterministic next-occurrence id so only one row survives.
      final db = FakeDatabaseService();
      final seed = createContainer(db);
      await waitForTasks(seed);
      await seed.read(tasksProvider.notifier).addTask(
        title: 'Daily standup',
        dueDate: DateTime.now().add(const Duration(hours: 1)),
        recurrence: 'daily|1',
      );
      final original = seed.read(tasksProvider).first;
      seed.dispose();

      // Both devices load the same still-incomplete task independently,
      // before either toggles — this is what makes it a genuine race.
      final deviceA = createContainer(db);
      await waitForTasks(deviceA);
      final deviceB = createContainer(db);
      await waitForTasks(deviceB);

      deviceA.read(tasksProvider.notifier).toggleTask(original.id);
      deviceB.read(tasksProvider.notifier).toggleTask(original.id);
      await Future(() {});
      await Future(() {});
      await Future(() {});

      final rows = await db.getTasks();
      final nextRows = rows.where((t) => t.id != original.id).toList();
      expect(nextRows.length, 1,
          reason: 'both devices computed the next occurrence for the same '
              'completed task and must collapse into a single row instead '
              'of surviving as two "next occurrence" duplicates');

      deviceA.dispose();
      deviceB.dispose();
    });

    test('calendarExport survives recurrence: completing and missed-sweep', () async {
      final db = FakeDatabaseService();
      final container = createContainer(db);
      await waitForTasks(container);
      final n = container.read(tasksProvider.notifier);
      await n.addTask(
        title: 'Weekly review',
        dueDate: DateTime.now().add(const Duration(hours: 1)),
        recurrence: 'daily|1',
        calendarExport: true,
      );
      final original = container.read(tasksProvider).single;
      expect(original.calendarExport, true);

      n.toggleTask(original.id);
      await Future(() {});
      await Future(() {});
      final next = container.read(tasksProvider).firstWhere((t) => t.id != original.id);
      expect(next.calendarExport, true,
          reason: 'next occurrence must inherit the calendar opt-in');
      container.dispose();

      final db2 = FakeDatabaseService();
      final missed = await db2.insertTask(
        title: 'Client sync',
        dueDate: DateTime.now().subtract(const Duration(days: 2)),
        recurrence: 'daily|1',
        calendarExport: true,
      );
      final c2 = createContainer(db2);
      await waitForTasks(c2);
      await waitForTasks(c2);
      final rolled = c2.read(tasksProvider).single;
      expect(rolled.id, missed.id);
      expect(rolled.calendarExport, true,
          reason: 'rolling a missed task forward keeps the opt-in');
      c2.dispose();
    });

    test('addTask defaults calendarExport to false', () async {
      final db = FakeDatabaseService();
      final container = createContainer(db);
      await waitForTasks(container);
      await container.read(tasksProvider.notifier).addTask(title: 'wake up');
      expect(container.read(tasksProvider).single.calendarExport, false);
      container.dispose();
    });

    // test('clearCompleted removes only completed tasks', () async {
    //   final db = FakeDatabaseService();
    //   final container = createContainer(db);
    //   await waitForTasks(container);
    //   await container.read(tasksProvider.notifier).addTask(title: 'Keep me');
    //   await container.read(tasksProvider.notifier).addTask(title: 'Remove me');
    //   await container.read(tasksProvider.notifier).addTask(title: 'Also keep');
    //   final tasks = container.read(tasksProvider);
    //   container.read(tasksProvider.notifier).toggleTask(tasks[1].id);
    //   await container.read(tasksProvider.notifier).clearCompleted();
    //   expect(container.read(tasksProvider).length, 2);
    //   expect(container.read(tasksProvider).any((t) => t.title == 'Remove me'), false);
    //   container.dispose();
    // });
  });

  group('filteredTasksProvider', () {
    test('shows all tasks for inbox view', () async {
      final db = FakeDatabaseService();
      final container = createContainer(db);
      await waitForTasks(container);
      await container.read(tasksProvider.notifier).addTask(title: 'A');
      await container.read(tasksProvider.notifier).addTask(title: 'B');
      expect(container.read(filteredTasksProvider).length, 2);
      container.dispose();
    });
  });

  group('todayCountProvider', () {
    test('counts tasks due today', () async {
      final db = FakeDatabaseService();
      final container = createContainer(db);
      await waitForTasks(container);
      await container.read(tasksProvider.notifier).addTask(
        title: 'Due today', dueDate: DateTime.now(),
      );
      await container.read(tasksProvider.notifier).addTask(
        title: 'Due tomorrow', dueDate: DateTime.now().add(const Duration(days: 1)),
      );
      expect(container.read(todayCountProvider), 1);
      container.dispose();
    });
  });
}
