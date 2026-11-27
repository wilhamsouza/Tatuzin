import 'package:sqflite/sqflite.dart';

import '../../../app/core/database/table_names.dart';

/// Checkout reserves central credit already committed in this SQLite until
/// the corresponding sale is included in the server account snapshot.
abstract final class CentralCheckoutCredit {
  static const availableCentsSql =
      '''
    CASE WHEN c.central_credit_cents IS NULL THEN NULL ELSE MAX(0,
      c.central_credit_cents - COALESCE((
        SELECT SUM(v.haver_utilizado_centavos)
        FROM ${TableNames.vendas} v JOIN ${TableNames.operationalSyncEvents} e
          ON e.entity='sale' AND e.entity_local_id=v.uuid
        WHERE v.cliente_id=c.id AND e.status NOT IN ('conflict', 'rejected')
          AND json_extract(e.payload_json, '\$.creditLedger.version')=1
          AND NOT EXISTS (SELECT 1 FROM json_each(c.central_credit_applied_sales) WHERE value=v.uuid)
      ), 0)
    ) END
  ''';

  static Future<int?> available(DatabaseExecutor db, int customerId) async {
    final rows = await db.rawQuery(
      'SELECT $availableCentsSql AS available FROM ${TableNames.clientes} c WHERE c.id=?',
      [customerId],
    );
    return rows.singleOrNull?['available'] as int?;
  }
}
