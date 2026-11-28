import 'package:flutter_test/flutter_test.dart';
import 'package:tatuzin_owner_web/src/core/widgets/owner_formatters.dart';

void main() {
  test(
    'caixa e vendas usam o mesmo dia comercial ao atravessar a meia-noite UTC',
    () {
      expect(
        OwnerFormatters.dateTime('2026-12-01T02:59:00.000Z'),
        '30/11/2026 23:59',
      );
      expect(
        OwnerFormatters.dateTime('2026-12-01T00:01:00-03:00'),
        '01/12/2026 00:01',
      );
      expect(
        OwnerFormatters.calendarDate('2026-12-01T00:00:00.000Z'),
        '01/12/2026',
      );
    },
  );
}
