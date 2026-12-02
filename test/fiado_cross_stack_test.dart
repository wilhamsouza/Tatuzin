import 'dart:convert';
import 'dart:io';
import 'package:tatuzin/app/core/database/migrations.dart';
import 'package:tatuzin/app/core/sync/app_snapshot_remote_datasource.dart';
import 'package:tatuzin/modules/clientes/data/sqlite_client_repository.dart';
import 'package:tatuzin/modules/clientes/data/models/remote_customer_record.dart';
import 'support/sale_inventory_test_support.dart';
import 'package:tatuzin/app/core/session/company_context.dart';
import 'package:tatuzin/modules/vendas/domain/entities/checkout_input.dart';
import 'package:tatuzin/modules/vendas/data/sqlite_sale_repository.dart';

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
        'saldo_devedor_centavos': 0,
        'criado_em': iso,
        'atualizado_em': iso,
      });
      final context = AppOperationalContext(
        environment: const AppEnvironment.localDefault(),
        session: AppSession.localDefault().copyWith(
          company: CompanyContext(
            localId: null,
            remoteId: fixture['companyId'] as String,
            displayName: 'Teste',
            legalName: 'Teste',
            documentNumber: null,
          ),
        ),
      );
      final product = await db.insert(TableNames.produtos, {
        'uuid': 'p',
        'nome': 'Produto',
        'tipo_produto': 'unidade',
        'unidade_medida': 'un',
        'custo_centavos': 400,
        'preco_venda_centavos': 10000,
        'estoque_mil': 5000,
        'ativo': 1,
        'criado_em': iso,
        'atualizado_em': iso,
      });
      final checkout = await SqliteSaleRepository(app, context)
          .completeCreditSale(
            input: CheckoutInput(
              items: [
                buildSimpleCartItem(
                  productId: product,
                  productName: 'Produto',
                  quantityMil: 1000,
                  availableStockMil: 5000,
                  unitPriceCents: 10000,
                ),
              ],
              saleType: SaleType.fiado,
              paymentMethod: PaymentMethod.fiado,
              clientId: customer,
              dueDate: DateTime(2027, 1, 8),
            ),
          );
      final debt = checkout.fiadoId!;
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

      final queue = SqliteOperationalSyncQueueRepository(app);
      final saleEvent = (await queue.listPending(
        limit: 50,
        retryOnly: false,
      )).singleWhere((e) => e.event.entity == 'sale').event;
      final legacy = fixture['legacy'] == true;
      final saleBody = saleEvent.toJson();
      if (legacy) {
        (saleBody['payload'] as Map).remove('fiadoNote');
        final oldPayload = Map.of(saleEvent.payload)..remove('fiadoNote');
        await db.update(
          TableNames.operationalSyncEvents,
          {'payload_json': jsonEncode(oldPayload)},
          where: 'event_id=?',
          whereArgs: [saleEvent.eventId],
        );
      }
      final saleResult = await call(
        'POST',
        '/api/sync/push',
        fixture['token'] as String,
        fixture['client'] as String,
        {
          'protocolVersion': 2,
          'events': [saleBody],
        },
      );
      expect(
        saleResult['accepted'],
        hasLength(1),
        reason: saleResult.toString(),
      );
      final snapshot = AppSnapshotResponse.fromJson(
        await call(
          'GET',
          '/api/app/snapshot?features=customers',
          fixture['secondToken'] as String,
          fixture['secondClient'] as String,
        ),
      );
      await SqliteClientRepository(secondApp).upsertFromRemote(
        RemoteCustomerRecord.fromJson(
          snapshot.features['customers']!.items.single,
        ),
      );
      final applierB = SqliteOperationalSyncProjectionApplier(
        appDatabase: secondApp,
        companyRemoteId: fixture['companyId'] as String,
      );
      final earlyPull = OperationalSyncPullResponse.fromJson(
        await call(
          'GET',
          '/api/sync/pull?sinceVersion=0&features=pdv',
          fixture['secondToken'] as String,
          fixture['secondClient'] as String,
        ),
      );
      var opening = earlyPull.changes.singleWhere((e) => e.entity == 'sale');
      if (legacy) {
        expect(await applierB.applyOrDeferFiado(opening), isFalse);
        expect(await secondDb.query(TableNames.fiado), isEmpty);
        await db.execute('DROP TABLE fiado_origin_review');
        await db.transaction((txn) => AppMigrations.runUpgrade(txn, 40, 41));
        final evidence = (await queue.listPending(
          limit: 50,
          retryOnly: false,
        )).singleWhere((e) => e.event.entity == 'fiadoNoteRecovery').event;
        final body = {
          'protocolVersion': 2,
          'events': [evidence.toJson()],
        };
        final unproven = await call(
          'POST',
          '/api/sync/push',
          fixture['secondToken'] as String,
          fixture['secondClient'] as String,
          body,
        );
        expect(
          unproven['conflicts'],
          hasLength(1),
          reason: unproven.toString(),
        );
        final verified = await call(
          'POST',
          '/api/sync/push',
          fixture['token'] as String,
          fixture['client'] as String,
          body,
        );
        expect(verified['accepted'], hasLength(1), reason: verified.toString());
        final again = await call(
          'POST',
          '/api/sync/push',
          fixture['token'] as String,
          fixture['client'] as String,
          body,
        );
        expect(again['duplicates'], hasLength(1));
        final recoveryPull = OperationalSyncPullResponse.fromJson(
          await call(
            'GET',
            '/api/sync/pull?sinceVersion=${opening.serverVersion}',
            fixture['secondToken'] as String,
            fixture['secondClient'] as String,
          ),
        );
        opening = recoveryPull.changes.singleWhere(
          (e) => e.entity == 'fiadoNoteRecovery' && e.hasProjection,
        );
      }
      await applierB.apply(opening);
      final original = (await db.query(TableNames.fiado)).single;
      final reconstructed = (await secondDb.query(TableNames.fiado)).single;
      for (final key in [
        'uuid',
        'vencimento',
        'criado_em',
        'valor_original_centavos',
        'valor_aberto_centavos',
      ]) {
        expect(reconstructed[key], original[key], reason: key);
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
      final pending = await queue.listPending(limit: 50, retryOnly: false);
      final item = pending.singleWhere(
        (entry) => entry.event.entity == 'fiadoReceipt',
      );
      expect(item.status.name, 'pending');
      await SqliteOperationalSyncProjectionApplier(
        appDatabase: app,
        companyRemoteId: fixture['companyId'] as String,
      ).apply(opening);
      expect((await repository.fetchDetail(debt)).account.openCents, 6000);
      expect(
        (await db.query(
          TableNames.operationalSyncEvents,
          where: 'event_id=?',
          whereArgs: [item.event.eventId],
        )).single['status'],
        'pending',
      );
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
      await applierB.apply(opening);
      expect(await secondDb.query(TableNames.fiadoLancamentos), hasLength(2));
      expect(
        (await secondDb.query(
          TableNames.fiado,
        )).single['valor_aberto_centavos'],
        6000,
      );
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
