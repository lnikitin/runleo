import 'dart:convert';

import 'package:intl/intl.dart';

import 'i18n.dart';

final _iso = DateFormat('yyyy-MM-dd', 'en');
String isoDate(DateTime d) => _iso.format(d);
DateTime parseDate(String s) => DateTime.parse(s);
DateTime dayOf(DateTime d) => DateTime(d.year, d.month, d.day);
DateTime addDays(DateTime d, int n) => DateTime(d.year, d.month, d.day + n, d.hour, d.minute);

/// Number of calendar days between two dates, unaffected by daylight saving changes.
int daysBetween(DateTime a, DateTime b) =>
    DateTime.utc(b.year, b.month, b.day).difference(DateTime.utc(a.year, a.month, a.day)).inDays;

class Recurrence {
  const Recurrence(this.freq, {this.interval = 1, this.days = const [], this.day});

  final String freq; // daily | weekly | monthly | yearly
  final int interval;
  final List<int> days; // 1 = Monday
  final int? day; // original day of month: Jan 31 → Feb 28 → Mar 31

  static Recurrence? parse(String? s) {
    if (s == null) return null;
    try {
      final m = jsonDecode(s) as Map<String, dynamic>;
      final interval = (m['interval'] as num? ?? 1).toInt();
      return Recurrence(m['freq'] as String,
          interval: interval < 1 ? 1 : interval,
          days: [for (final d in m['days'] as List? ?? []) (d as num).toInt()]..sort(),
          day: (m['day'] as num?)?.toInt());
    } catch (_) {
      return null;
    }
  }

  String encode() => jsonEncode({
        'freq': freq,
        'interval': interval,
        if (days.isNotEmpty) 'days': days,
        if (day != null) 'day': day,
      });

  /// Remembers the day of the month if it is not set yet.
  Recurrence anchored(DateTime due) => freq == 'monthly' || freq == 'yearly'
      ? Recurrence(freq, interval: interval, days: days, day: day ?? due.day)
      : this;

  DateTime _step(DateTime from) {
    switch (freq) {
      case 'daily':
        return addDays(from, interval);
      case 'weekly':
        if (days.isEmpty) return addDays(from, 7 * interval);
        for (final d in days) {
          if (d > from.weekday) return addDays(from, d - from.weekday);
        }
        return addDays(from, 7 * interval - from.weekday + days.first);
      default:
        final months = freq == 'yearly' ? 12 * interval : interval;
        final last = DateTime(from.year, from.month + months + 1, 0);
        final wanted = day ?? from.day;
        return DateTime(last.year, last.month, wanted < last.day ? wanted : last.day);
    }
  }

  /// The next date after [due], but no earlier than [today].
  DateTime next(DateTime due, DateTime today) {
    var d = _step(dayOf(due));
    while (d.isBefore(dayOf(today))) {
      d = _step(d);
    }
    return d;
  }

  String get label {
    if (freq == 'weekly' && days.join() == '12345' && interval == 1) return tr('Weekdays');
    final base = interval == 1
        ? tr(const {'daily': 'Daily', 'weekly': 'Weekly', 'monthly': 'Monthly', 'yearly': 'Yearly'}[freq]!)
        : tr(
            const {
              'daily': 'Every {0} days',
              'weekly': 'Every {0} weeks',
              'monthly': 'Every {0} months',
              'yearly': 'Every {0} years',
            }[freq]!,
            [interval]);
    return days.isEmpty ? base : '$base: ${days.map(weekdayShort).join(', ')}';
  }
}
