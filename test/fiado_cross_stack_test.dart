import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:tatuzin/app/core/app_context/app_operational_context.dart';
import 'package:tatuzin/app/core/config/app_environment.dart';
import 'package:tatuzin/app/core/database/app_database.dart';
import 'package:tatuzin/app/core/database/table_names.dart';
import 'package:tatuzin/app/core/session/app_session.dart';
import 'package:tatuzin/app/core/sync/sqlite_operational_sync_queue_repository.dart';
import 'package:tatuzin/app/core/sync/operational_sync_projection_applier.dart';
import 'package:tatuzin/app/core/sync/operational_sync_remote_datasource.dart';
import 'package:tatuzin/modules/caixa/data/cash_database_support.dart';
import 'package:tatuzin/modules/caixa/data/cash_workspace_store.dart';
import 'package:tatuzin/modules/fiado/data/sqlite_fiado_repository.dart';
import 'package:tatuzin/modules/fiado/domain/entities/fiado_payment_input.dart';
import 'package:tatuzin/modules/vendas/domain/entities/sale_enums.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;
  final raw = Platform.environment['TATUZIN_FIADO_TEST_FIXTURE'];
  test(
    'SQLite offline → API → PostgreSQL → reenvio e consulta independente',
    () async {
      final fixture = jsonDecode(raw!) as Map<String, dynamic>;
      final endpoint = Uri.parse(fixture['base'] as String);
      expect(endpoint.host, '127.0.0.1');
      // Flutter tests replace HttpClient globally; this opt-in integration test
      // talks only to the loopback test API started by its backend harness.
      final previousOverrides = HttpOverrides.current;
      HttpOverrides.global = null;
      addTearDown(() => HttpOverrides.global = previousOverrides);
      final isolation = 'fiado-cross-${DateTime.now().microsecondsSinceEpoch}';
      final app = AppDatabase.forIsolationKey(isolation);
      addTearDown(() async {
        await app.close();
        await AppDatabase.deleteDatabaseForIsolationKeyForTesting(isolation);
      });
      final db = await app.database;
      final now = DateTime.now();
      final iso = now.toIso8601String();
      final secondIsolation = '$isolation-device-b';
      final secondApp = AppDatabase.forIsolationKey(secondIsolation);
      addTearDown(() async {
        await secondApp.close();
        await AppDatabase.deleteDatabaseForIsolationKeyForTesting(
          secondIsolation,
        );
      });
      final secondDb = await secondApp.database;
      final customerB = await secondDb.insert(TableNames.clientes, {
        'uuid': fixture['customerUuid'],
        'nome': 'Cliente de teste',
        'saldo_devedor_centavos': 10000,
        'criado_em': iso,
        'atualizado_em': iso,
      });
      final saleB = await secondDb.insert(TableNames.vendas, {
        'uuid': fixture['saleUuid'],
        'cliente_id': customerB,
        'tipo_venda': 'fiado',
        'forma_pagamento': 'fiado',
        'status': 'ativa',
        'valor_total_centavos': 10000,
        'desconto_centavos': 0,
        'acrescimo_centavos': 0,
        'valor_final_centavos': 10000,
        'numero_cupom': 'E2E',
        'data_venda': iso,
      });
      await secondDb.insert(TableNames.fiado, {
        'uuid': 'test-debt-b',
        'venda_id': saleB,
        'cliente_id': customerB,
        'valor_original_centavos': 10000,
        'valor_aberto_centavos': 10000,
        'vencimento': iso,
        'status': 'pendente',
        'criado_em': iso,
        'atualizado_em': iso,
      });
      final sessionId = await CashDatabaseSupport.ensureOpenSession(
        db,
        timestamp: now,
      );
      await db.update(
        TableNames.caixaSessoes,
        {'uuid': fixture['sessionUuid']},
        where: 'id = ?',
        whereArgs: [sessionId],
      );
      await CashWorkspaceStore.write(db, 'cash.employee.context', {
        'version': 3,
        'employeeId': fixture['userId'],
        'clientInstanceId': fixture['client'],
      });
      await CashWorkspaceStore.write(
        db,
        'cash.owner:${fixture['sessionUuid']}',
        {
          'version': 3,
          'employeeId': fixture['userId'],
          'joined': true,
          'joinedClientInstanceId': fixture['client'],
        },
      );
      final customer = await db.insert(TableNames.clientes, {
        'uuid': fixture['customerUuid'],
        'nome': 'Cliente de teste',
        'saldo_devedor_centavos': 10000,
        'criado_em': iso,
        'atualizado_em': iso,
      });
      final sale = await db.insert(TableNames.vendas, {
        'uuid': fixture['saleUuid'],
        'cliente_id': customer,
        'tipo_venda': 'fiado',
        'forma_pagamento': 'fiado',
        'status': 'ativa',
        'valor_total_centavos': 10000,
        'desconto_centavos': 0,
        'acrescimo_centavos': 0,
        'valor_final_centavos': 10000,
        'numero_cupom': 'E2E',
        'data_venda': iso,
      });
      final debt = await db.insert(TableNames.fiado, {
        'uuid': 'test-debt',
        'venda_id': sale,
        'cliente_id': customer,
        'valor_original_centavos': 10000,
        'valor_aberto_centavos': 10000,
        'vencimento': iso,
        'status': 'pendente',
        'criado_em': iso,
        'atualizado_em': iso,
      });
      final repository = SqliteFiadoRepository(
        app,
        AppOperationalContext(
          environment: const AppEnvironment.localDefault(),
          session: AppSession.localDefault(),
        ),
      );
      expect((await repository.fetchDetail(debt)).account.openCents, 10000);
      final http = HttpClient();
      addTearDown(http.close);
      Future<Map<String, dynamic>> call(
        String method,
        String path,
        String token,
        String client, [
        Map<String, dynamic>? body,
      ]) async {
        final request = await http.openUrl(method, endpoint.resolve(path));
        request.headers.set('Authorization', 'Bearer $token');
        request.headers.set('X-Client-Instance-Id', client);
        if (body != null) {
          request.headers.contentType = ContentType.json;
          request.write(jsonEncode(body));
        }
        final response = await request.close();
        final text = await utf8.decoder.bind(response).join();
        expect(
          response.statusCode,
          anyOf(200, 202),
          reason: 'test API returned ${response.statusCode}: $text',
        );
        return jsonDecode(text) as Map<String, dynamic>;
      }

      Future<int> centralDebt() async {
        final result = await call(
          'GET',
          '/api/owner/financial/receivables',
          fixture['secondToken'] as String,
          fixture['secondClient'] as String,
        );
        return (result['summary'] as Map<String, dynamic>)['openAmountCents']
            as int;
      }

      expect(await centralDebt(), 10000);
      final dashboardBefore = await call(
        'GET',
        '/api/owner/dashboard/business',
        fixture['secondToken'] as String,
        fixture['secondClient'] as String,
      );
      final salesBefore = dashboardBefore['sales'] as Map<String, dynamic>;
      expect(salesBefore['todayAmountCents'], 10000);
      expect(salesBefore['todayCount'], 1);
      await db.execute('''
        CREATE TEMP TRIGGER fail_fiado_outbox BEFORE INSERT ON ${TableNames.operationalSyncEvents}
        WHEN NEW.entity = 'fiadoReceipt' BEGIN SELECT RAISE(ABORT, 'simulated outbox failure'); END
      ''');
      await expectLater(
        repository.registerPayment(
          FiadoPaymentInput(
            fiadoId: debt,
            amountCents: 4000,
            paymentMethod: PaymentMethod.cash,
          ),
        ),
        throwsA(isA<Exception>()),
      );
      expect((await repository.fetchDetail(debt)).account.openCents, 10000);
      expect(await db.query(TableNames.caixaMovimentos), isEmpty);
      await db.execute('DROP TRIGGER fail_fiado_outbox');
      // No network calls occur while this local transaction is executed.
      await repository.registerPayment(
        FiadoPaymentInput(
          fiadoId: debt,
          amountCents: 4000,
          paymentMethod: PaymentMethod.cash,
        ),
      );
      expect((await repository.fetchDetail(debt)).account.openCents, 6000);
      final queue = SqliteOperationalSyncQueueRepository(app);
      final pending = await queue.listPending(limit: 50, retryOnly: false);
      final item = pending.singleWhere(
        (entry) => entry.event.entity == 'fiadoReceipt',
      );
      expect(item.status.name, 'pending');
      // Reconnect to the read-only second client before sending: the server
      // cannot have applied the receipt while it existed only in SQLite.
      expect(await centralDebt(), 10000);
      final event = item.event.toJson();
      expect(event['entityLocalId'], item.event.eventId);
      await queue.markPushing([item], startedAt: DateTime.now());
      final body = {
        'protocolVersion': 2,
        'events': [event],
      };
      final first = await call(
        'POST',
        '/api/sync/push',
        fixture['token'] as String,
        fixture['client'] as String,
        body,
      );
      expect((first['accepted'] as List), hasLength(1));
      // Simulate losing the successful response before the local queue is updated.
      final stillPushing = await db.query(
        TableNames.operationalSyncEvents,
        where: 'event_id = ?',
        whereArgs: [item.event.eventId],
      );
      expect(stillPushing.single['status'], 'pushing');
      expect(
        await queue.recoverStalePushing(
          staleAfter: Duration.zero,
          now: DateTime.now().add(const Duration(seconds: 1)),
        ),
        1,
      );
      final resumed = (await queue.listPending(
        limit: 50,
        retryOnly: false,
      )).singleWhere((entry) => entry.event.eventId == item.event.eventId);
      expect(resumed.event.toJson(), event);
      final retry = await call(
        'POST',
        '/api/sync/push',
        fixture['token'] as String,
        fixture['client'] as String,
        {
          'protocolVersion': 2,
          'events': [resumed.event.toJson()],
        },
      );
      final duplicate =
          (retry['duplicates'] as List).single as Map<String, dynamic>;
      await queue.markDuplicate(
        eventId: item.event.eventId,
        serverVersion: duplicate['serverVersion'] as String?,
        processedAt: DateTime.now(),
      );
      final local = await db.query(
        TableNames.operationalSyncEvents,
        where: 'event_id = ?',
        whereArgs: [item.event.eventId],
      );
      expect(local.single['status'], 'duplicate');
      expect((await repository.fetchDetail(debt)).account.openCents, 6000);
      expect(await centralDebt(), 6000);
      final pull = await call(
        'GET',
        '/api/sync/pull?sinceVersion=0&features=pdv',
        fixture['secondToken'] as String,
        fixture['secondClient'] as String,
      );
      final response = OperationalSyncPullResponse.fromJson(pull);
      final remoteReceipt = response.changes.singleWhere(
        (entry) => entry.entity == 'fiadoReceipt',
      );
      final applierB = SqliteOperationalSyncProjectionApplier(
        appDatabase: secondApp,
        companyRemoteId: fixture['companyId'] as String,
      );
      await applierB.apply(remoteReceipt);
      await applierB.apply(remoteReceipt);
      expect(
        (await secondDb.query(
          TableNames.fiado,
        )).single['valor_aberto_centavos'],
        6000,
      );
      expect(
        (await secondDb.query(
          TableNames.clientes,
        )).single['saldo_devedor_centavos'],
        6000,
      );
      expect(await secondDb.query(TableNames.fiadoLancamentos), hasLength(1));
      final dashboardAfter = await call(
        'GET',
        '/api/owner/dashboard/business',
        fixture['secondToken'] as String,
        fixture['secondClient'] as String,
      );
      final salesAfter = dashboardAfter['sales'] as Map<String, dynamic>;
      expect(salesAfter['todayAmountCents'], salesBefore['todayAmountCents']);
      expect(salesAfter['todayCount'], salesBefore['todayCount']);
    },
    skip: raw == null ? 'Requires disposable cross-stack fixture' : false,
  );
}
