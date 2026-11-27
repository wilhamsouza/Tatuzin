part of 'migrations.dart';

// Versions 1-37 are published history and stay frozen in migrations.dart.
// Add future migration steps here so new work can be grouped without renumbering
// or reordering already distributed versions.
const List<MigrationStep> futureMigrationSteps = <MigrationStep>[
  MigrationStep(version: 38, up: _createVersion38Schema),
  MigrationStep(version: 39, up: _createVersion39Schema),
  MigrationStep(version: 40, up: _createVersion40Schema),
  MigrationStep(version: 41, up: _createVersion41Schema),
  MigrationStep(version: 42, up: _createVersion42Schema),
  MigrationStep(version: 43, up: _createVersion43Schema),
  MigrationStep(version: 44, up: _createVersion44Schema),
];

Future<void> _createVersion38Schema(DatabaseExecutor db) async {
  await db.execute(
    'ALTER TABLE ${TableNames.vendas} ADD COLUMN customer_assignment_locked INTEGER NOT NULL DEFAULT 0',
  );
  await db.execute(
    'ALTER TABLE ${TableNames.vendas} ADD COLUMN customer_assignment_revision INTEGER NOT NULL DEFAULT 0',
  );
  await db.execute(
    'ALTER TABLE ${TableNames.vendas} ADD COLUMN seller_remote_user_id TEXT',
  );
  await db.execute('''CREATE TABLE sale_customer_assignments (
    event_id TEXT PRIMARY KEY,
    sale_id INTEGER NOT NULL REFERENCES ${TableNames.vendas}(id),
    previous_client_id INTEGER,
    client_id INTEGER NOT NULL REFERENCES ${TableNames.clientes}(id),
    expected_revision INTEGER NOT NULL,
    actor_user_id TEXT NOT NULL,
    device_id TEXT NOT NULL,
    occurred_at TEXT NOT NULL
  )''');
  await db.execute(
    'CREATE INDEX idx_sale_customer_assignments_sale ON sale_customer_assignments(sale_id, expected_revision)',
  );
}

Future<void> _createVersion39Schema(DatabaseExecutor db) async {
  await db.execute(
    'ALTER TABLE ${TableNames.produtos} ADD COLUMN catalog_revision INTEGER',
  );
}

Future<void> _createVersion40Schema(DatabaseExecutor db) async {
  await db.execute('''CREATE TABLE fiado_pull_pending (
    company_id TEXT NOT NULL, server_version TEXT NOT NULL, event_json TEXT NOT NULL,
    reason TEXT NOT NULL, received_at TEXT NOT NULL, last_attempt TEXT, applied_at TEXT,
    PRIMARY KEY(company_id, server_version)
  )''');
}

Future<void> _createVersion41Schema(DatabaseExecutor db) async {
  await db.execute('''CREATE TABLE fiado_origin_review (
    note_uuid TEXT PRIMARY KEY, origin_event TEXT, recovery_event TEXT, decision TEXT NOT NULL,
    reviewed_at TEXT NOT NULL
  )''');
  await db.execute(
    'CREATE INDEX IF NOT EXISTS idx_fiado_opening_history ON ${TableNames.fiadoLancamentos}(fiado_id,tipo_lancamento)',
  );
  await db.execute(
    'CREATE INDEX IF NOT EXISTS idx_fiado_origin_lookup ON ${TableNames.operationalSyncEvents}(entity,entity_local_id,operation)',
  );
  final rows = await db.rawQuery('''
    SELECT f.*, v.uuid AS sale_uuid, v.valor_final_centavos AS sale_total,
      v.cliente_id AS sale_customer, v.status AS sale_status, c.uuid AS customer_uuid,
      l.uuid AS opening_uuid, l.valor_centavos AS opening_amount, l.data_lancamento AS opened,
      l.cliente_id AS opening_customer, e.event_id, e.payload_json,
      (SELECT COALESCE(SUM(valor_centavos),0) FROM ${TableNames.fiadoLancamentos} WHERE fiado_id=f.id AND tipo_lancamento='pagamento') AS paid,
      (SELECT COUNT(*) FROM ${TableNames.fiadoLancamentos} p WHERE p.fiado_id=f.id AND
        (p.tipo_lancamento NOT IN ('abertura','pagamento') OR (p.tipo_lancamento='pagamento' AND
        NOT EXISTS (SELECT 1 FROM ${TableNames.operationalSyncEvents} r WHERE r.entity='fiadoReceipt' AND r.entity_local_id=p.uuid)))) AS unproven,
      (SELECT COUNT(*) FROM ${TableNames.fiadoLancamentos} WHERE fiado_id=f.id AND tipo_lancamento='abertura') AS openings,
      (SELECT COUNT(*) FROM ${TableNames.operationalSyncEvents} WHERE entity='sale' AND operation='create' AND entity_local_id=v.uuid) AS origins
    FROM ${TableNames.fiado} f JOIN ${TableNames.vendas} v ON v.id=f.venda_id
    JOIN ${TableNames.clientes} c ON c.id=f.cliente_id
    LEFT JOIN ${TableNames.fiadoLancamentos} l ON l.fiado_id=f.id AND l.tipo_lancamento='abertura'
    LEFT JOIN ${TableNames.operationalSyncEvents} e ON e.entity='sale' AND e.operation='create' AND e.entity_local_id=v.uuid
    GROUP BY f.id
  ''');
  final now = DateTime.now().toUtc();
  for (final row in rows) {
    Object? payload;
    try {
      payload = jsonDecode(row['payload_json'] as String? ?? 'null');
    } on FormatException {
      payload = null;
    }
    if (payload is Map && payload['fiadoNote'] != null && row['origins'] == 1) {
      continue;
    }
    String? recoveryId;
    if (row['origins'] == 1 &&
        row['openings'] == 1 &&
        row['unproven'] == 0 &&
        row['valor_aberto_centavos'] ==
            (row['valor_original_centavos'] as int) - (row['paid'] as int) &&
        row['sale_status'] == 'ativa' &&
        row['opening_customer'] == row['cliente_id'] &&
        row['sale_customer'] == row['cliente_id'] &&
        row['opened'] == row['criado_em'] &&
        row['opening_amount'] == row['valor_original_centavos'] &&
        row['sale_total'] == row['valor_original_centavos'] &&
        DateTime.tryParse(row['vencimento'] as String) != null &&
        payload is Map &&
        payload['saleType'] == 'fiado' &&
        payload['uuid'] == row['sale_uuid'] &&
        payload['customerUuid'] == row['customer_uuid'] &&
        payload['finalCents'] == row['sale_total'] &&
        payload['soldAt'] == row['opened']) {
      recoveryId = OperationalSyncEvent.buildEventId(
        entity: 'fiadoNoteRecovery',
        operation: 'create',
        localIdentity: row['uuid']!,
      );
      await db.insert(TableNames.operationalSyncEvents, {
        'event_id': recoveryId,
        'feature': 'pdv',
        'entity': 'fiadoNoteRecovery',
        'operation': 'create',
        'entity_local_id': row['uuid'],
        'occurred_at': now.toIso8601String(),
        'created_at': now.toIso8601String(),
        'updated_at': now.toIso8601String(),
        'status': 'pending',
        'payload_json': jsonEncode({
          'originEventId': row['event_id'],
          'fiadoNote': {
            'version': 1,
            'saleUuid': row['sale_uuid'],
            'customerUuid': row['customer_uuid'],
            'localUuid': row['uuid'],
            'openingUuid': row['opening_uuid'],
            'originalCents': row['sale_total'],
            'openedAt': row['opened'],
            'dueAt': row['vencimento'],
          },
        }),
      });
    }
    await db.insert('fiado_origin_review', {
      'note_uuid': row['uuid'],
      'origin_event': row['event_id'],
      'recovery_event': recoveryId,
      'decision': recoveryId == null
          ? 'administrative_review'
          : 'submitted_for_verification',
      'reviewed_at': now.toIso8601String(),
    });
  }
}

Future<void> _createVersion42Schema(DatabaseExecutor db) async {
  await db.execute(
    'ALTER TABLE ${TableNames.fiado} ADD COLUMN confirmed_open_cents INTEGER',
  );
  await db.execute(
    'ALTER TABLE ${TableNames.fiadoLancamentos} ADD COLUMN confirmed_by_pull INTEGER NOT NULL DEFAULT 0',
  );
}

Future<void> _createVersion43Schema(DatabaseExecutor db) async {
  await db.execute(
    'ALTER TABLE ${TableNames.operationalSyncEvents} ADD COLUMN financial_review_decision TEXT',
  );
  await db.execute(
    'ALTER TABLE ${TableNames.fiado} ADD COLUMN confirmed_ledger_revision INTEGER',
  );
  await db.execute(
    'ALTER TABLE ${TableNames.fiadoLancamentos} ADD COLUMN reverses_payment_uuid TEXT',
  );
  await db.execute(
    'CREATE UNIQUE INDEX idx_fiado_reversed_payment ON ${TableNames.fiadoLancamentos}(reverses_payment_uuid)',
  );
}

Future<void> _createVersion44Schema(DatabaseExecutor db) async {
  await db.execute(
    'ALTER TABLE ${TableNames.clientes} ADD COLUMN central_credit_cents INTEGER',
  );
  await db.execute(
    'ALTER TABLE ${TableNames.clientes} ADD COLUMN central_credit_revision INTEGER',
  );
  await db.execute(
    "ALTER TABLE ${TableNames.clientes} ADD COLUMN central_credit_applied_sales TEXT NOT NULL DEFAULT '[]'",
  );
}
