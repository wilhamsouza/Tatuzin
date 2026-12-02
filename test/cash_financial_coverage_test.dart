import 'package:tatuzin/app/core/sync/operational_sync_event.dart';
import 'package:tatuzin/app/core/sync/sqlite_operational_sync_queue_repository.dart';
import 'package:tatuzin/modules/clientes/data/central_checkout_credit.dart';
import 'package:tatuzin/modules/clientes/data/sqlite_client_repository.dart';
import 'package:tatuzin/modules/clientes/data/models/remote_customer_record.dart';
import 'dart:convert';
import 'package:tatuzin/app/core/errors/app_exceptions.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:tatuzin/app/core/app_context/app_operational_context.dart';
import 'package:tatuzin/app/core/config/app_environment.dart';
import 'package:tatuzin/app/core/database/app_database.dart';
import 'package:tatuzin/app/core/database/table_names.dart';
import 'package:tatuzin/app/core/session/app_session.dart';
import 'package:tatuzin/app/core/session/app_user.dart';
import 'package:tatuzin/app/core/session/company_context.dart';
import 'package:tatuzin/app/core/session/cached_session_storage.dart';
import 'package:tatuzin/modules/account/domain/company_receipt_settings.dart';
import 'package:tatuzin/modules/caixa/data/cash_database_support.dart';
import 'package:tatuzin/modules/caixa/data/cash_workspace_store.dart';
import 'package:tatuzin/modules/caixa/domain/entities/cash_enums.dart';
import 'package:tatuzin/modules/fiado/data/sqlite_fiado_repository.dart';
import 'package:tatuzin/modules/clientes/data/sqlite_customer_credit_repository.dart';
import 'package:tatuzin/modules/fiado/domain/entities/fiado_payment_input.dart';
import 'package:tatuzin/modules/vendas/data/support/sale_cash_effects_support.dart';
import 'package:tatuzin/modules/vendas/domain/entities/sale_enums.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tatuzin/modules/compras/data/models/remote_purchase_record.dart';
import 'package:tatuzin/modules/compras/data/sqlite_purchase_repository.dart';
import 'package:tatuzin/modules/compras/data/support/purchase_payment_writer.dart';
import 'package:tatuzin/modules/custos/data/sqlite_cost_repository.dart';
import 'package:tatuzin/modules/custos/domain/repositories/cost_repository.dart';
import 'support/sale_inventory_test_support.dart' show createSaleRepository;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;
  late AppDatabase app;
  late Database db;
  late String isolation;
  late int sessionId;
  final now = DateTime(2026, 11, 20, 10);
  final context = AppOperationalContext(
    environment: const AppEnvironment.localDefault(),
    session: AppSession.localDefault(),
  );

  setUp(() async {
    isolation = 'cash-financial-${DateTime.now().microsecondsSinceEpoch}';
    app = AppDatabase.forIsolationKey(isolation);
    db = await app.database;
    sessionId = await CashDatabaseSupport.ensureOpenSession(db, timestamp: now);
  });
  tearDown(() async {
    await app.close();
    await AppDatabase.deleteDatabaseForIsolationKeyForTesting(isolation);
  });

  Future<Map<String, Object?>> balance() async => (await db.query(
    TableNames.caixaSessoes,
    where: 'id = ?',
    whereArgs: [sessionId],
  )).single;

  test(
    'checkout reserva haver local até o snapshot comprovar a identidade',
    () async {
      final customers = SqliteClientRepository(app);
      Future<void> snapshot(
        int cents,
        int revision,
        List<String> applied,
      ) async {
        await customers.upsertFromRemote(
          RemoteCustomerRecord(
            remoteId: 'cliente-central',
            localUuid: 'cliente-central',
            name: 'Cliente',
            phone: null,
            address: null,
            notes: null,
            isActive: true,
            createdAt: now,
            updatedAt: now,
            deletedAt: null,
            centralCreditCents: cents,
            centralCreditRevision: revision,
            centralCreditAppliedSales: applied,
          ),
        );
      }

      await snapshot(10000, 1, []);
      final customer =
          (await db.query(TableNames.clientes)).single['id'] as int;
      expect(await CentralCheckoutCredit.available(db, customer), 10000);
      await db.transaction((txn) async {
        await txn.insert(TableNames.vendas, {
          'uuid': 'venda-haver',
          'cliente_id': customer,
          'tipo_venda': 'vista',
          'forma_pagamento': 'pix',
          'status': 'ativa',
          'valor_total_centavos': 7000,
          'desconto_centavos': 0,
          'acrescimo_centavos': 0,
          'valor_final_centavos': 7000,
          'haver_utilizado_centavos': 7000,
          'numero_cupom': 'HAVER-1',
          'data_venda': now.toIso8601String(),
        });
        expect(
          await SqliteOperationalSyncQueueRepository.enqueueInTransaction(
            txn,
            event: OperationalSyncEvent(
              eventId: 'venda-haver',
              feature: 'pdv',
              entity: 'sale',
              operation: 'create',
              entityLocalId: 'venda-haver',
              occurredAt: now,
              payload: {
                'creditLedger': {'version': 1},
              },
            ),
          ),
          true,
        );
      });
      expect(await CentralCheckoutCredit.available(db, customer), 3000);
      await app.close();
      final reopened = await app.database;
      await snapshot(3000, 2, ['venda-haver']);
      // An acknowledgement can be lost while the server snapshot already contains the debit.
      expect(await CentralCheckoutCredit.available(reopened, customer), 3000);
      await snapshot(10000, 1, []);
      expect(await CentralCheckoutCredit.available(reopened, customer), 3000);
      expect(
        (await reopened.query(TableNames.clientes)).single['credit_balance'],
        0,
      );
    },
  );

  test(
    'despesa V3 e evento sobrevivem juntos à reabertura do SQLite',
    () async {
      final uuid = (await balance())['uuid'] as String;
      await CashWorkspaceStore.write(db, 'cash.owner:$uuid', {
        'version': 3,
        'employeeId': 'owner',
        'joined': true,
      });
      await CashWorkspaceStore.write(db, 'cash.employee.context', {
        'version': 3,
        'employeeId': 'owner',
      });
      await db.transaction(
        (txn) => CashDatabaseSupport.insertMovement(
          txn,
          sessionId: sessionId,
          type: CashMovementType.sangria,
          timestamp: now,
          amountCents: -700,
          referenceType: 'custo',
          referenceId: 1,
          paymentMethod: PaymentMethod.pix,
          expenseOrigin: {'version': 1, 'kind': 'cost', 'costUuid': 'cost-1'},
        ),
      );
      await app.close();
      final reopened = await app.database;
      final event = (await reopened.query(
        TableNames.operationalSyncEvents,
        where: "entity='cashExpensePayment'",
      )).single;
      final movement = (await reopened.query(
        TableNames.caixaMovimentos,
      )).single;
      expect(event['event_id'], movement['uuid']);
      expect(event['status'], 'pending');
      expect(
        jsonDecode(
          event['payload_json'] as String,
        )['expenseOrigin']['costUuid'],
        'cost-1',
      );
    },
  );

  test(
    'snapshot da compra confirma por identidade e preserva pagamento contestado',
    () async {
      final uuid = (await balance())['uuid'] as String;
      await CashWorkspaceStore.write(db, 'cash.owner:$uuid', {
        'version': 3,
        'employeeId': 'owner',
        'joined': true,
      });
      await CashWorkspaceStore.write(db, 'cash.employee.context', {
        'version': 3,
        'employeeId': 'owner',
      });
      final iso = now.toIso8601String();
      final supplier = await db.insert(TableNames.fornecedores, {
        'uuid': 'central-supplier',
        'nome': 'Fornecedor',
        'criado_em': iso,
        'atualizado_em': iso,
      });
      final purchase = await db.insert(TableNames.compras, {
        'uuid': 'central-purchase',
        'fornecedor_id': supplier,
        'data_compra': iso,
        'status': 'recebida',
        'subtotal_centavos': 1000,
        'valor_final_centavos': 1000,
        'valor_pendente_centavos': 1000,
        'criado_em': iso,
        'atualizado_em': iso,
      });
      await db.transaction(
        (txn) => PurchasePaymentWriter.insertPayment(
          txn,
          purchaseId: purchase,
          currentLocalUserId: null,
          supplierName: 'Fornecedor',
          amountCents: 700,
          paymentMethod: PaymentMethod.pix,
          registeredAt: now,
          notes: null,
        ),
      );
      final repository = SqlitePurchaseRepository(app, context);
      RemotePurchaseRecord snapshot(
        int paid,
        List<Map<String, dynamic>> payments,
      ) => RemotePurchaseRecord.fromJson({
        'id': 'remote-purchase',
        'localUuid': 'central-purchase',
        'supplierId': 'remote-supplier',
        'purchasedAt': iso,
        'status': 'recebida',
        'subtotalCents': 1000,
        'finalAmountCents': 1000,
        'paidAmountCents': paid,
        'pendingAmountCents': 1000 - paid,
        'createdAt': iso,
        'updatedAt': iso,
        'payments': payments,
      });

      Future<Object?> paid() async =>
          (await db.query(TableNames.compras)).single['valor_pago_centavos'];
      await repository.reconcileRemoteSnapshot(snapshot(0, []));
      expect(await paid(), 700);

      await db.update(TableNames.operationalSyncEvents, {
        'status': 'conflict',
      }, where: "entity='cashExpensePayment'");
      await repository.reconcileRemoteSnapshot(snapshot(0, []));
      expect(await paid(), 0);
      expect(await db.query(TableNames.compraPagamentos), hasLength(1));

      final accepted = snapshot(600, [
        {
          'id': 'remote-payment',
          'localUuid': 'remote-payment-source',
          'amountCents': 600,
          'paymentMethod': 'pix',
          'paidAt': iso,
        },
      ]);
      await repository.reconcileRemoteSnapshot(accepted);
      await repository.reconcileRemoteSnapshot(accepted);
      expect(await paid(), 600);
      expect(await db.query(TableNames.compraPagamentos), hasLength(2));
    },
  );

  test(
    'estornos concorrentes de haver preservam o original e compensam uma vez',
    () async {
      final customer = await db.insert(TableNames.clientes, {
        'uuid': 'cliente-haver',
        'nome': 'Cliente',
        'criado_em': now.toIso8601String(),
        'atualizado_em': now.toIso8601String(),
      });
      final credit = SqliteCustomerCreditRepository(app);
      final original = await credit.addManualCredit(
        customerId: customer,
        amountCents: 3000,
      );
      Future<bool> reverse() async {
        try {
          await credit.reverseCreditTransaction(
            transactionId: original.id,
            description: 'Conferido',
          );
          return true;
        } on ValidationException catch (error) {
          expect(error.message, contains('ja foi estornado'));
          return false;
        }
      }

      final results = await Future.wait([reverse(), reverse()]);
      expect(results.where((applied) => applied), hasLength(1));
      expect(await reverse(), false);
      final history = await credit.getCustomerCreditTransactions(customer);
      expect(history, hasLength(2));
      expect(
        history.singleWhere((entry) => entry.id == original.id).isReversed,
        true,
      );
      final reversal = history.singleWhere(
        (entry) => entry.reversedTransactionId == original.id,
      );
      expect(reversal.amountCents, -3000);
      expect(reversal.description, 'Conferido');
      expect(await credit.getCustomerCreditBalance(customer), 0);
    },
  );

  test(
    'ledger com dinheiro, Pix e cartão conserva centavos e estornos por meio',
    () async {
      for (final tender in {
        PaymentMethod.cash: 101,
        PaymentMethod.pix: 202,
        PaymentMethod.card: 303,
      }.entries) {
        await SaleCashEffectsSupport.registerCashSaleReceipt(
          db,
          timestamp: now,
          userId: null,
          saleId: 7,
          amountCents: tender.value,
          receiptNumber: 'MISTO',
          paymentMethod: tender.key,
        );
      }
      expect((await balance())['saldo_esperado_centavos'], 101);
      await SaleCashEffectsSupport.registerSaleCancellation(
        db,
        timestamp: now,
        userId: null,
        saleId: 7,
        amountCents: 202,
        receiptNumber: 'MISTO',
        reason: 'Estorno Pix',
        paymentMethod: PaymentMethod.pix,
      );
      await SaleCashEffectsSupport.registerSaleReturnRefund(
        db,
        timestamp: now,
        userId: null,
        saleId: 7,
        amountCents: 1,
        receiptNumber: 'MISTO',
        reason: 'Devolução parcial',
        paymentMethod: PaymentMethod.cash,
      );
      expect((await balance())['saldo_esperado_centavos'], 100);
      await CashSessionMathSupport.rebuildSessionTotals(
        db,
        sessionId: sessionId,
      );
      expect((await balance())['saldo_esperado_centavos'], 100);
    },
  );

  test(
    'recebimentos parciais de fiado por três meios e cancelamento não retiram Pix do numerário',
    () async {
      final iso = now.toIso8601String();
      final customer = await db.insert(TableNames.clientes, {
        'uuid': 'cash-customer',
        'nome': 'Cliente de teste',
        'saldo_devedor_centavos': 1001,
        'criado_em': iso,
        'atualizado_em': iso,
      });
      final sale = await db.insert(TableNames.vendas, {
        'uuid': 'cash-credit-sale',
        'cliente_id': customer,
        'tipo_venda': 'fiado',
        'forma_pagamento': 'fiado',
        'status': 'ativa',
        'valor_total_centavos': 1001,
        'desconto_centavos': 0,
        'acrescimo_centavos': 0,
        'valor_final_centavos': 1001,
        'numero_cupom': 'FIADO-CENTS',
        'data_venda': iso,
      });
      final fiado = await db.insert(TableNames.fiado, {
        'uuid': 'cash-credit-note',
        'venda_id': sale,
        'cliente_id': customer,
        'valor_original_centavos': 1001,
        'valor_aberto_centavos': 1001,
        'vencimento': iso,
        'status': 'pendente',
        'criado_em': iso,
        'atualizado_em': iso,
      });
      final sessionUuid = (await balance())['uuid'] as String;
      await CashWorkspaceStore.write(db, 'cash.employee.context', {
        'version': 3,
        'employeeId': 'employee-1',
        'clientInstanceId': 'device-1',
      });
      await CashWorkspaceStore.write(db, 'cash.owner:$sessionUuid', {
        'version': 3,
        'employeeId': 'employee-1',
        'joined': true,
        'joinedClientInstanceId': 'device-1',
      });
      final repository = SqliteFiadoRepository(app, context);
      for (final invalidAmount in [0, -1]) {
        await expectLater(
          repository.registerPayment(
            FiadoPaymentInput(
              fiadoId: fiado,
              amountCents: invalidAmount,
              paymentMethod: PaymentMethod.cash,
            ),
          ),
          throwsA(isA<Exception>()),
        );
      }
      expect((await repository.fetchDetail(fiado)).account.openCents, 1001);
      expect((await balance())['total_recebimentos_fiado_centavos'], 0);
      expect(
        await db.query(
          TableNames.operationalSyncEvents,
          where: 'entity = ?',
          whereArgs: ['fiadoReceipt'],
        ),
        isEmpty,
      );
      for (final tender in {
        PaymentMethod.cash: 101,
        PaymentMethod.pix: 203,
        PaymentMethod.card: 307,
      }.entries) {
        await repository.registerPayment(
          FiadoPaymentInput(
            fiadoId: fiado,
            amountCents: tender.value,
            paymentMethod: tender.key,
          ),
        );
      }
      final detail = await repository.fetchDetail(fiado);
      expect(detail.account.openCents, 390);
      expect((await balance())['saldo_esperado_centavos'], 101);
      expect((await balance())['total_recebimentos_fiado_centavos'], 611);
      final events = await db.query(
        TableNames.operationalSyncEvents,
        where: 'entity = ?',
        whereArgs: ['fiadoReceipt'],
      );
      expect(events, hasLength(3));
      final payloads = events
          .map(
            (e) =>
                jsonDecode(e['payload_json'] as String) as Map<String, dynamic>,
          )
          .toList();
      expect(payloads.map((p) => p['paymentMethod']).toSet(), {
        'dinheiro',
        'pix',
        'cartao',
      });
      expect(payloads.map((p) => p['amountCents']).toSet(), {101, 203, 307});
      for (final event in events) {
        final payload =
            jsonDecode(event['payload_json'] as String) as Map<String, dynamic>;
        expect(event['event_id'], payload['paymentUuid']);
        expect(payload['cashWorkspaceVersion'], 3);
        expect(payload['cashEmployeeId'], 'employee-1');
        expect(payload['cashSessionUuid'], sessionUuid);
        expect(payload['saleUuid'], 'cash-credit-sale');
        expect(payload['cashMovementUuid'], isNotEmpty);
      }

      final sales = createSaleRepository(db);
      Future<bool> cancel() async {
        try {
          await sales.cancelSale(
            saleId: sale,
            reason: 'Cancelamento com três meios',
          );
          return true;
        } on ValidationException catch (error) {
          expect(error.message, contains('ja foi cancelada'));
          return false;
        }
      }

      final attempts = await Future.wait([cancel(), cancel()]);
      expect(attempts.where((applied) => applied), hasLength(1));
      expect(await cancel(), false);
      final history = await db.query(
        TableNames.fiadoLancamentos,
        where: 'fiado_id=?',
        whereArgs: [fiado],
      );
      expect(
        history.where((e) => e['tipo_lancamento'] == 'pagamento'),
        hasLength(3),
      );
      expect(
        history.where((e) => e['tipo_lancamento'] == 'cancelamento'),
        hasLength(1),
      );
      final after = await balance();
      expect(after['saldo_esperado_centavos'], 0);
      expect(after['total_recebimentos_fiado_centavos'], 0);
      expect(after['total_recebimentos_fiado_pix_centavos'], 0);
      expect(after['total_recebimentos_fiado_cartao_centavos'], 0);
      await CashSessionMathSupport.rebuildSessionTotals(
        db,
        sessionId: sessionId,
      );
      expect((await balance())['saldo_esperado_centavos'], 0);
      expect(
        (await db.query(
          TableNames.clientes,
          where: 'id = ?',
          whereArgs: [customer],
        )).single['saldo_devedor_centavos'],
        0,
      );
    },
  );

  test(
    'compras e custos multimeio só retiram dinheiro físico nos pagamentos em dinheiro',
    () async {
      final iso = now.toIso8601String();
      final supplier = await db.insert(TableNames.fornecedores, {
        'uuid': 'cash-supplier',
        'nome': 'Fornecedor teste',
        'criado_em': iso,
        'atualizado_em': iso,
      });
      final purchase = await db.insert(TableNames.compras, {
        'uuid': 'cash-purchase',
        'fornecedor_id': supplier,
        'data_compra': iso,
        'status': 'recebida',
        'subtotal_centavos': 606,
        'valor_final_centavos': 606,
        'valor_pendente_centavos': 606,
        'criado_em': iso,
        'atualizado_em': iso,
      });
      for (final tender in {
        PaymentMethod.cash: 101,
        PaymentMethod.pix: 202,
        PaymentMethod.card: 303,
      }.entries) {
        await db.transaction(
          (txn) => PurchasePaymentWriter.insertPayment(
            txn,
            purchaseId: purchase,
            currentLocalUserId: null,
            supplierName: 'Fornecedor teste',
            amountCents: tender.value,
            paymentMethod: tender.key,
            registeredAt: now,
            notes: null,
          ),
        );
      }
      expect((await balance())['saldo_esperado_centavos'], -101);
      final authorized = AppOperationalContext(
        environment: const AppEnvironment.localDefault(),
        session: AppSession.localDefault().copyWith(
          scope: SessionScope.authenticatedRemote,
          user: const AppUser(
            localId: null,
            remoteId: 'cash-owner',
            displayName: 'Dono teste',
            email: 'owner@test.invalid',
            roleLabel: 'Dono',
            kind: AppUserKind.remoteAuthenticated,
          ),
          company: const CompanyContext(
            localId: null,
            remoteId: 'cash-company',
            displayName: 'Empresa teste',
            legalName: 'Empresa teste',
            documentNumber: null,
          ),
          clientInstanceId: 'cash-test-device',
          membership: const AppMembershipContext(
            role: 'OWNER',
            permissions: {'cash.open', 'cash.close'},
          ),
        ),
      );
      final costs = SqliteCostRepository(app, authorized);
      for (final tender in {
        PaymentMethod.cash: 107,
        PaymentMethod.pix: 207,
        PaymentMethod.card: 307,
      }.entries) {
        final cost = await db.insert(TableNames.custos, {
          'uuid': 'cash-cost-${tender.key.name}',
          'descricao': 'Custo de teste',
          'tipo_custo': 'fixed',
          'valor_centavos': tender.value,
          'data_referencia': iso,
          'status': 'pending',
          'criado_em': iso,
          'atualizado_em': iso,
        });
        await costs.markCostPaid(
          MarkCostPaidInput(
            costId: cost,
            paidAt: now,
            paymentMethod: tender.key,
            registerInCash: true,
          ),
        );
      }
      expect((await balance())['saldo_esperado_centavos'], -208);
      expect((await balance())['total_sangrias_centavos'], 208);
      await CashSessionMathSupport.rebuildSessionTotals(
        db,
        sessionId: sessionId,
      );
      expect((await balance())['saldo_esperado_centavos'], -208);
      expect(await db.query(TableNames.caixaMovimentos), hasLength(6));
      final events = await db.query(
        TableNames.operationalSyncEvents,
        where: 'entity = ?',
        whereArgs: ['cashMovement'],
      );
      expect(events, hasLength(6));
      final payloads = events
          .map(
            (e) =>
                jsonDecode(e['payload_json'] as String) as Map<String, dynamic>,
          )
          .toList();
      expect(
        payloads.where((p) => p['referenceType'] == 'compra'),
        hasLength(3),
      );
      expect(
        payloads.where((p) => p['referenceType'] == 'custo'),
        hasLength(3),
      );
    },
  );

  test('movimento e evento operacional são revertidos juntos', () async {
    await expectLater(
      db.transaction((txn) async {
        await CashDatabaseSupport.insertMovement(
          txn,
          sessionId: sessionId,
          type: CashMovementType.fiadoReceipt,
          amountCents: 101,
          timestamp: now,
          referenceType: 'fiado',
          referenceId: 1,
          paymentMethod: PaymentMethod.cash,
        );
        throw StateError('reversão de teste');
      }),
      throwsStateError,
    );
    expect(await db.query(TableNames.caixaMovimentos), isEmpty);
    expect(
      await db.query(
        TableNames.operationalSyncEvents,
        where: 'entity = ?',
        whereArgs: ['cashMovement'],
      ),
      isEmpty,
    );
  });

  test(
    'política é isolada e login antigo não rebaixa revisão persistida',
    () async {
      app.configureCashPolicy(
        const CompanyContext.localDefault().copyWith(
          cashBlindClosureEnabled: true,
          cashPolicyRevision: 4,
        ),
      );
      await app.database;
      expect(
        (await CashWorkspaceStore.read(
          db,
          'cash.policy',
        ))['cashBlindClosureEnabled'],
        true,
      );
      app.configureCashPolicy(const CompanyContext.localDefault());
      await app.database;
      expect(
        (await CashWorkspaceStore.read(
          db,
          'cash.policy',
        ))['cashPolicyRevision'],
        4,
      );
      final otherKey = '$isolation-other';
      final other = AppDatabase.forIsolationKey(otherKey);
      addTearDown(() async {
        await other.close();
        await AppDatabase.deleteDatabaseForIsolationKeyForTesting(otherKey);
      });
      expect(
        await CashWorkspaceStore.read(await other.database, 'cash.policy'),
        isEmpty,
      );
    },
  );

  test(
    'configuração da empresa aceita API antiga e conserva política conhecida',
    () {
      final old = CompanyReceiptSettingsSnapshot.fromJson({
        'company': {'id': 'tenant', 'name': 'Loja'},
      });
      final known = const CompanyContext.localDefault().copyWith(
        cashBlindClosureEnabled: true,
        cashPolicyRevision: 2,
      );
      expect(old.mergeInto(known).cashBlindClosureEnabled, true);
      final current = CompanyReceiptSettingsSnapshot.fromJson({
        'company': {
          'id': 'tenant',
          'name': 'Loja',
          'cashBlindClosureEnabled': false,
          'cashPolicyRevision': 3,
        },
      }).mergeInto(known);
      expect(current.cashBlindClosureEnabled, false);
      expect(current.cashPolicyRevision, 3);
    },
  );

  test(
    'cache da sessão preserva política durante reinício offline e limpa ao sair',
    () async {
      SharedPreferences.setMockInitialValues({});
      final storage = SharedPreferencesCachedSessionStorage();
      final session = AppSession.localDefault();
      // Use a real remote identity in the existing cache contract.
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('session.cached.user_id', 'u');
      await prefs.setString('session.cached.company_id', 'c');
      await prefs.setString('session.cached.client_instance_id', 'd');
      await prefs.setBool('session.cached.company.cash_blind_closure', true);
      await prefs.setInt('session.cached.company.cash_policy_revision', 6);
      final restored = await storage.readSession();
      expect(restored?.company.cashBlindClosureEnabled, true);
      expect(restored?.company.cashPolicyRevision, 6);
      await storage.clear();
      expect(await storage.readSession(), isNull);
      expect(session.company.cashBlindClosureEnabled, false);
    },
  );
}
