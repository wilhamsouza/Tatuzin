import 'package:flutter_test/flutter_test.dart';
import 'package:tatuzin_admin_web/src/core/utils/admin_formatters.dart';

void main() {
  test('períodos e vencimentos mantêm seu dia escrito', () {
    expect(AdminFormatters.formatIsoDate('2026-12-01'), '01/12/2026');
    expect(
      AdminFormatters.formatIsoDate('2026-12-01T00:00:00.000Z'),
      '01/12/2026',
    );
    expect(
      AdminFormatters.formatIsoDate('2026-12-01T00:00:00+09:00'),
      '01/12/2026',
    );
    expect(
      AdminFormatters.formatCalendarDate(DateTime.utc(2026, 12, 1)),
      '01/12/2026',
    );
  });
}
