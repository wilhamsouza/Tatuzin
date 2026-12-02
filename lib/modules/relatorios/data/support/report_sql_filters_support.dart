import '../../domain/entities/report_filter.dart';
import '../../../../app/core/utils/business_time.dart';

class ReportSqlFilterClause {
  const ReportSqlFilterClause({required this.sql, required this.arguments});

  final String sql;
  final List<Object?> arguments;
}

abstract final class ReportSqlFiltersSupport {
  static ReportSqlFilterClause dateRangeClause({
    required String column,
    required ReportFilter filter,
  }) {
    final start = filter.start;
    final end = filter.endExclusive;
    // Purchasing and cost reference dates are calendar fields.
    if (const {
      'data_compra',
      'data_referencia',
    }.contains(column.split('.').last)) {
      return ReportSqlFilterClause(
        sql: ' AND substr($column, 1, 10) >= ? AND substr($column, 1, 10) < ?',
        arguments: [BusinessTime.dateOnly(start), BusinessTime.dateOnly(end)],
      );
    }
    final hasOffset = BusinessTime.sqliteHasOffset(column);
    return ReportSqlFilterClause(
      sql:
          ' AND CASE WHEN $hasOffset THEN julianday($column) >= julianday(?) AND julianday($column) < julianday(?) '
          'ELSE julianday($column) >= julianday(?) AND julianday($column) < julianday(?) END',
      arguments: [
        BusinessTime.calendarBoundary(start).toIso8601String(),
        BusinessTime.calendarBoundary(end).toIso8601String(),
        BusinessTime.wallIso(start),
        BusinessTime.wallIso(end),
      ],
    );
  }

  static void appendDateRange(
    StringBuffer buffer,
    List<Object?> arguments, {
    required String column,
    required ReportFilter filter,
  }) {
    final clause = dateRangeClause(column: column, filter: filter);
    buffer.write(clause.sql);
    arguments.addAll(clause.arguments);
  }

  static void appendOptionalEquality(
    StringBuffer buffer,
    List<Object?> arguments, {
    required String column,
    required Object? value,
  }) {
    if (value == null) {
      return;
    }
    buffer.write(' AND $column = ?');
    arguments.add(value);
  }
}
