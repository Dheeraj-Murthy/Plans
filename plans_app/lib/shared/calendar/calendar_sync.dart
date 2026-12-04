import 'dart:async';
import 'dart:convert';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../features/tasks/models/task.dart';
import '../../features/tasks/providers/task_provider.dart';
import '../sync/sync_service.dart';
import 'google_calendar_api.dart';

/// Google Calendar event id for a task. Must be stable across devices so the
/// phone and laptop write the same event instead of one each. Task ids can
/// contain characters Calendar ids don't allow (and recurrence ids grow
/// long), so hash them: SHA-256 hex is 64 chars of [0-9a-f], which is valid
/// base32hex.
String calendarEventIdFor(String taskId) =>
    sha256.convert(utf8.encode(taskId)).toString();

String _date(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

/// Default length of a timed event (tasks only store a start time).
const calendarEventDuration = Duration(minutes: 30);

/// The event a task should have, or null if it shouldn't be on the calendar
/// (not tagged #cal, or no due date). Midnight means "date only" in this app,
/// so those become all-day events. Completed tasks keep their event, marked ✓.
Map<String, dynamic>? calendarEventFor(Task t) {
  if (!t.calendarExport || t.dueDate == null) return null;
  final due = t.dueDate!;
  final allDay = due.hour == 0 && due.minute == 0;
  final day = DateTime(due.year, due.month, due.day);
  return {
    'summary': t.isCompleted ? '✓ ${t.title}' : t.title,
    if (t.description != null && t.description!.isNotEmpty) 'description': t.description,
    'start': allDay
        ? {'date': _date(day)}
        : {'dateTime': due.toUtc().toIso8601String()},
    'end': allDay
        ? {'date': _date(DateTime(day.year, day.month, day.day + 1))}
        : {'dateTime': due.add(calendarEventDuration).toUtc().toIso8601String()},
    'status': 'confirmed',
    // The app already alarms/notifies; don't add calendar pop-ups on top.
    'reminders': {'useDefault': false},
    'extendedProperties': {
      'private': {'plansTaskId': t.id},
    },
  };
}

class CalendarSyncState {
  final bool enabled;
  final bool busy;
  final String? error;
  final DateTime? lastSynced;

  const CalendarSyncState({
    this.enabled = false,
    this.busy = false,
    this.error,
    this.lastSynced,
  });

  CalendarSyncState copyWith({
    bool? enabled,
    bool? busy,
    Object? error = _keep,
    DateTime? lastSynced,
  }) =>
      CalendarSyncState(
        enabled: enabled ?? this.enabled,
        busy: busy ?? this.busy,
        error: error == _keep ? this.error : error as String?,
        lastSynced: lastSynced ?? this.lastSynced,
      );
}

const _keep = Object();

final calendarClientProvider = Provider<CalendarClient>((ref) {
  final sync = ref.read(syncServiceProvider.notifier);
  const settingsFile = 'plans_calendar.json';
  return GoogleCalendarApi(
    isSignedIn: () => sync.isAuthenticated,
    headers: sync.googleAuthHeaders,
    requestScopes: sync.requestGoogleScopes,
    loadSharedCalendarId: () async {
      final json = await sync.readSharedSetting(settingsFile);
      return json?['calendar_id'] as String?;
    },
    saveSharedCalendarId: (id) =>
        sync.writeSharedSetting(settingsFile, {'calendar_id': id}),
  );
});

final calendarSyncProvider =
    NotifierProvider<CalendarSyncNotifier, CalendarSyncState>(CalendarSyncNotifier.new);

/// Keeps the "Plans" Google calendar in step with tasks tagged #cal.
///
/// Reconciles rather than hooking every mutation: compares each exported
/// task's event with what this device last sent (persisted fingerprints)
/// and sends only the difference. That also covers changes arriving from
/// the other device via Drive sync. Deleted (or un-tagged) tasks lose their
/// event; completed tasks keep it.
class CalendarSyncNotifier extends Notifier<CalendarSyncState> {
  static const _kEnabled = 'calendar_sync_enabled';
  static const _kCalendarId = 'calendar_sync_calendar_id';
  static const _kPushed = 'calendar_sync_pushed';
  static const debounce = Duration(seconds: 3);

  Timer? _timer;
  bool _running = false;
  bool _again = false;
  late Future<void> _loaded;
  String? _calendarId;
  Map<String, String> _pushed = {};

  @override
  CalendarSyncState build() {
    ref.onDispose(() => _timer?.cancel());
    ref.listen<List<Task>>(tasksProvider, (_, _) => scheduleSync());
    ref.listen<SyncStatus>(syncServiceProvider, (prev, next) {
      // Signed in (startup silent auth) or a Drive sync just finished.
      if (next == SyncStatus.idle) scheduleSync();
    });
    _loaded = _load();
    return const CalendarSyncState();
  }

  Future<void> _load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      _calendarId = prefs.getString(_kCalendarId);
      final raw = prefs.getString(_kPushed);
      if (raw != null) {
        _pushed = (jsonDecode(raw) as Map<String, dynamic>)
            .map((k, v) => MapEntry(k, v as String));
      }
      final enabled = prefs.getBool(_kEnabled) ?? false;
      state = state.copyWith(enabled: enabled);
      if (enabled) scheduleSync();
    } catch (e, st) {
      debugPrint('CalendarSync._load failed: $e\n$st');
    }
  }

  Future<void> _save() async {
    final prefs = await SharedPreferences.getInstance();
    if (_calendarId != null) await prefs.setString(_kCalendarId, _calendarId!);
    await prefs.setString(_kPushed, jsonEncode(_pushed));
  }

  /// Turns calendar export on (asking Google for calendar access) or off.
  /// Turning it off stops updates but leaves existing events in place.
  Future<void> setEnabled(bool on) async {
    await _loaded;
    final prefs = await SharedPreferences.getInstance();
    if (!on) {
      _timer?.cancel();
      await prefs.setBool(_kEnabled, false);
      state = state.copyWith(enabled: false, error: null);
      return;
    }
    final client = ref.read(calendarClientProvider);
    if (!client.isSignedIn) {
      state = state.copyWith(error: 'Connect Google above first.');
      return;
    }
    var granted = false;
    try {
      granted = await client.requestAccess();
    } catch (e, st) {
      debugPrint('CalendarSync.requestAccess failed: $e\n$st');
    }
    if (!granted) {
      state = state.copyWith(error: 'Calendar access was not granted.');
      return;
    }
    await prefs.setBool(_kEnabled, true);
    state = state.copyWith(enabled: true, error: null);
    await syncNow();
  }

  void scheduleSync() {
    if (!state.enabled) return;
    _timer?.cancel();
    _timer = Timer(debounce, () => unawaited(syncNow()));
  }

  Future<void> syncNow() async {
    if (_running) {
      _again = true;
      return;
    }
    _running = true;
    state = state.copyWith(busy: true);
    try {
      await _loaded;
      if (!state.enabled) return;
      // Never reconcile against the empty pre-load task list: it would look
      // like every task was deleted and wipe the calendar.
      await ref.read(tasksProvider.notifier).firstLoad;
      do {
        _again = false;
        await _reconcileOnce(allowRetry: true);
      } while (_again);
      state = state.copyWith(error: null, lastSynced: DateTime.now());
    } on CalendarAuthException catch (e) {
      state = state.copyWith(error: e.message);
    } catch (e, st) {
      debugPrint('CalendarSync.syncNow failed: $e\n$st');
      state = state.copyWith(error: 'Calendar sync failed. Will retry. ($e)');
    } finally {
      _running = false;
      state = state.copyWith(busy: false);
    }
  }

  Future<void> _reconcileOnce({required bool allowRetry}) async {
    final client = ref.read(calendarClientProvider);
    // Background run before startup sign-in finishes: just wait for the
    // sign-in listener to trigger the next run.
    if (!client.isSignedIn) return;

    final desired = <String, Map<String, dynamic>>{};
    for (final t in ref.read(tasksProvider)) {
      final body = calendarEventFor(t);
      if (body != null) desired[t.id] = body;
    }

    var toUpsert = desired.entries
        .where((e) => _pushed[e.key] != jsonEncode(e.value))
        .toList();
    var toDelete = _pushed.keys.where((id) => !desired.containsKey(id)).toList();
    if (toUpsert.isEmpty && toDelete.isEmpty) return;

    final previous = _calendarId;
    _calendarId = await client.ensurePlansCalendar(knownId: previous);
    if (previous != null && previous != _calendarId) {
      // Different calendar (deleted, or another Google account): nothing in
      // it is ours yet, so send everything again.
      _pushed.clear();
      toUpsert = desired.entries.toList();
      toDelete = [];
    }
    final calendarId = _calendarId!;

    try {
      for (final e in toUpsert) {
        await client.upsertEvent(calendarId, calendarEventIdFor(e.key), e.value);
        _pushed[e.key] = jsonEncode(e.value);
      }
      for (final id in toDelete) {
        await client.deleteEvent(calendarId, calendarEventIdFor(id));
        _pushed.remove(id);
      }
    } on CalendarMissingException {
      _calendarId = null;
      _pushed.clear();
      if (allowRetry) {
        await _save();
        return _reconcileOnce(allowRetry: false);
      }
      rethrow;
    } finally {
      await _save();
    }
  }
}
