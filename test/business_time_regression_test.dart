import 'package:flutter_test/flutter_test.dart';
import 'package:tatuzin/app/core/formatters/app_formatters.dart';
import 'package:tatuzin/app/core/utils/business_time.dart';
import 'package:tatuzin/modules/caixa/data/models/remote_cash_session_record.dart';

void main() {
  test('abertura, movimentação e fechamento seguem o horário de São Paulo', () {
    final session = RemoteCashSessionRecord.fromJson({
      'id': 'cash',
      'openedAt': '2026-11-28T12:42:00Z',
      'closedAt': '2026-11-28T12:45:00Z',
      'createdAt': '2026-11-28T12:42:00Z',
      'updatedAt': '2026-11-28T12:45:00Z',
    });
    final opened = session.openedAt;
    final closed = session.closedAt!;
    final movement = BusinessTime.parseInstant('2026-11-28T09:43:00');
    expect(movement, BusinessTime.parseInstant('2026-11-28T09:43:00-03:00'));

    expect(opened.isBefore(movement), isTrue);
    expect(movement.isBefore(closed), isTrue);
    expect([opened, movement, closed].map(AppFormatters.shortDateTime), [
      '28/11/2026 09:42',
      '28/11/2026 09:43',
      '28/11/2026 09:45',
    ]);
  });

  test('virada comercial usa São Paulo mesmo quando UTC já virou o mês', () {
    final last = BusinessTime.parseInstant('2026-12-01T02:59:59.999Z');
    final first = BusinessTime.parseInstant('2026-12-01T03:00:00.000Z');
    expect(BusinessTime.dateOnly(BusinessTime.calendarDay(last)), '2026-11-30');
    expect(
      BusinessTime.dateOnly(BusinessTime.calendarDay(first)),
      '2026-12-01',
    );
    expect(BusinessTime.calendarBoundary(DateTime(2026, 12)), first);
    expect(
      BusinessTime.inZone(
        BusinessTime.parseInstant('2018-11-05T02:15:00Z'),
      ).hour,
      0,
    );
  });

  test('vencimento preserva a data escrita com ou sem offset', () {
    for (final raw in [
      '2026-12-01',
      '2026-12-01T00:00:00Z',
      '2026-12-01T00:00:00+14:00',
    ]) {
      final date = BusinessTime.parseDateOnly(raw);
      expect(AppFormatters.shortDate(date), '01/12/2026');
      expect(BusinessTime.dateOnlyOnWire(date), '2026-12-01T00:00:00.000Z');
    }
  });
}
