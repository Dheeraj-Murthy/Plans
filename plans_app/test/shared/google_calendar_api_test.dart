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

  test('ensurePlansCalendar reuses an existing "Plans" calendar', () async {
    final a = api((req) async {
      if (req.url.path.endsWith('calendarList')) {
        return http.Response(jsonEncode({'items': [
          {'id': 'other', 'summary': 'Work'},
          {'id': 'plans-id', 'summary': 'Plans'},
        ]}), 200);
      }
      fail('should not create a calendar');
    });
    expect(await a.ensurePlansCalendar(), 'plans-id');
  });

  test('ensurePlansCalendar creates one when none exists', () async {
    final a = api((req) async {
      if (req.url.path.endsWith('calendarList')) return http.Response(jsonEncode({'items': []}), 200);
      expect(req.method, 'POST');
      expect(jsonDecode(req.body)['summary'], 'Plans');
      return http.Response(jsonEncode({'id': 'new-id'}), 200);
    });
    expect(await a.ensurePlansCalendar(), 'new-id');
  });

  test('cached calendar that was deleted → falls back to lookup/create', () async {
    final a = api((req) async {
      if (req.method == 'GET' && req.url.path.endsWith('/calendars/gone')) return http.Response('', 404);
      if (req.url.path.endsWith('calendarList')) return http.Response(jsonEncode({'items': []}), 200);
      return http.Response(jsonEncode({'id': 'fresh'}), 200);
    });
    expect(await a.ensurePlansCalendar(knownId: 'gone'), 'fresh');
  });
}
