import 'package:timezone/data/latest.dart' as tz_data;
import 'package:timezone/timezone.dart' as tz;

abstract final class BusinessTime {
  static const zoneName = String.fromEnvironment(
    'TATUZIN_BUSINESS_TIME_ZONE',
    defaultValue: 'America/Sao_Paulo',
  );
  static final tz.Location _zone = _loadZone();

  static tz.Location _loadZone() {
    tz_data.initializeTimeZones();
    return tz.getLocation(zoneName);
  }

  static final _datePrefix = RegExp(r'^\d{4}-\d{2}-\d{2}(?:[T ]|$)');

  static DateTime inZone(DateTime instant) =>
      tz.TZDateTime.from(instant, _zone);

  static DateTime calendarDay(DateTime instant) {
    final local = inZone(instant);
    return DateTime(local.year, local.month, local.day);
  }

  static DateTime calendarBoundary(DateTime day) =>
      tz.TZDateTime(_zone, day.year, day.month, day.day).toUtc();

  static DateTime wallInstant(DateTime wall) => tz.TZDateTime(
    _zone,
    wall.year,
    wall.month,
    wall.day,
    wall.hour,
    wall.minute,
    wall.second,
    wall.millisecond,
    wall.microsecond,
  ).toUtc();

  static String wallIso(DateTime wall) => DateTime.utc(
    wall.year,
    wall.month,
    wall.day,
    wall.hour,
    wall.minute,
    wall.second,
    wall.millisecond,
    wall.microsecond,
  ).toIso8601String();

  static DateTime? tryParseInstant(String raw) {
    final parsed = DateTime.tryParse(raw);
    if (parsed == null || parsed.isUtc) return parsed;
    // Legacy SQLite timestamps were written as wall time without an offset.
    // Parse the components independently of the device's current timezone.
    final wall = DateTime.tryParse('${raw.trim()}Z');
    if (wall == null) return null;
    return DateTime.fromMillisecondsSinceEpoch(
      _zone.translateToUtc(wall.millisecondsSinceEpoch),
      isUtc: true,
    ).add(Duration(microseconds: wall.microsecond));
  }

  static DateTime parseInstant(String raw) =>
      tryParseInstant(raw) ??
      (throw FormatException('Data e hora inválidas', raw));

  static String dateOnly(DateTime day) =>
      '${day.year.toString().padLeft(4, '0')}-${day.month.toString().padLeft(2, '0')}-${day.day.toString().padLeft(2, '0')}';

  // Compatibility encoding for older endpoints backed by a SQL timestamp.
  static String dateOnlyOnWire(DateTime day) =>
      '${dateOnly(day)}T00:00:00.000Z';

  static DateTime parseDateOnly(String raw) {
    if (!_datePrefix.hasMatch(raw)) {
      throw FormatException('Data comercial inválida', raw);
    }
    final value = raw.substring(0, 10);
    final parsed = DateTime.parse(value);
    if (dateOnly(parsed) != value) {
      throw FormatException('Data comercial inválida', raw);
    }
    return parsed;
  }

  static String sqliteHasOffset(String column) =>
      "(length($column) > 16 AND (lower(substr($column, -1)) = 'z' OR substr($column, -6, 1) IN ('+', '-') OR substr($column, -5, 1) IN ('+', '-')))";

  static String sqliteWallTime(String column, DateTime start, DateTime end) {
    final lower = calendarBoundary(start).millisecondsSinceEpoch;
    final upper = calendarBoundary(end).millisecondsSinceEpoch;
    final branches = <String>[];
    for (final transition in _zone.transitionAt.reversed) {
      if (transition >= upper) continue;
      if (transition <= lower) break;
      final seconds = _zone.timeZone(transition).offset.inSeconds;
      branches.add(
        "WHEN julianday($column) >= ${transition / 86400000 + 2440587.5} THEN '$seconds seconds'",
      );
    }
    final seconds = _zone.timeZone(lower).offset.inSeconds;
    final modifier = branches.isEmpty
        ? "'$seconds seconds'"
        : "CASE ${branches.join(' ')} ELSE '$seconds seconds' END";
    return "CASE WHEN ${sqliteHasOffset(column)} THEN strftime('%Y-%m-%d %H:%M:%f', $column, $modifier) ELSE $column END";
  }

  static String sqliteOrderTime(String column) {
    final branches = <String>[];
    for (final transition in _zone.transitionAt.reversed) {
      if (transition <= 0) break;
      final offset = _zone.timeZone(transition).offset;
      final wall = transition + offset.inMilliseconds;
      branches.add(
        'WHEN julianday($column) >= ${wall / 86400000 + 2440587.5} '
        'THEN ${offset.inSeconds}',
      );
    }
    final seconds = _zone.timeZone(0).offset.inSeconds;
    final offset = branches.isEmpty
        ? '$seconds'
        : 'CASE ${branches.join(' ')} ELSE $seconds END';
    return 'CASE WHEN ${sqliteHasOffset(column)} THEN julianday($column) '
        'ELSE julianday($column) - ($offset) / 86400.0 END';
  }

  static String sqliteWallComparison(String column, String comparison) =>
      'CASE WHEN ${sqliteHasOffset(column)} THEN julianday($column) $comparison julianday(?) '
      'ELSE julianday($column) $comparison julianday(?) END';

  static List<String> sqliteInstantArguments(DateTime instant) => [
    instant.toUtc().toIso8601String(),
    wallIso(inZone(instant)),
  ];
}
