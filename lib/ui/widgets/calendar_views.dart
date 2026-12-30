import 'dart:async';
import 'package:flutter/material.dart';
import '../../infrastructure/services/calendar_service.dart';

const _palette = [
  Color(0xFF64D2FF),
  Color(0xFFFFD60A),
  Color(0xFFFF9F0A),
  Color(0xFFBF5AF2),
  Color(0xFF30D158),
];
const _red = Color(0xFFFF8A84);
const _grey = Color(0xFFD1D1D6);
const _dim = Color(0xFFAEAEB2);
const _days = ['MONDAY', 'TUESDAY', 'WEDNESDAY', 'THURSDAY', 'FRIDAY', 'SATURDAY', 'SUNDAY'];
const _months = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October', 'November', 'December'];

Color _colorOf(CalEvent e) {
  if (CalendarService.instance.linkCount > 1) return _palette[e.calendar % _palette.length];
  var h = 0;
  for (final c in e.title.toLowerCase().codeUnits) {
    h = (h * 31 + c) & 0x7fffffff;
  }
  return _palette[h % _palette.length];
}

String _time(DateTime t) {
  final h = t.hour % 12 == 0 ? 12 : t.hour % 12;
  return '$h:${t.minute.toString().padLeft(2, '0')} ${t.hour < 12 ? 'am' : 'pm'}';
}

String _when(CalEvent e, DateTime day) {
  if (e.allDay) return 'All day';
  final d0 = DateTime(day.year, day.month, day.day);
  if (e.start.isBefore(d0)) return 'Until ${_time(e.end)}';
  return _time(e.start);
}

String _span(Duration d) {
  final m = d.inMinutes < 1 ? 1 : d.inMinutes;
  final h = m ~/ 60, r = m % 60;
  if (h == 0) return '$r ${r == 1 ? 'min' : 'mins'}';
  if (r == 0) return '${h}h';
  return '${h}h $r ${r == 1 ? 'min' : 'mins'}';
}

String _countdown(CalEvent e, DateTime now) {
  if (now.isBefore(e.start)) return '${_span(e.start.difference(now))} to go';
  if (now.isBefore(e.end)) return 'Now, ${_span(e.end.difference(now))} left';
  return 'Finished';
}

/// Today's next event: the first timed one that has not finished.
CalEvent? _nextToday(DateTime now) {
  for (final e in CalendarService.instance.on(_today())) {
    if (!e.allDay && e.end.isAfter(now)) return e;
  }
  return null;
}

bool _same(CalEvent? a, CalEvent b) => a != null && a.title == b.title && a.start == b.start;

DateTime _today() {
  final n = DateTime.now();
  return DateTime(n.year, n.month, n.day);
}

/// View A: a small see-through panel that sits above the clock.
class CalendarPanel extends StatelessWidget {
  const CalendarPanel({super.key});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<int>(
      valueListenable: CalendarService.instance.revision,
      builder: (context, _, __) {
        final cal = CalendarService.instance;
        final now = DateTime.now();
        final today = _today();
        final tomorrow = DateTime(today.year, today.month, today.day + 1);
        final left = [
          for (final e in cal.on(today))
            if (e.allDay || e.end.isAfter(now) || e.start.isAfter(now)) e
        ];
        final next = cal.on(tomorrow);
        final rows = <Widget>[];
        final upNext = _nextToday(now);
        void section(String label, List<CalEvent> list, DateTime day, int max, {bool red = false}) {
          if (rows.isNotEmpty) {
            rows.add(Container(height: 1, color: Colors.white24, margin: const EdgeInsets.symmetric(vertical: 4)));
          }
          rows.add(Text(label,
              style: TextStyle(fontSize: 24, fontWeight: FontWeight.w700, letterSpacing: 1.5, color: red ? _red : _grey)));
          if (list.isEmpty) {
            rows.add(const Text('Nothing planned', style: TextStyle(fontSize: 30, color: _grey)));
          }
          for (final e in list.take(max)) {
            rows.add(_PanelRow(e, day, countdown: red && _same(upNext, e) ? _countdown(e, now) : null));
          }
          if (list.length > max) {
            rows.add(Text('+${list.length - max}', style: const TextStyle(fontSize: 26, fontWeight: FontWeight.w600, color: _grey)));
          }
        }

        if (left.isNotEmpty || next.isNotEmpty) {
          if (left.isNotEmpty) section('TODAY', left, today, 4, red: true);
          if (next.isNotEmpty && left.length <= 3) section('TOMORROW', next, tomorrow, left.isEmpty ? 4 : 2);
        } else {
          // Nothing today or tomorrow: show the next day that has something.
          var shown = false;
          for (var i = 2; i < 8 && !shown; i++) {
            final d = DateTime(today.year, today.month, today.day + i);
            final list = cal.on(d);
            if (list.isNotEmpty) {
              section(_days[d.weekday - 1], list, d, 3);
              shown = true;
            }
          }
          if (!shown) section('TODAY', const [], today, 0, red: true);
        }
        return Container(
          width: 640,
          padding: const EdgeInsets.fromLTRB(32, 26, 32, 28),
          decoration: BoxDecoration(
            color: const Color(0xCC161618),
            borderRadius: BorderRadius.circular(36),
            border: Border.all(color: Colors.white24),
          ),
          child: DefaultTextStyle(
            style: const TextStyle(color: Colors.white, fontSize: 30),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (var i = 0; i < rows.length; i++) ...[if (i > 0) const SizedBox(height: 14), rows[i]],
              ],
            ),
          ),
        );
      },
    );
  }
}

class _PanelRow extends StatelessWidget {
  final CalEvent e;
  final DateTime day;
  final String? countdown;
  const _PanelRow(this.e, this.day, {this.countdown});

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(width: 6, height: countdown == null ? 44 : 80, decoration: BoxDecoration(color: _colorOf(e), borderRadius: BorderRadius.circular(3))),
        const SizedBox(width: 18),
        SizedBox(
          width: 150,
          child: Text(_when(e, day), maxLines: 1, style: const TextStyle(fontSize: 30, fontWeight: FontWeight.w600)),
        ),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(e.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 32, fontWeight: FontWeight.w500)),
              if (countdown != null)
                Text(countdown!, maxLines: 1, style: const TextStyle(fontSize: 28, height: 1.3, fontWeight: FontWeight.w600, color: _red)),
            ],
          ),
        ),
      ],
    );
  }
}

/// View B: the next seven days, three over four. A tap on one of today's
/// events shows how long until it starts; a tap on a full day turns to its
/// next page; a tap anywhere else goes back to the photos.
class WeekCard extends StatefulWidget {
  final VoidCallback onClose;
  final VoidCallback onTouch;
  const WeekCard({super.key, required this.onClose, required this.onTouch});

  @override
  State<WeekCard> createState() => _WeekCardState();
}

class _WeekCardState extends State<WeekCard> {
  final Map<int, int> _page = {}; // day index -> page shown
  CalEvent? _detail; // view C: one event in full
  DateTime? _detailDay;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 20), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  void _open(CalEvent e, DateTime day) {
    widget.onTouch();
    setState(() {
      _detail = e;
      _detailDay = day;
    });
  }

  void _backToWeek() {
    widget.onTouch();
    setState(() => _detail = null);
  }

  Widget _backButton(VoidCallback onTap) => Positioned(
        left: 4,
        top: 4,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(4),
            child: Container(
              width: 44,
              height: 44,
              decoration: const BoxDecoration(color: Color(0xFF1C1C1E), shape: BoxShape.circle),
              child: const Icon(Icons.chevron_left, color: _dim, size: 34),
            ),
          ),
        ),
      );

  /// View C: one event with its whole name, for names too long for the week.
  Widget _detailView(CalEvent e, DateTime day) {
    final now = DateTime.now();
    final today = _today();
    final isToday = day.year == today.year && day.month == today.month && day.day == today.day;
    String when;
    if (e.allDay) {
      when = 'All day';
    } else if (e.end.isAfter(e.start)) {
      when = '${_time(e.start)} to ${_time(e.end)}';
    } else {
      when = _time(e.start);
    }
    final soon = !e.allDay && e.end.isAfter(now) && e.start.difference(now).inHours < 24;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: _backToWeek,
      onHorizontalDragEnd: (_) => _backToWeek(),
      child: Container(
        color: Colors.black,
        child: Stack(
          children: [
            Positioned.fill(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(120, 90, 120, 90),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Container(width: 14, decoration: BoxDecoration(color: _colorOf(e), borderRadius: BorderRadius.circular(7))),
                    const SizedBox(width: 44),
                    Expanded(
                      child: DefaultTextStyle(
                        style: const TextStyle(color: Colors.white),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('${_days[day.weekday - 1]} ${day.day} ${_months[day.month - 1].toUpperCase()}',
                                style: TextStyle(fontSize: 40, fontWeight: FontWeight.w700, letterSpacing: 3, color: isToday ? _red : _grey)),
                            const SizedBox(height: 28),
                            Flexible(
                              child: Text(e.title,
                                  maxLines: 6,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(fontSize: e.title.length > 70 ? 76 : 104, height: 1.1, fontWeight: FontWeight.w700, letterSpacing: -1)),
                            ),
                            const SizedBox(height: 32),
                            Text(when, style: const TextStyle(fontSize: 64, fontWeight: FontWeight.w500, color: _grey)),
                            if (soon) ...[
                              const SizedBox(height: 12),
                              Text(_countdown(e, now), style: const TextStyle(fontSize: 64, fontWeight: FontWeight.w600)),
                            ],
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            _backButton(_backToWeek),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<int>(
      valueListenable: CalendarService.instance.revision,
      builder: (context, _, __) {
        final today = _today();
        if (_detail != null && _detailDay != null) return _detailView(_detail!, _detailDay!);
        Widget day(int i) => _dayCard(i, DateTime(today.year, today.month, today.day + i));
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onClose,
          onHorizontalDragEnd: (_) => widget.onClose(),
          child: Stack(children: [
           Positioned.fill(child: Container(
            color: Colors.black,
            padding: const EdgeInsets.all(56),
            child: DefaultTextStyle(
              style: const TextStyle(color: Colors.white),
              child: Column(
                children: [
                  Expanded(
                    flex: 1618,
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Expanded(flex: 1618, child: day(0)),
                        const SizedBox(width: 20),
                        Expanded(flex: 1000, child: day(1)),
                        const SizedBox(width: 20),
                        Expanded(flex: 1000, child: day(2)),
                      ],
                    ),
                  ),
                  const SizedBox(height: 20),
                  Expanded(
                    flex: 1000,
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        for (var i = 3; i < 7; i++) ...[if (i > 3) const SizedBox(width: 20), Expanded(child: day(i))],
                      ],
                    ),
                  ),
                ],
              ),
            ),
          )),
          _backButton(widget.onClose),
          ]),
        );
      },
    );
  }

  Widget _dayCard(int index, DateTime date) {
    final isToday = index == 0;
    final now = DateTime.now();
    var events = CalendarService.instance.on(date);
    if (isToday) {
      // What is still to come goes first; what has finished goes last.
      bool over(CalEvent e) => !e.allDay && e.end.isAfter(e.start) && !e.end.isAfter(now);
      events = [...events.where((e) => !over(e)), ...events.where(over)];
    }
    final compact = index >= 3; // the shorter bottom row: one line per event
    final timeSize = isToday ? 28.0 : 24.0;
    final titleSize = isToday ? 34.0 : (compact ? 28.0 : 30.0);
    final rowH = compact ? 40.0 : (timeSize * 1.2 + 2 + titleSize * 1.2).ceilToDouble();
    final gap = compact ? 12.0 : 20.0;

    final Widget head = isToday
        ? Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text('${date.day}', style: const TextStyle(fontSize: 104, fontWeight: FontWeight.w700, height: 0.95, letterSpacing: -2)),
              const SizedBox(width: 18),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(_days[date.weekday - 1], style: const TextStyle(fontSize: 26, fontWeight: FontWeight.w700, letterSpacing: 2, color: _red)),
                    Text(_months[date.month - 1], style: const TextStyle(fontSize: 34, fontWeight: FontWeight.w500, color: _grey)),
                  ],
                ),
              ),
              Text(_time(now), style: const TextStyle(fontSize: 44, fontWeight: FontWeight.w500, color: _grey)),
            ],
          )
        : Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Text(_days[date.weekday - 1].substring(0, 3), style: const TextStyle(fontSize: 26, fontWeight: FontWeight.w700, letterSpacing: 2, color: _dim)),
              const SizedBox(width: 12),
              Text('${date.day}', style: const TextStyle(fontSize: 52, fontWeight: FontWeight.w700, height: 1)),
            ],
          );

    return LayoutBuilder(builder: (context, box) {
      final headH = isToday ? 104.0 + 20 + 1 + 20 : 52.0 + 20;
      final room = box.maxHeight - 56 - headH;
      var per = ((room + gap) / (rowH + gap)).floor();
      if (per < 1) per = 1;
      var pages = 1;
      if (events.length > per) {
        // Leave room for the page dots.
        per = ((room - 24 + gap) / (rowH + gap)).floor();
        if (per < 1) per = 1;
        pages = (events.length / per).ceil();
      }
      final page = (_page[index] ?? 0) % pages;
      final shown = events.skip(page * per).take(per).toList();

      final card = Container(
        decoration: BoxDecoration(color: Color(isToday ? 0xFF2C2C2E : 0xFF1C1C1E), borderRadius: BorderRadius.circular(36)),
        padding: const EdgeInsets.fromLTRB(30, 28, 30, 28),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            head,
            const SizedBox(height: 20),
            if (isToday) ...[Container(height: 1, color: const Color(0xFF38383A)), const SizedBox(height: 20)],
            if (events.isEmpty) const Text('Nothing planned', style: TextStyle(fontSize: 26, fontWeight: FontWeight.w500, color: _dim)),
            for (var i = 0; i < shown.length; i++) ...[
              if (i > 0) SizedBox(height: gap),
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => _open(shown[i], date),
                child: compact ? _compactRow(shown[i], date) : _eventRow(shown[i], date, isToday, now, rowH, timeSize, titleSize),
              ),
            ],
            if (pages > 1) ...[
              const Spacer(),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  for (var i = 0; i < pages; i++)
                    Container(
                      width: 10,
                      height: 10,
                      margin: const EdgeInsets.symmetric(horizontal: 5),
                      decoration: BoxDecoration(shape: BoxShape.circle, color: i == page ? Colors.white : const Color(0xFF636366)),
                    ),
                ],
              ),
            ],
          ],
        ),
      );
      if (pages <= 1) return card;
      return GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () {
          widget.onTouch();
          setState(() => _page[index] = page + 1);
        },
        child: card,
      );
    });
  }

  Widget _compactRow(CalEvent e, DateTime day) {
    return SizedBox(
      height: 40,
      child: Row(
        children: [
          Container(width: 6, height: 34, decoration: BoxDecoration(color: _colorOf(e), borderRadius: BorderRadius.circular(3))),
          const SizedBox(width: 12),
          SizedBox(
            width: 116,
            child: Text(_when(e, day), maxLines: 1, style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w600, color: _grey)),
          ),
          Expanded(
            child: Text(e.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 28, fontWeight: FontWeight.w600)),
          ),
        ],
      ),
    );
  }

  Widget _eventRow(CalEvent e, DateTime day, bool isToday, DateTime now, double rowH, double timeSize, double titleSize) {
    final counting = isToday && _same(_nextToday(now), e); // today's next event shows how long is left
    final over = isToday && !e.allDay && !e.end.isAfter(now) && e.end.isAfter(e.start);
    final row = SizedBox(
      height: rowH,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(width: 6, decoration: BoxDecoration(color: _colorOf(e).withOpacity(over ? 0.45 : 1), borderRadius: BorderRadius.circular(3))),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(counting ? '${_when(e, day)}  ·  ${_countdown(e, now)}' : _when(e, day),
                    maxLines: 1,
                    style: TextStyle(fontSize: timeSize, height: 1.2, fontWeight: FontWeight.w600, color: counting ? Colors.white : _grey)),
                const SizedBox(height: 2),
                Text(e.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: titleSize, height: 1.2, fontWeight: FontWeight.w600, color: over ? _dim : Colors.white)),
              ],
            ),
          ),
        ],
      ),
    );
    return row;
  }
}
