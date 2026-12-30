import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:logging/logging.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'ics_parser.dart';

export 'ics_parser.dart' show CalEvent;

/// Runs off the main thread so a large calendar never makes a photo stutter.
List<CalEvent> _parseJob(List<Object> a) =>
    IcsParser().parse(a[0] as String, a[1] as DateTime, a[2] as DateTime, a[3] as int);

/// Shows a family's calendar on the frame from private calendar links
/// (for example Google Calendar's "Secret address in iCal format").
/// No account is stored on the frame. The last good copy is kept so the
/// calendar still shows after a restart without Wi-Fi (31 Dec 2026).
class CalendarService {
  CalendarService._();
  static final CalendarService instance = CalendarService._();
  final _log = Logger('CalendarService');

  static const _kUrls = 'calendar_urls';
  static const maxLinks = 4;

  /// Goes up whenever the list of events may have changed.
  final ValueNotifier<int> revision = ValueNotifier<int>(0);

  List<String> _urls = [];
  final Map<int, String> _texts = {};
  List<CalEvent> _events = [];
  DateTime _parsedDay = DateTime(2000);
  Timer? _timer;
  bool _busy = false;

  bool _off = false;

  /// Until a family adds their own link, a sample calendar is shown: the same
  /// week of events every week, so the dates move along with the days.
  bool get demo => _urls.isEmpty && !_off;
  bool get off => _off;
  bool get hasCalendar => !_hidden && (_urls.isNotEmpty || demo);

  /// The switch in the frame's Settings: off hides every calendar view.
  bool _hidden = true; // off unless a family turns it on or adds a link
  bool get shown => !_hidden;
  Future<void> setShown(bool value) async {
    _hidden = !value;
    try {
      final p = await SharedPreferences.getInstance();
      await p.setBool('calendar_hidden', _hidden);
    } catch (_) {}
    revision.value++;
  }
  int get linkCount => _urls.length;

  Future<void> load() async {
    try {
      final p = await SharedPreferences.getInstance();
      _urls = p.getStringList(_kUrls) ?? [];
      _off = p.getBool('calendar_off') ?? false;
      _hidden = p.getBool('calendar_hidden') ?? true;
      for (var i = 0; i < _urls.length; i++) {
        final f = await _file(i);
        if (await f.exists()) _texts[i] = await f.readAsString();
      }
      await _parse();
    } catch (e) {
      _log.warning('Calendar load failed', e);
    }
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(minutes: 1), (_) => _tick());
    unawaited(refresh());
  }

  var _minutes = 0;
  void _tick() {
    if (_hidden) return;
    if (demo) {
      final n = DateTime.now();
      if (n.day != _parsedDay.day || n.month != _parsedDay.month) {
        unawaited(_parse());
      } else {
        revision.value++;
      }
      return;
    }
    _minutes++;
    final now = DateTime.now();
    final dayChanged = now.day != _parsedDay.day || now.month != _parsedDay.month;
    if (_minutes % 5 == 0) {
      unawaited(refresh());
    } else if (dayChanged) {
      unawaited(_parse());
    } else {
      // Lets "in 32 min" style text and finished events stay current.
      revision.value++;
    }
  }

  /// Saves new links (one per line). Returns null when all is well, or a
  /// short message to show on the phone.
  Future<String?> setLinks(String input) async {
    var raw = input;
    final sample = raw.trim().toLowerCase() == 'sample';
    if (sample) raw = '';
    final list = <String>[];
    for (var line in raw.split(RegExp(r'[\s]+'))) {
      line = line.trim();
      if (line.isEmpty) continue;
      line = _normalize(line);
      final u = Uri.tryParse(line);
      if (u == null || !(u.isScheme('https') || u.isScheme('http')) || u.host.isEmpty) {
        return 'That does not look like a calendar link. It should start with https://';
      }
      if (!list.contains(line)) list.add(line);
    }
    if (list.length > maxLinks) return 'Up to $maxLinks calendars can be shown.';
    // Check every new link before saving anything.
    final fetched = <int, String>{};
    for (var i = 0; i < list.length; i++) {
      final t = await _fetch(list[i]);
      if (t == null) {
        return 'The frame could not read ${list.length > 1 ? 'calendar ${i + 1}' : 'that calendar'}. Use the "Secret address in iCal format" from Google Calendar, and check the frame is on Wi-Fi.';
      }
      fetched[i] = t;
    }
    final p = await SharedPreferences.getInstance();
    // Removing with nothing connected turns the sample calendar off too.
    _off = list.isEmpty && !sample;
    await p.setBool('calendar_off', _off);
    if (list.isNotEmpty || sample) {
      // Adding a calendar turns the calendar views on.
      _hidden = false;
      await p.setBool('calendar_hidden', false);
    }
    for (var i = 0; i < maxLinks; i++) {
      final f = await _file(i);
      if (await f.exists()) await f.delete();
    }
    await p.setStringList(_kUrls, list);
    _urls = list;
    _texts
      ..clear()
      ..addAll(fetched);
    for (final e in fetched.entries) {
      await (await _file(e.key)).writeAsString(e.value, flush: true);
    }
    await _parse();
    _log.info('Calendar links saved: ${list.length}');
    return null;
  }

  /// Accepts the forms people actually have to hand: a webcal link, a Google
  /// "add this calendar" link (…?cid=…), or a bare calendar ID. The last two
  /// only work when that calendar is shared publicly.
  String _normalize(String line) {
    if (line.toLowerCase().startsWith('webcal://')) return 'https://${line.substring(9)}';
    String feed(String id) => 'https://calendar.google.com/calendar/ical/${Uri.encodeComponent(id)}/public/basic.ics';
    final u = Uri.tryParse(line);
    if (u != null && u.host.toLowerCase() == 'calendar.google.com') {
      final cid = u.queryParameters['cid'] ?? u.queryParameters['src'];
      if (cid != null && cid.isNotEmpty) {
        var id = cid;
        if (!id.contains('@')) {
          try {
            id = utf8.decode(base64.decode(base64.normalize(cid)));
          } catch (_) {}
        }
        if (id.contains('@')) return feed(id);
      }
    }
    if (RegExp(r'^[^\s/@:]+@[^\s/@:]+\.[^\s/@:]+$').hasMatch(line)) return feed(line);
    return line;
  }

  DateTime _lastRefresh = DateTime.fromMillisecondsSinceEpoch(0);

  /// Called when someone opens the week: fetch again unless it was just done.
  void refreshIfStale() {
    if (DateTime.now().difference(_lastRefresh).inSeconds >= 60) unawaited(refresh());
  }

  Future<void> refresh() async {
    if (_busy || _urls.isEmpty) return;
    _busy = true;
    _lastRefresh = DateTime.now();
    try {
      var got = 0;
      for (var i = 0; i < _urls.length; i++) {
        final t = await _fetch(_urls[i]);
        if (t == null) continue;
        got++;
        if (_texts[i] != t) {
          _texts[i] = t;
          await (await _file(i)).writeAsString(t, flush: true);
        }
      }
      _log.info('Calendar refreshed: $got of ${_urls.length} read');
      await _parse();
    } catch (e) {
      _log.warning('Calendar refresh failed', e);
    } finally {
      _busy = false;
    }
  }

  /// The last good copy of calendar [i], kept on the frame.
  Future<File> _file(int i) async {
    final dir = await getApplicationSupportDirectory();
    return File('${dir.path}/calendar_$i.ics');
  }

  Future<String?> _fetch(String url) async {
    HttpClient? client;
    try {
      client = HttpClient()..connectionTimeout = const Duration(seconds: 15);
      final req = await client.getUrl(Uri.parse(url)).timeout(const Duration(seconds: 20));
      final res = await req.close().timeout(const Duration(seconds: 30));
      if (res.statusCode != 200) return null;
      final body = await res.transform(const Utf8Decoder(allowMalformed: true)).join().timeout(const Duration(seconds: 60));
      if (!body.contains('BEGIN:VCALENDAR')) return null;
      if (body.length > 20 * 1024 * 1024) return null;
      return body;
    } catch (e) {
      _log.fine('Calendar fetch failed: ${e.runtimeType}');
      return null;
    } finally {
      client?.close(force: true);
    }
  }

  var _parseRun = 0;
  Future<void> _parse() async {
    final run = ++_parseRun;
    final now = DateTime.now();
    final from = DateTime(now.year, now.month, now.day);
    final to = DateTime(now.year, now.month, now.day + 8);
    final all = <CalEvent>[];
    if (demo) all.addAll(_sample(from));
    for (var i = 0; i < _urls.length; i++) {
      final t = _texts[i];
      if (t == null) continue;
      try {
        all.addAll(await compute(_parseJob, <Object>[t, from, to, i]));
      } catch (e) {
        _log.warning('Calendar ${i + 1} could not be read', e);
      }
    }
    all.sort((a, b) {
      if (a.allDay != b.allDay) return a.allDay ? -1 : 1;
      final c = a.start.compareTo(b.start);
      return c != 0 ? c : a.title.compareTo(b.title);
    });
    if (run != _parseRun) return; // a newer read is on its way
    _events = all;
    _parsedDay = from;
    revision.value++;
  }

  static const _week = <int, List<List<Object>>>{
    1: [[9, 0, 'Potions'], [11, 0, 'Herbology'], [14, 0, 'Defence Against the Dark Arts'], [16, 30, 'Quidditch practice'], [21, 0, 'Astronomy']],
    2: [[9, 0, 'Charms'], [11, 0, 'Transfiguration'], [15, 0, 'Care of Magical Creatures']],
    3: [[9, 0, 'History of Magic'], [13, 0, 'Herbology'], [16, 0, 'Wizard chess club']],
    4: [[9, 0, 'Potions'], [11, 0, 'Charms'], [14, 0, 'Divination'], [16, 30, 'Quidditch practice'], [18, 30, 'Feast in the Great Hall']],
    5: [[9, 0, 'Transfiguration'], [14, 0, 'Defence Against the Dark Arts'], [20, 0, 'Common room party']],
    6: [[-1, 0, 'Hogsmeade weekend'], [11, 0, 'Quidditch: Gryffindor v Slytherin'], [15, 0, 'Tea at Hagrid\'s']],
    7: [[10, 0, 'Owl post'], [16, 0, 'Gobstones club']],
  };

  List<CalEvent> _sample(DateTime from) {
    final out = <CalEvent>[];
    for (var i = 0; i < 8; i++) {
      final d = DateTime(from.year, from.month, from.day + i);
      for (final e in _week[d.weekday] ?? const <List<Object>>[]) {
        final h = e[0] as int, m = e[1] as int, title = e[2] as String;
        if (h < 0) {
          out.add(CalEvent(title, d, DateTime(d.year, d.month, d.day + 1), true, 0));
        } else {
          final s = DateTime(d.year, d.month, d.day, h, m);
          out.add(CalEvent(title, s, s.add(const Duration(minutes: 60)), false, 0));
        }
      }
    }
    return out;
  }

  /// Events on [day], all-day ones first, then by start time.
  List<CalEvent> on(DateTime day) => [
        for (final e in _events)
          if (e.onDay(day)) e
      ];
}
