import 'dart:convert';
import 'package:http/http.dart' as http;

/// Minimal surface the calendar sync needs. Abstract so tests can fake it.
abstract class CalendarClient {
  /// True once the user is signed in to Google (Drive sync sign-in).
  bool get isSignedIn;

  /// Shows Google's consent screen for calendar access if not yet granted.
  Future<bool> requestAccess();

  /// Id of the app's own "Plans" calendar, creating it if needed.
  /// [knownId] is the id cached from an earlier run, if any.
  Future<String> ensurePlansCalendar({String? knownId});

  /// Creates or replaces the event with this id.
  Future<void> upsertEvent(String calendarId, String eventId, Map<String, dynamic> body);

  /// Deletes the event. A missing event counts as success.
  Future<void> deleteEvent(String calendarId, String eventId);
}

/// Calendar access was refused (scope not granted, or the Calendar API is
/// not enabled for the Google Cloud project). Retrying won't help.
class CalendarAuthException implements Exception {
  final String message;
  CalendarAuthException(this.message);
  @override
  String toString() => message;
}

/// The cached "Plans" calendar no longer exists (e.g. the user deleted it).
class CalendarMissingException implements Exception {
  @override
  String toString() => 'Plans calendar not found';
}

/// Google Calendar REST client on top of the existing Google sign-in.
///
/// Uses the `calendar.app.created` scope: the app can create its own
/// calendars and manage events in them, but cannot read the user's other
/// calendars.
class GoogleCalendarApi implements CalendarClient {
  static const scope = 'https://www.googleapis.com/auth/calendar.app.created';
  static const calendarName = 'Plans';
  static const _timeout = Duration(seconds: 20);
  static const _host = 'www.googleapis.com';

  final bool Function() _isSignedIn;
  final Future<Map<String, String>> Function({bool refresh}) _headers;
  final Future<bool> Function(List<String> scopes) _requestScopes;
  final http.Client _http;

  GoogleCalendarApi({
    required bool Function() isSignedIn,
    required Future<Map<String, String>> Function({bool refresh}) headers,
    required Future<bool> Function(List<String> scopes) requestScopes,
    http.Client? client,
  })  : _isSignedIn = isSignedIn,
        _headers = headers,
        _requestScopes = requestScopes,
        _http = client ?? http.Client();

  @override
  bool get isSignedIn => _isSignedIn();

  @override
  Future<bool> requestAccess() => _requestScopes([scope]);

  Uri _uri(List<String> segments, [Map<String, String>? query]) => Uri(
        scheme: 'https',
        host: _host,
        pathSegments: ['calendar', 'v3', ...segments],
        queryParameters: query,
      );

  /// Sends a request, retrying once with a fresh token on 401.
  Future<http.Response> _send(String method, Uri uri, [Object? body]) async {
    Future<http.Response> go(bool refresh) async {
      final headers = await _headers(refresh: refresh);
      final req = http.Request(method, uri)..headers.addAll(headers);
      if (body != null) {
        req.headers['Content-Type'] = 'application/json; charset=UTF-8';
        req.body = jsonEncode(body);
      }
      final streamed = await _http.send(req).timeout(_timeout);
      return http.Response.fromStream(streamed);
    }

    var resp = await go(false);
    if (resp.statusCode == 401) resp = await go(true);
    if (resp.statusCode == 401 || resp.statusCode == 403) {
      throw CalendarAuthException(_describeAuthError(resp));
    }
    return resp;
  }

  String _describeAuthError(http.Response resp) {
    var detail = '';
    try {
      final err = (jsonDecode(resp.body) as Map<String, dynamic>)['error'];
      if (err is Map) detail = (err['message'] ?? '').toString();
    } catch (_) {}
    if (detail.contains('has not been used') || detail.contains('is disabled')) {
      return 'Google Calendar API is not enabled for this app\'s Google Cloud project.';
    }
    if (resp.statusCode == 403) {
      return 'Calendar access not granted. Turn the calendar switch off and on to approve it.';
    }
    return 'Google sign-in expired. Reconnect Google in Sync settings.';
  }

  Never _fail(String what, http.Response resp) =>
      throw Exception('$what failed: HTTP ${resp.statusCode} ${resp.body}');

  @override
  Future<String> ensurePlansCalendar({String? knownId}) async {
    if (knownId != null) {
      final r = await _send('GET', _uri(['calendars', knownId]));
      if (r.statusCode == 200) return knownId;
      if (r.statusCode != 404 && r.statusCode != 410) _fail('Calendar lookup', r);
    }

    // Reuse a "Plans" calendar another device already created, so the phone
    // and laptop share one calendar instead of making one each.
    final list = await _send('GET', _uri(['users', 'me', 'calendarList'], {'minAccessRole': 'owner'}));
    if (list.statusCode == 200) {
      final items = ((jsonDecode(list.body) as Map<String, dynamic>)['items'] as List?) ?? [];
      for (final item in items) {
        if (item is Map && item['summary'] == calendarName && item['id'] is String) {
          return item['id'] as String;
        }
      }
    }

    final created = await _send('POST', _uri(['calendars']), {
      'summary': calendarName,
      'description': 'Tasks from Plans tagged #cal',
    });
    if (created.statusCode != 200) _fail('Create calendar', created);
    return (jsonDecode(created.body) as Map<String, dynamic>)['id'] as String;
  }

  @override
  Future<void> upsertEvent(String calendarId, String eventId, Map<String, dynamic> body) async {
    final put = await _send('PUT', _uri(['calendars', calendarId, 'events', eventId]), body);
    if (put.statusCode == 200) return;
    if (put.statusCode != 404 && put.statusCode != 410) _fail('Update event', put);

    final post = await _send('POST', _uri(['calendars', calendarId, 'events']), {...body, 'id': eventId});
    if (post.statusCode == 200) return;
    if (post.statusCode == 404) throw CalendarMissingException();
    _fail('Create event', post);
  }

  @override
  Future<void> deleteEvent(String calendarId, String eventId) async {
    final r = await _send('DELETE', _uri(['calendars', calendarId, 'events', eventId]));
    if (r.statusCode == 200 || r.statusCode == 204 || r.statusCode == 404 || r.statusCode == 410) return;
    _fail('Delete event', r);
  }
}
