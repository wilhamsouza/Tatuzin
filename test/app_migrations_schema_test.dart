import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:tatuzin/app/core/constants/app_constants.dart';
import 'package:tatuzin/app/core/database/migrations.dart';
import 'package:tatuzin/app/core/database/table_names.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  test('preserva as 37 versoes historicas publicadas', () {
    expect(AppConstants.databaseVersion, 44);
    expect(
      AppMigrations.versionsForTesting.take(37).toList(),
      List<int>.generate(37, (i) => i + 1),
    );
  });

  test('estrutura de migrations futuras esta integrada sem versao vazia', () {
    expect(
      AppMigrations.versionsForTesting,
      List<int>.generate(44, (i) => i + 1),
    );

    final migrationsSource = File(
      'lib/app/core/database/migrations.dart',
    ).readAsStringSync();
    final futureSource = File(
      'lib/app/core/database/future_migrations.dart',
    ).readAsStringSync();

    expect(migrationsSource, contains("part 'future_migrations.dart';"));
    expect(migrationsSource, contains('...futureMigrationSteps,'));
    expect(futureSource, contains("part of 'migrations.dart';"));
    expect(
      futureSource,
      contains('MigrationStep(version: 38, up: _createVersion38Schema)'),
    );
    expect(
      futureSource,
      contains('MigrationStep(version: 39, up: _createVersion39Schema)'),
    );
  });

  test('criacao limpa e upgrade antigo chegam ao mesmo schema final', () async {
    final clean = await _openCleanDatabase();
    addTearDown(clean.close);

    final migrated = await _openMigratedDatabaseFromVersion1();
    addTearDown(() async {
      final path = migrated.path;
      await migrated.close();
      await databaseFactory.deleteDatabase(path);
    });

    final cleanSchema = await _schemaSnapshot(clean);
    final migratedSchema = await _schemaSnapshot(migrated);

    expect(migratedSchema, cleanSchema);
    _expectMatchesFixture(cleanSchema, _loadFixture());
  });

  for (final previousVersion in [37, 39, 43]) {
    test(
      'upgrade preserva histórico e fila do SQLite v$previousVersion',
      () async {
        final directory = await Directory.systemTemp.createTemp(
          'tatuzin-upgrade-',
        );
        addTearDown(() => directory.delete(recursive: true));
        final path = '${directory.path}/synthetic.db';
        final older = await openDatabase(
          path,
          version: previousVersion,
          onCreate: AppMigrations.runCreate,
          onConfigure: (db) => db.execute('PRAGMA foreign_keys = ON'),
        );
        final before = await _seedFinancialHistory(older, previousVersion);
        await older.close();

        final upgraded = await openDatabase(
          path,
          version: AppConstants.databaseVersion,
          onUpgrade: AppMigrations.runUpgrade,
          onConfigure: (db) => db.execute('PRAGMA foreign_keys = ON'),
        );
        addTearDown(upgraded.close);
        expect(await upgraded.getVersion(), 44);
        expect(await upgraded.rawQuery('PRAGMA foreign_key_check'), isEmpty);
        expect(
          (await upgraded.rawQuery(
            'PRAGMA integrity_check',
          )).single.values.single,
          'ok',
        );
        for (final entry in before.entries) {
          final rows = await upgraded.query(
            entry.key,
            columns: entry.value.keys.toList(),
          );
          expect(rows, [entry.value], reason: entry.key);
        }
        final customer = (await upgraded.query(TableNames.clientes)).single;
        expect(customer['central_credit_cents'], isNull);
        expect(customer['central_credit_applied_sales'], '[]');
        if (previousVersion < 41) {
          final review = (await upgraded.query('fiado_origin_review')).single;
          expect(review['decision'], 'administrative_review');
          expect(review['recovery_event'], isNull);
        }
      },
    );
  }

  test('helper de coluna e idempotente', () async {
    final db = await openDatabase(inMemoryDatabasePath, version: 1);
    addTearDown(db.close);

    await db.execute('CREATE TABLE helper_test (id INTEGER PRIMARY KEY)');
    await AppMigrations.ensureColumnExistsForTesting(
      db,
      tableName: 'helper_test',
      columnName: 'notes',
      columnDefinition: 'TEXT',
    );
    await AppMigrations.ensureColumnExistsForTesting(
      db,
      tableName: 'helper_test',
      columnName: 'notes',
      columnDefinition: 'TEXT',
    );

    final columns = await db.rawQuery('PRAGMA table_info(helper_test)');
    expect(columns.where((row) => row['name'] == 'notes'), hasLength(1));
  });
}

Future<Map<String, Map<String, Object?>>> _seedFinancialHistory(
  Database db,
  int version,
) async {
  const date = '2026-11-15T08:00:00.000';
  const due = '2026-12-15T00:00:00.000';
  final rows = <String, Map<String, Object?>>{
    TableNames.clientes: {
      'id': 1,
      'uuid': 'synthetic-customer',
      'nome': 'Cliente fictício',
      'saldo_devedor_centavos': 7000,
      'credit_balance': 1100,
      'criado_em': date,
      'atualizado_em': date,
    },
    TableNames.produtos: {
      'id': 2,
      'uuid': 'synthetic-product',
      'nome': 'Produto fictício',
      'tipo_produto': 'unidade',
      'unidade_medida': 'un',
      'custo_centavos': 6000,
      'preco_venda_centavos': 10000,
      'estoque_mil': 2000,
      'criado_em': date,
      'atualizado_em': date,
    },
    TableNames.vendas: {
      'id': 3,
      'uuid': 'synthetic-sale',
      'cliente_id': 1,
      'tipo_venda': 'fiado',
      'forma_pagamento': 'fiado',
      'status': 'ativa',
      'valor_total_centavos': 10000,
      'valor_final_centavos': 10000,
      'numero_cupom': 'synthetic-001',
      'data_venda': date,
    },
    TableNames.fiado: {
      'id': 4,
      'uuid': 'synthetic-debt',
      'venda_id': 3,
      'cliente_id': 1,
      'valor_original_centavos': 10000,
      'valor_aberto_centavos': 7000,
      'vencimento': due,
      'status': 'parcial',
      'criado_em': date,
      'atualizado_em': date,
      if (version >= 42) 'confirmed_open_cents': 10000,
    },
    TableNames.caixaSessoes: {
      'id': 5,
      'uuid': 'synthetic-cash',
      'aberta_em': date,
      'fechada_em': date,
      'troco_inicial_centavos': 5000,
      'saldo_final_centavos': 8000,
      'status': 'fechado',
    },
    TableNames.caixaMovimentos: {
      'id': 6,
      'uuid': 'synthetic-cash-payment',
      'sessao_id': 5,
      'tipo_movimento': 'recebimento_fiado',
      'valor_centavos': 3000,
      'criado_em': date,
    },
    TableNames.fiadoLancamentos: {
      'id': 7,
      'uuid': 'synthetic-receipt',
      'fiado_id': 4,
      'cliente_id': 1,
      'tipo_lancamento': 'pagamento',
      'valor_centavos': 3000,
      'data_lancamento': date,
      'caixa_movimento_id': 6,
    },
    TableNames.customerCreditTransactions: {
      'id': 8,
      'customer_id': 1,
      'amount': 1100,
      'type': 'manual_credit',
      'created_at': date,
    },
    TableNames.operationalSyncEvents: {
      'id': 9,
      'event_id': 'pending-receipt',
      'feature': 'pdv',
      'entity': 'fiadoReceipt',
      'entity_local_id': 'synthetic-receipt',
      'operation': 'append',
      'occurred_at': date,
      'created_at': date,
      'updated_at': date,
      'payload_json': '{"amountCents":3000}',
      'status': 'pending',
      'attempt_count': 2,
    },
    if (version >= 40)
      'fiado_pull_pending': {
        'company_id': 'synthetic-tenant',
        'server_version': '41',
        'event_json': '{}',
        'reason': 'fixture',
        'received_at': date,
      },
  };
  for (final entry in rows.entries) {
    await db.insert(entry.key, entry.value);
  }
  return rows;
}

Future<Database> _openCleanDatabase() {
  return openDatabase(
    inMemoryDatabasePath,
    version: AppConstants.databaseVersion,
    onCreate: AppMigrations.runCreate,
  );
}

Future<Database> _openMigratedDatabaseFromVersion1() async {
  final path =
      '${Directory.systemTemp.path}/tatuzin_migration_${DateTime.now().microsecondsSinceEpoch}.db';
  var db = await openDatabase(
    path,
    version: 1,
    onCreate: AppMigrations.runCreate,
  );
  await db.close();

  db = await openDatabase(
    path,
    version: AppConstants.databaseVersion,
    onUpgrade: AppMigrations.runUpgrade,
  );
  return db;
}

Future<Map<String, Object?>> _schemaSnapshot(Database db) async {
  final objects = await db.rawQuery('''
    SELECT type, name, tbl_name, sql
    FROM sqlite_master
    WHERE name NOT LIKE 'sqlite_%'
    ORDER BY type, name
  ''');

  final tableNames = objects
      .where((row) => row['type'] == 'table')
      .map((row) => row['name']! as String)
      .toList(growable: false);

  final tables = <String, Object?>{};
  for (final table in tableNames) {
    tables[table] = {
      'columns': await _columns(db, table),
      'foreignKeys': await _foreignKeys(db, table),
      'indexes': await _indexes(db, table),
    };
  }

  return {
    'version': AppConstants.databaseVersion,
    'objects': objects
        .map(
          (row) => {
            'type': row['type'],
            'name': row['name'],
            'table': row['tbl_name'],
            'sql': _normalizeSql(row['sql']?.toString()),
          },
        )
        .toList(growable: false),
    'tables': tables,
  };
}

Future<List<Object?>> _columns(Database db, String table) async {
  final rows = await db.rawQuery('PRAGMA table_info($table)');
  return rows
      .map(
        (row) => {
          'name': row['name'],
          'type': row['type'],
          'notnull': row['notnull'],
          'default': row['dflt_value'],
          'pk': row['pk'],
        },
      )
      .toList(growable: false);
}

Future<List<Object?>> _foreignKeys(Database db, String table) async {
  final rows = await db.rawQuery('PRAGMA foreign_key_list($table)');
  return rows
      .map(
        (row) => {
          'from': row['from'],
          'table': row['table'],
          'to': row['to'],
          'onUpdate': row['on_update'],
          'onDelete': row['on_delete'],
        },
      )
      .toList(growable: false);
}

Future<List<Object?>> _indexes(Database db, String table) async {
  final rows = await db.rawQuery('PRAGMA index_list($table)');
  return rows
      .map(
        (row) => {
          'name': row['name'],
          'unique': row['unique'],
          'origin': row['origin'],
          'partial': row['partial'],
        },
      )
      .toList(growable: false);
}

Map<String, Object?> _loadFixture() {
  final file = File('test/fixtures/sqlite_schema_v37_snapshot.json');
  return jsonDecode(file.readAsStringSync()) as Map<String, Object?>;
}

void _expectMatchesFixture(
  Map<String, Object?> schema,
  Map<String, Object?> fixture,
) {
  expect(schema['version'], AppConstants.databaseVersion);
  expect(
    AppMigrations.versionsForTesting.take(37).toList(),
    fixture['migrationVersions'],
  );

  final tables = schema['tables']! as Map<String, Object?>;
  final fixtureTables = fixture['tables']! as Map<String, Object?>;
  for (final entry in fixtureTables.entries) {
    expect(tables, contains(entry.key));
    final table = tables[entry.key]! as Map<String, Object?>;
    final expectedColumns = List<String>.from(entry.value as List<dynamic>);
    final actualColumns = (table['columns']! as List<Object?>)
        .cast<Map<String, Object?>>()
        .map((row) => row['name'])
        .toList(growable: false);
    expect(actualColumns, containsAll(expectedColumns), reason: entry.key);
  }

  final objectNames = (schema['objects']! as List<Object?>)
      .cast<Map<String, Object?>>()
      .map((row) => row['name'])
      .toSet();
  expect(
    objectNames,
    containsAll(List<String>.from(fixture['indexes']! as List<dynamic>)),
  );
  expect(
    objectNames,
    containsAll(List<String>.from(fixture['triggers']! as List<dynamic>)),
  );
}

String? _normalizeSql(String? sql) {
  return sql
      ?.replaceAll(
        RegExp(r'\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d+'),
        '<timestamp>',
      )
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
}
