// Pure Dart (no Flutter imports) so it can be tested on its own.
// Reads iCalendar text, such as the private link of a Google calendar, and
// lists the events that fall inside a window of days (31 Dec 2026).

class CalEvent {
  final String title;
  final DateTime start; // local time
  final DateTime end; // local time, exclusive
  final bool allDay;
  final int calendar; // which link the event came from (0, 1, 2 ...)
  const CalEvent(this.title, this.start, this.end, this.allDay, this.calendar);

  bool onDay(DateTime day) {
    final d0 = DateTime(day.year, day.month, day.day);
    final d1 = DateTime(day.year, day.month, day.day + 1);
    if (allDay) return start.isBefore(d1) && end.isAfter(d0);
    if (end.isAtSameMomentAs(start)) return !start.isBefore(d0) && start.isBefore(d1);
    return start.isBefore(d1) && end.isAfter(d0);
  }
}

class _Obs {
  final int offsetMin; // minutes east of UTC once this period starts
  final DateTime first; // wall time of the first change
  final int? month; // yearly rule, if any
  final int? nth; // 1 = first, -1 = last
  final int? weekday; // 1 = Monday ... 7 = Sunday
  _Obs(this.offsetMin, this.first, this.month, this.nth, this.weekday);

  DateTime changeIn(int year) {
    if (month == null || weekday == null || nth == null) return first;
    return _nthWeekday(year, month!, weekday!, nth!, first.hour, first.minute) ?? first;
  }
}

class _Raw {
  String uid = '';
  String title = '';
  DateTime? wall; // start as written (date and time fields only)
  DateTime? wallEnd;
  bool utc = false;
  bool endUtc = false;
  String? tzid;
  String? endTzid;
  bool allDay = false;
  Map<String, String>? rrule;
  final List<int> exdates = []; // instants, ms
  int? recurrenceId; // instant, ms
  bool cancelled = false;
}

const _dayCodes = {'MO': 1, 'TU': 2, 'WE': 3, 'TH': 4, 'FR': 5, 'SA': 6, 'SU': 7};

DateTime? _nthWeekday(int year, int month, int weekday, int nth, int h, int mi) {
  if (nth > 0) {
    final first = DateTime.utc(year, month, 1);
    final add = (weekday - first.weekday + 7) % 7 + 7 * (nth - 1);
    final d = DateTime.utc(year, month, 1 + add, h, mi);
    return d.month == month ? d : null;
  }
  final last = DateTime.utc(year, month + 1, 0);
  final back = (last.weekday - weekday + 7) % 7 + 7 * (-nth - 1);
  final d = DateTime.utc(year, month, last.day - back, h, mi);
  return d.month == month ? d : null;
}

class IcsParser {
  final Map<String, List<_Obs>> _zones = {};

  /// Events from [text] that touch the days from [from] up to (not including) [to].
  List<CalEvent> parse(String text, DateTime from, DateTime to, int calendar) {
    final lines = _unfold(text);
    final raws = <_Raw>[];
    _zones.clear();
    _Raw? ev;
    String? zone;
    Map<String, String>? obs;
    for (final line in lines) {
      final c = _split(line);
      if (c == null) continue;
      final name = c[0], params = c[1], value = c[2];
      if (name == 'BEGIN') {
        if (value == 'VEVENT') ev = _Raw();
        if (value == 'VTIMEZONE') zone = '';
        if (value == 'STANDARD' || value == 'DAYLIGHT') obs = {};
        continue;
      }
      if (name == 'END') {
        if (value == 'VEVENT' && ev != null) {
          if (ev.wall != null && !ev.cancelled) raws.add(ev);
          ev = null;
        }
        if ((value == 'STANDARD' || value == 'DAYLIGHT') && obs != null && zone != null) {
          final o = _obs(obs);
          if (o != null) _zones.putIfAbsent(zone, () => []).add(o);
          obs = null;
        }
        if (value == 'VTIMEZONE') zone = null;
        continue;
      }
      if (obs != null) {
        obs[name] = value;
        continue;
      }
      if (zone != null) {
        if (name == 'TZID') zone = value;
        continue;
      }
      if (ev == null) continue;
      switch (name) {
        case 'UID':
          ev.uid = value;
          break;
        case 'SUMMARY':
          ev.title = _text(value);
          break;
        case 'STATUS':
          ev.cancelled = value.toUpperCase() == 'CANCELLED';
          break;
        case 'DTSTART':
          ev.wall = _wall(value);
          ev.utc = value.endsWith('Z');
          ev.tzid = _tzid(params);
          ev.allDay = !value.contains('T');
          break;
        case 'DTEND':
          ev.wallEnd = _wall(value);
          ev.endUtc = value.endsWith('Z');
          ev.endTzid = _tzid(params);
          break;
        case 'RRULE':
          ev.rrule = {
            for (final p in value.split(';'))
              if (p.contains('=')) p.substring(0, p.indexOf('=')).toUpperCase(): p.substring(p.indexOf('=') + 1)
          };
          break;
        case 'EXDATE':
          for (final v in value.split(',')) {
            final w = _wall(v.trim());
            if (w != null) ev.exdates.add(_instant(w, v.trim().endsWith('Z'), _tzid(params), !v.contains('T')).millisecondsSinceEpoch);
          }
          break;
        case 'RECURRENCE-ID':
          final w = _wall(value);
          if (w != null) ev.recurrenceId = _instant(w, value.endsWith('Z'), _tzid(params), !value.contains('T')).millisecondsSinceEpoch;
          break;
      }
    }

    // Changed single dates of a repeating event replace the regular one.
    final moved = <String, Set<int>>{};
    for (final r in raws) {
      if (r.recurrenceId != null) moved.putIfAbsent(r.uid, () => {}).add(r.recurrenceId!);
    }

    final out = <CalEvent>[];
    for (final r in raws) {
      final title = r.title.trim().isEmpty ? 'Busy' : r.title.trim();
      final start = _instant(r.wall!, r.utc, r.tzid, r.allDay);
      DateTime end;
      if (r.wallEnd != null) {
        end = _instant(r.wallEnd!, r.endUtc, r.endTzid ?? r.tzid, r.allDay);
      } else {
        end = r.allDay ? DateTime(start.year, start.month, start.day + 1) : start;
      }
      if (r.allDay && !end.isAfter(start)) end = DateTime(start.year, start.month, start.day + 1);
      if (r.rrule == null || r.recurrenceId != null) {
        if (start.isBefore(to) && (end.isAfter(from) || (!r.allDay && !start.isBefore(from)))) {
          out.add(CalEvent(title, start, end, r.allDay, calendar));
        }
        continue;
      }
      final skip = <int>{...r.exdates, ...?moved[r.uid]};
      final wallLen = r.wallEnd == null ? Duration.zero : r.wallEnd!.difference(r.wall!);
      final realLen = end.difference(start);
      for (final w in _repeat(r, from, to)) {
        final s = _instant(w, r.utc, r.tzid, r.allDay);
        if (skip.contains(s.millisecondsSinceEpoch)) continue;
        final e = r.allDay ? _instant(w.add(wallLen.inDays >= 1 ? wallLen : const Duration(days: 1)), false, null, true) : s.add(realLen);
        if (s.isBefore(to) && (e.isAfter(from) || !s.isBefore(from))) {
          out.add(CalEvent(title, s, e, r.allDay, calendar));
        }
      }
    }
    out.sort((a, b) {
      if (a.allDay != b.allDay) return a.allDay ? -1 : 1;
      final c = a.start.compareTo(b.start);
      return c != 0 ? c : a.title.compareTo(b.title);
    });
    return out;
  }

  // ---- repeating events ---------------------------------------------------

  Iterable<DateTime> _repeat(_Raw r, DateTime from, DateTime to) sync* {
    final rule = r.rrule!;
    final freq = (rule['FREQ'] ?? '').toUpperCase();
    final interval = int.tryParse(rule['INTERVAL'] ?? '') ?? 1;
    final count = int.tryParse(rule['COUNT'] ?? '');
    int? untilMs;
    final u = rule['UNTIL'];
    if (u != null) {
      final w = _wall(u);
      if (w != null) {
        final dateOnly = !u.contains('T');
        final inst = _instant(dateOnly ? w.add(const Duration(days: 1)) : w, u.endsWith('Z'), r.tzid, dateOnly);
        untilMs = inst.millisecondsSinceEpoch - (dateOnly ? 1 : 0);
      }
    }
    final start = r.wall!; // UTC-flagged holder of the written date and time
    final days = <List<int>>[]; // [ordinal or 0, weekday]
    for (final p in (rule['BYDAY'] ?? '').split(',')) {
      final m = RegExp(r'^([+-]?\d+)?([A-Z]{2})$').firstMatch(p.trim().toUpperCase());
      if (m != null && _dayCodes[m.group(2)] != null) days.add([int.tryParse(m.group(1) ?? '') ?? 0, _dayCodes[m.group(2)]!]);
    }
    final monthDays = [
      for (final p in (rule['BYMONTHDAY'] ?? '').split(','))
        if (int.tryParse(p.trim()) != null) int.parse(p.trim())
    ];
    // Stop a little after the window (wall time may differ from local by a day).
    final stop = DateTime.utc(to.year, to.month, to.day + 2);
    final early = DateTime.utc(from.year, from.month, from.day - 40);
    var made = 0;
    var steps = 0;

    bool ok(DateTime w) => !w.isBefore(start);
    Iterable<DateTime> emit(List<DateTime> batch) sync* {
      batch.sort();
      for (final w in batch) {
        if (!ok(w)) continue;
        if (count != null && made >= count) return;
        made++;
        if (untilMs != null && _instant(w, r.utc, r.tzid, r.allDay).millisecondsSinceEpoch > untilMs) {
          made = 1 << 30;
          return;
        }
        if (!w.isBefore(early)) yield w;
      }
    }

    bool done(DateTime w) => w.isAfter(stop) || (count != null && made >= count) || made >= (1 << 30) || ++steps > 20000;

    if (freq == 'DAILY') {
      var k = 0;
      if (count == null) {
        final gap = early.difference(start).inDays;
        if (gap > interval) k = gap ~/ interval;
      }
      while (true) {
        final w = DateTime.utc(start.year, start.month, start.day + k * interval, start.hour, start.minute);
        if (done(w)) break;
        if (days.isEmpty || days.any((d) => d[1] == w.weekday)) yield* emit([w]);
        k++;
      }
    } else if (freq == 'WEEKLY') {
      final wkst = _dayCodes[(rule['WKST'] ?? 'MO').toUpperCase()] ?? 1;
      final back = (start.weekday - wkst + 7) % 7;
      final week0 = DateTime.utc(start.year, start.month, start.day - back);
      final want = days.isEmpty ? [start.weekday] : days.map((d) => d[1]).toList();
      var k = 0;
      if (count == null) {
        final gap = early.difference(week0).inDays;
        if (gap > 7 * interval) k = gap ~/ (7 * interval);
      }
      while (true) {
        final wk = DateTime.utc(week0.year, week0.month, week0.day + 7 * interval * k);
        if (done(wk)) break;
        yield* emit([
          for (final d in want) DateTime.utc(wk.year, wk.month, wk.day + (d - wkst + 7) % 7, start.hour, start.minute)
        ]);
        k++;
      }
    } else if (freq == 'MONTHLY') {
      var k = 0;
      while (true) {
        final first = DateTime.utc(start.year, start.month + interval * k, 1);
        if (done(first)) break;
        final batch = <DateTime>[];
        if (days.isNotEmpty) {
          for (final d in days) {
            if (d[0] != 0) {
              final w = _nthWeekday(first.year, first.month, d[1], d[0], start.hour, start.minute);
              if (w != null) batch.add(w);
            } else {
              for (var n = 1; n <= 5; n++) {
                final w = _nthWeekday(first.year, first.month, d[1], n, start.hour, start.minute);
                if (w != null) batch.add(w);
              }
            }
          }
        } else {
          for (final md in monthDays.isEmpty ? [start.day] : monthDays) {
            final last = DateTime.utc(first.year, first.month + 1, 0).day;
            final day = md < 0 ? last + md + 1 : md;
            if (day >= 1 && day <= last) batch.add(DateTime.utc(first.year, first.month, day, start.hour, start.minute));
          }
        }
        yield* emit(batch);
        k++;
      }
    } else if (freq == 'YEARLY') {
      var k = 0;
      while (true) {
        final y = start.year + interval * k;
        final w = DateTime.utc(y, start.month, start.day, start.hour, start.minute);
        if (done(DateTime.utc(y, 1, 1))) break;
        if (w.month == start.month) yield* emit([w]);
        k++;
      }
    }
  }

  // ---- reading values ------------------------------------------------------

  List<String> _unfold(String text) {
    final out = <String>[];
    for (final raw in text.split(RegExp(r'\r?\n'))) {
      if (raw.isEmpty) continue;
      if ((raw.startsWith(' ') || raw.startsWith('\t')) && out.isNotEmpty) {
        out[out.length - 1] = out.last + raw.substring(1);
      } else {
        out.add(raw);
      }
    }
    return out;
  }

  /// [name, parameters, value]
  List<String>? _split(String line) {
    var inQuote = false;
    for (var i = 0; i < line.length; i++) {
      final ch = line[i];
      if (ch == '"') inQuote = !inQuote;
      if (ch == ':' && !inQuote) {
        final head = line.substring(0, i);
        final semi = head.indexOf(';');
        final name = (semi < 0 ? head : head.substring(0, semi)).toUpperCase();
        return [name, semi < 0 ? '' : head.substring(semi + 1), line.substring(i + 1).trim()];
      }
    }
    return null;
  }

  String? _tzid(String params) {
    for (final p in params.split(';')) {
      if (p.toUpperCase().startsWith('TZID=')) return p.substring(5).replaceAll('"', '');
    }
    return null;
  }

  String _text(String v) =>
      v.replaceAll(r'\n', ' ').replaceAll(r'\N', ' ').replaceAll(r'\,', ',').replaceAll(r'\;', ';').replaceAll(r'\\', r'\');

  /// The written date and time, held in a UTC-flagged DateTime.
  DateTime? _wall(String v) {
    final m = RegExp(r'^(\d{4})(\d{2})(\d{2})(?:T(\d{2})(\d{2})(\d{2})?)?').firstMatch(v);
    if (m == null) return null;
    return DateTime.utc(int.parse(m.group(1)!), int.parse(m.group(2)!), int.parse(m.group(3)!),
        int.parse(m.group(4) ?? '0'), int.parse(m.group(5) ?? '0'));
  }

  /// Turns a written date and time into a local DateTime.
  DateTime _instant(DateTime wall, bool utc, String? tzid, bool allDay) {
    if (allDay) return DateTime(wall.year, wall.month, wall.day);
    if (utc) return wall.toLocal();
    final zone = tzid == null ? null : _zones[tzid];
    if (zone == null || zone.isEmpty) {
      return DateTime(wall.year, wall.month, wall.day, wall.hour, wall.minute);
    }
    _Obs? best;
    DateTime? bestAt;
    for (final o in zone) {
      for (final y in [wall.year - 1, wall.year]) {
        final at = o.changeIn(y);
        if (!at.isAfter(wall) && (bestAt == null || at.isAfter(bestAt))) {
          best = o;
          bestAt = at;
        }
      }
    }
    best ??= zone.first;
    return wall.subtract(Duration(minutes: best.offsetMin)).toLocal();
  }

  _Obs? _obs(Map<String, String> p) {
    final to = RegExp(r'^([+-])(\d{2})(\d{2})').firstMatch(p['TZOFFSETTO'] ?? '');
    final first = _wall(p['DTSTART'] ?? '');
    if (to == null || first == null) return null;
    final off = (int.parse(to.group(2)!) * 60 + int.parse(to.group(3)!)) * (to.group(1) == '-' ? -1 : 1);
    int? month, nth, weekday;
    final rule = p['RRULE'];
    if (rule != null) {
      final parts = {
        for (final x in rule.split(';'))
          if (x.contains('=')) x.substring(0, x.indexOf('=')).toUpperCase(): x.substring(x.indexOf('=') + 1).toUpperCase()
      };
      month = int.tryParse(parts['BYMONTH'] ?? '');
      final m = RegExp(r'^([+-]?\d+)([A-Z]{2})$').firstMatch(parts['BYDAY'] ?? '');
      if (m != null) {
        nth = int.tryParse(m.group(1)!);
        weekday = _dayCodes[m.group(2)];
      }
    }
    return _Obs(off, first, month, nth, weekday);
  }
}
