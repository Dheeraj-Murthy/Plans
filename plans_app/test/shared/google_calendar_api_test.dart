import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:plans_app/shared/calendar/google_calendar_api.dart';

void main() {
  late List<String> calls;
  late int refreshes;

  GoogleCalendarApi api(Future<http.Response> Function(http.Request) handler) {
    calls = [];
    refreshes = 0;
    return GoogleCalendarApi(
      isSignedIn: () => true,
      headers: ({bool refresh = false}) async {
        if (refresh) refreshes++;
        return {'Authorization': 'Bearer t$refreshes'};
      },
      requestScopes: (_) async => true,
      client: MockClient((req) {
        calls.add('${req.method} ${req.url.path}');
        return handler(req);
      }),
    );
  }

  test('upsert: PUT 404 → POST with the event id', () async {
    final a = api((req) async {
      if (req.method == 'PUT') return http.Response('{}', 404);
      expect(jsonDecode(req.body)['id'], 'abc123');
      return http.Response('{}', 200);
    });
    await a.upsertEvent('cal@group.calendar.google.com', 'abc123', {'summary': 'x'});
    expect(calls, [
      'PUT /calendar/v3/calendars/cal@group.calendar.google.com/events/abc123',
      'POST /calendar/v3/calendars/cal@group.calendar.google.com/events',
    ]);
  });

  test('401 retries once with a refreshed token', () async {
    var n = 0;
    final a = api((req) async {
      n++;
      if (n == 1) return http.Response('{}', 401);
      expect(req.headers['Authorization'], 'Bearer t1');
      return http.Response('{}', 200);
    });
    await a.upsertEvent('c', 'e1234', {'summary': 'x'});
    expect(refreshes, 1);
  });

  test('delete treats 404/410 as done', () async {
    await api((_) async => http.Response('', 404)).deleteEvent('c', 'e1234');
    await api((_) async => http.Response('', 410)).deleteEvent('c', 'e1234');
  });

  test('API not enabled → clear auth error', () async {
    final a = api((_) async => http.Response(jsonEncode({
          'error': {'message': 'Google Calendar API has not been used in project 9 before or it is disabled.'}
        }), 403));
    await expectLater(
      a.upsertEvent('c', 'e1234', {}),
      throwsA(isA<CalendarAuthException>().having((e) => e.message, 'message', contains('not enabled'))),
    );
  });

  GoogleCalendarApi sharedApi(
    Future<http.Response> Function(http.Request) handler, {
    String? shared,
    List<String>? saved,
  }) {
    calls = [];
    refreshes = 0;
    return GoogleCalendarApi(
      isSignedIn: () => true,
      headers: ({bool refresh = false}) async {
        if (refresh) refreshes++;
        return {'Authorization': 'Bearer t'};
      },
      requestScopes: (_) async => true,
      loadSharedCalendarId: () async => shared,
      saveSharedCalendarId: (id) async => saved?.add(id),
      client: MockClient((req) {
        calls.add('${req.method} ${req.url.path}');
        return handler(req);
      }),
    );
  }

  test('reuses the calendar id another device stored, never lists calendars', () async {
    final a = sharedApi((req) async {
      expect(req.url.path, '/calendar/v3/calendars/plans-id');
      return http.Response('{}', 200);
    }, shared: 'plans-id');
    expect(await a.ensurePlansCalendar(), 'plans-id');
    expect(calls.any((c) => c.contains('calendarList')), false);
  });

  test('no shared id: creates "Plans" and stores its id for other devices', () async {
    final saved = <String>[];
    final a = sharedApi((req) async {
      expect(req.method, 'POST');
      expect(jsonDecode(req.body)['summary'], 'Plans');
      return http.Response(jsonEncode({'id': 'new-id'}), 200);
    }, saved: saved);
    expect(await a.ensurePlansCalendar(), 'new-id');
    expect(saved, ['new-id']);
  });

  test('cached and shared calendars both deleted → creates a new one', () async {
    final saved = <String>[];
    final a = sharedApi((req) async {
      if (req.method == 'GET') return http.Response('', 404);
      return http.Response(jsonEncode({'id': 'fresh'}), 200);
    }, shared: 'gone-too', saved: saved);
    expect(await a.ensurePlansCalendar(knownId: 'gone'), 'fresh');
    expect(saved, ['fresh']);
  });

  test('403 retries once with a fresh token before giving up', () async {
    var n = 0;
    final a = sharedApi((req) async {
      n++;
      return n == 1 ? http.Response('{}', 403) : http.Response('{}', 200);
    });
    await a.upsertEvent('c', 'e1234', {'summary': 'x'});
    expect(refreshes, 1);
  });

  test('persistent 403 error includes Google\'s reason', () async {
    final a = sharedApi((_) async => http.Response(jsonEncode({
          'error': {'message': 'Request had insufficient authentication scopes.'}
        }), 403));
    await expectLater(
      a.upsertEvent('c', 'e1234', {}),
      throwsA(isA<CalendarAuthException>().having(
          (e) => e.message, 'message', contains('insufficient authentication scopes'))),
    );
  });
}
