import 'package:sqflite/sqflite.dart';
import '../../../app/core/database/table_names.dart';

/// Rebuild the estimate for an opening verified by the server. Disputed
/// entries stay in the ledger and cash history until explicitly reconciled.
Future<void> refreshFiadoEstimate(
  DatabaseExecutor db,
  int id,
  String at, {
  Object? central,
  int? revision,
}) async {
  final row = (await db.query(
    TableNames.fiado,
    where: 'id=?',
    whereArgs: [id],
  )).single;
  if (row['status'] == 'cancelado') return;
  final original = row['valor_original_centavos'] as int;
  final previous = row['confirmed_open_cents'] as int?;
  if (central != null &&
      (central is! int || central < 0 || central > original)) {
    throw StateError('Saldo central incompatível com a abertura.');
  }
  // A late replay cannot undo a confirmed payment.
  final observed = central as int?;
  final priorRevision = row['confirmed_ledger_revision'] as int?;
  final acceptsRevision =
      revision != null && (priorRevision == null || revision >= priorRevision);
  final confirmed = acceptsRevision
      ? observed
      : priorRevision != null
      ? previous
      : observed == null || (previous != null && previous < observed)
      ? previous
      : observed;
  final sums = (await db.rawQuery(
    '''
    SELECT COALESCE(SUM(CASE WHEN l.tipo_lancamento='pagamento' AND
      (l.confirmed_by_pull=1 OR COALESCE(e.status,'') NOT IN ('conflict','rejected'))
      THEN l.valor_centavos WHEN l.tipo_lancamento='ajuste' AND l.confirmed_by_pull=1 THEN l.valor_centavos ELSE 0 END),0) AS paid,
      COALESCE(SUM(CASE WHEN l.tipo_lancamento='pagamento' THEN l.valor_centavos ELSE 0 END),0) AS recorded,
      COUNT(CASE WHEN l.tipo_lancamento NOT IN ('abertura','pagamento') AND l.confirmed_by_pull=0 THEN 1 END) AS adjustments
    FROM ${TableNames.fiadoLancamentos} l LEFT JOIN ${TableNames.operationalSyncEvents} e
      ON e.entity='fiadoReceipt' AND e.event_id=l.uuid WHERE l.fiado_id=?
  ''',
    [id],
  )).single;
  if (sums['adjustments'] != 0) {
    if (central == null) return;
    throw StateError('Nota com ajustes requer conferência.');
  }
  final currentOpen = row['valor_aberto_centavos'] as int;
  final open = (original - (sums['paid'] as int)).clamp(
    0,
    confirmed ?? original,
  );
  // With no central observation, only restore disputed receipts if the
  // recorded ledger explains the current estimate. Older ledgers can be incomplete.
  if (confirmed == null &&
      (currentOpen < original - (sums['recorded'] as int) ||
          currentOpen > open)) {
    return;
  }
  final delta = open - currentOpen;
  if (delta != 0) {
    final changed = await db.rawUpdate(
      'UPDATE ${TableNames.clientes} SET saldo_devedor_centavos=saldo_devedor_centavos+?, atualizado_em=? WHERE id=? AND saldo_devedor_centavos+?>=0',
      [delta, at, row['cliente_id'], delta],
    );
    if (changed != 1) throw StateError('Saldo do cliente requer conferência.');
  }
  await db.update(
    TableNames.fiado,
    {
      'confirmed_open_cents': confirmed,
      if (acceptsRevision) 'confirmed_ledger_revision': revision,
      'valor_aberto_centavos': open,
      'status': open == 0
          ? 'quitado'
          : open == original
          ? 'pendente'
          : 'parcial',
      'quitado_em': open == 0 ? (row['quitado_em'] ?? at) : null,
      if (delta != 0) 'atualizado_em': at,
    },
    where: 'id=?',
    whereArgs: [id],
  );
}
