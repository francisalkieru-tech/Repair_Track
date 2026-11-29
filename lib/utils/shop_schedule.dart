/// Structured shop schedule stored in shopSettings/config:
///   schedule:        { '1'..'7': {open: bool, openMin: int, closeMin: int} }
///   closedDates:     { 'yyyy-MM-dd': 'label' }
///   closedTodayDate: 'yyyy-MM-dd'  (Admin's "Closed today only" switch)
///
/// Weekday keys follow DateTime.monday (1) .. DateTime.sunday (7).
/// Times are stored as minutes after midnight (8:00 AM = 480).
class ShopDayHours {
  final bool open;
  final int openMin;
  final int closeMin;

  const ShopDayHours({
    required this.open,
    required this.openMin,
    required this.closeMin,
  });

  ShopDayHours copyWith({bool? open, int? openMin, int? closeMin}) =>
      ShopDayHours(
        open: open ?? this.open,
        openMin: openMin ?? this.openMin,
        closeMin: closeMin ?? this.closeMin,
      );

  Map<String, dynamic> toMap() =>
      {'open': open, 'openMin': openMin, 'closeMin': closeMin};

  static ShopDayHours fromMap(dynamic raw, ShopDayHours fallback) {
    if (raw is! Map) return fallback;
    final o = raw['openMin'];
    final c = raw['closeMin'];
    return ShopDayHours(
      open: raw['open'] is bool ? raw['open'] as bool : fallback.open,
      openMin: o is num ? o.toInt() : fallback.openMin,
      closeMin: c is num ? c.toInt() : fallback.closeMin,
    );
  }
}

class ShopSchedule {
  /// True once Admin has saved a schedule. Before that, the defaults below
  /// are used for the date pickers, but no "shop is closed" banners show.
  final bool configured;
  final Map<int, ShopDayHours> days;
  final Map<String, String> closedDates; // 'yyyy-MM-dd' -> label
  final String? closedTodayDate;

  const ShopSchedule({
    required this.configured,
    required this.days,
    required this.closedDates,
    required this.closedTodayDate,
  });

  /// Mon-Fri 8-5, Sat 8-12, Sun closed.
  static Map<int, ShopDayHours> defaultDays() => {
        for (var d = DateTime.monday; d <= DateTime.friday; d++)
          d: const ShopDayHours(open: true, openMin: 480, closeMin: 1020),
        DateTime.saturday:
            const ShopDayHours(open: true, openMin: 480, closeMin: 720),
        DateTime.sunday:
            const ShopDayHours(open: false, openMin: 480, closeMin: 1020),
      };

  factory ShopSchedule.defaults() => ShopSchedule(
        configured: false,
        days: defaultDays(),
        closedDates: const {},
        closedTodayDate: null,
      );

  /// Reads the schedule out of the shopSettings/config document data.
  factory ShopSchedule.fromConfig(Map<String, dynamic>? config) {
    if (config == null) return ShopSchedule.defaults();
    final defaults = defaultDays();
    final rawSchedule = config['schedule'];
    final days = <int, ShopDayHours>{};
    for (var d = DateTime.monday; d <= DateTime.sunday; d++) {
      days[d] = rawSchedule is Map
          ? ShopDayHours.fromMap(rawSchedule['$d'], defaults[d]!)
          : defaults[d]!;
    }
    final closed = <String, String>{};
    final rawClosed = config['closedDates'];
    if (rawClosed is Map) {
      rawClosed.forEach((k, v) => closed['$k'] = v is String ? v : '');
    }
    final today = config['closedTodayDate'];
    return ShopSchedule(
      configured: rawSchedule is Map,
      days: days,
      closedDates: closed,
      closedTodayDate: today is String && today.isNotEmpty ? today : null,
    );
  }

  Map<String, dynamic> scheduleToMap() =>
      {for (final e in days.entries) '${e.key}': e.value.toMap()};

  ShopSchedule copyWith({
    Map<int, ShopDayHours>? days,
    Map<String, String>? closedDates,
  }) =>
      ShopSchedule(
        configured: true,
        days: days ?? this.days,
        closedDates: closedDates ?? this.closedDates,
        closedTodayDate: closedTodayDate,
      );

  static String dateKey(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-'
      '${d.month.toString().padLeft(2, '0')}-'
      '${d.day.toString().padLeft(2, '0')}';

  static bool isSameDay(DateTime a, DateTime b) =>
      a.year == b.year && a.month == b.month && a.day == b.day;

  /// Why the shop is closed on [date], or null when it is open.
  String? closedReason(DateTime date) {
    final key = dateKey(date);
    if (closedTodayDate == key) return 'Closed today';
    final holiday = closedDates[key];
    if (holiday != null) {
      return holiday.isEmpty ? 'Closed' : holiday;
    }
    final hours = days[date.weekday];
    if (hours == null || !hours.open) return 'Closed';
    return null;
  }

  bool isClosedOn(DateTime date) => closedReason(date) != null;

  /// Custom reason for a closed date (e.g. "Holiday"), or null.
  String? holidayLabel(DateTime date) {
    final label = closedDates[dateKey(date)];
    return (label == null || label.isEmpty) ? null : label;
  }

  /// The next day after [from] when the shop is open (looks 60 days ahead).
  DateTime? nextOpenDate(DateTime from) {
    for (var i = 1; i <= 60; i++) {
      final d = DateTime(from.year, from.month, from.day + i);
      if (!isClosedOn(d)) return d;
    }
    return null;
  }

  /// "Tue, Nov 3 (8:00 AM - 5:00 PM)" for the next open day, or null.
  String? nextOpenLabel(DateTime from) {
    final d = nextOpenDate(from);
    if (d == null) return null;
    final wd = _weekdayNames[d.weekday - 1].substring(0, 3);
    return '$wd, ${_monthNames[d.month - 1]} ${d.day} (${hoursLabel(d)})';
  }

  /// True when the shop is closed right now (used for the customer banner).
  bool isClosedToday([DateTime? now]) {
    final n = now ?? DateTime.now();
    if (!configured) return false;
    return isClosedOn(n);
  }

  ShopDayHours? hoursFor(DateTime date) => days[date.weekday];

  /// Hourly bring-in slots for [date], as minutes after midnight.
  /// Empty when the shop is closed. For today, slots already in the past
  /// are skipped.
  List<int> slotsFor(DateTime date, {DateTime? now}) {
    if (isClosedOn(date)) return const [];
    final hours = hoursFor(date)!;
    final n = now ?? DateTime.now();
    final nowMin = n.hour * 60 + n.minute;
    final slots = <int>[];
    for (var m = hours.openMin; m < hours.closeMin; m += 60) {
      if (isSameDay(date, n) && m <= nowMin) continue;
      slots.add(m);
    }
    return slots;
  }

  /// "8:00 AM - 5:00 PM" for [date], or "Closed".
  String hoursLabel(DateTime date) {
    if (isClosedOn(date)) return 'Closed';
    final h = hoursFor(date)!;
    return '${formatMinutes(h.openMin)} - ${formatMinutes(h.closeMin)}';
  }

  static String formatMinutes(int minutes) {
    final h24 = (minutes ~/ 60) % 24;
    final m = minutes % 60;
    final h12 = h24 % 12 == 0 ? 12 : h24 % 12;
    final period = h24 >= 12 ? 'PM' : 'AM';
    return '$h12:${m.toString().padLeft(2, '0')} $period';
  }

  static const _weekdayNames = [
    'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday',
    'Sunday',
  ];
  static const _monthNames = [
    'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
    'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
  ];

  static String weekdayName(int weekday) => _weekdayNames[weekday - 1];

  static String shortDate(DateTime d) =>
      '${_monthNames[d.month - 1]} ${d.day}, ${d.year}';

  /// "Tue, Oct 20 at 9:00 AM"
  static String bringInLabel(DateTime d) {
    final wd = _weekdayNames[d.weekday - 1].substring(0, 3);
    return '$wd, ${_monthNames[d.month - 1]} ${d.day} at '
        '${formatMinutes(d.hour * 60 + d.minute)}';
  }
}
