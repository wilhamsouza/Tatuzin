import '../../../app/core/utils/business_time.dart';

import 'package:sqflite/sqflite.dart';

import '../../clientes/data/central_checkout_credit.dart';
import '../../../app/core/app_context/app_operational_context.dart';
import '../../../app/core/database/app_database.dart';
import '../../../app/core/database/table_names.dart';
import '../../../app/core/errors/app_exceptions.dart';
import '../../../app/core/sync/operational_sync_event.dart';
import '../../../app/core/sync/operational_sync_queue_repository.dart';
import '../../../app/core/sync/sqlite_operational_sync_queue_repository.dart';
import '../../../app/core/sync/sqlite_sync_metadata_repository.dart';
import '../../../app/core/sync/sqlite_sync_queue_repository.dart';
import '../../../app/core/sync/sync_error_type.dart';
import '../../../app/core/sync/sync_feature_keys.dart';
import '../../../app/core/sync/sync_queue_operation.dart';
import '../../../app/core/utils/app_logger.dart';
import '../../../app/core/utils/id_generator.dart';
import '../../../app/core/utils/payment_method_note_codec.dart';
import '../../clientes/data/customer_credit_database_support.dart';
import '../../clientes/domain/entities/customer_credit_transaction.dart';
import '../../estoque/data/support/inventory_balance_support.dart';
import '../../estoque/data/support/inventory_movement_writer.dart';
import '../../estoque/domain/entities/inventory_movement.dart';
import '../../estoque/domain/entities/stock_reservation.dart';
import '../../insumos/data/support/supply_inventory_support.dart';
import '../../insumos/data/support/supply_sync_mutation_support.dart';
import '../domain/entities/checkout_input.dart';
import '../domain/entities/completed_sale.dart';
import '../domain/entities/sale_enums.dart';
import '../domain/repositories/sale_repository.dart';
import 'models/sale_cancellation_sync_payload.dart';
import 'models/sale_sync_payload.dart';
import 'support/sale_cancellation_support.dart';
import 'support/sale_cash_effects_support.dart';
import 'support/sale_item_persistence_support.dart';
import 'support/sale_sync_payload_loader.dart';
import 'support/sale_sync_state_support.dart';
import 'support/sale_validation_support.dart';

class SqliteSaleRepository implements SaleRepository {
  SqliteSaleRepository(
    AppDatabase appDatabase,
    AppOperationalContext operationalContext,
  ) : this._internal(
        databaseLoader: () => appDatabase.database,
        operationalContext: operationalContext,
        syncMetadataRepository: SqliteSyncMetadataRepository(appDatabase),
        syncQueueRepository: SqliteSyncQueueRepository(appDatabase),
        operationalSyncQueueRepository: SqliteOperationalSyncQueueRepository(
          appDatabase,
        ),
      );

  SqliteSaleRepository.forDatabase({
    required Future<Database> Function() databaseLoader,
    required AppOperationalContext operationalContext,
    required SqliteSyncMetadataRepository syncMetadataRepository,
    required SqliteSyncQueueRepository syncQueueRepository,
    OperationalSyncQueueRepository? operationalSyncQueueRepository,
  }) : this._internal(
         databaseLoader: databaseLoader,
         operationalContext: operationalContext,
         syncMetadataRepository: syncMetadataRepository,
         syncQueueRepository: syncQueueRepository,
         operationalSyncQueueRepository: operationalSyncQueueRepository,
       );

  SqliteSaleRepository._internal({
    required Future<Database> Function() databaseLoader,
    required AppOperationalContext operationalContext,
    required SqliteSyncMetadataRepository syncMetadataRepository,
    required SqliteSyncQueueRepository syncQueueRepository,
    required OperationalSyncQueueRepository? operationalSyncQueueRepository,
  }) : _databaseLoader = databaseLoader,
       _operationalContext = operationalContext,
       _syncMetadataRepository = syncMetadataRepository,
       _syncQueueRepository = syncQueueRepository,
       _operationalSyncQueueRepository = operationalSyncQueueRepository {
    _syncStateSupport = SaleSyncStateSupport(
      syncMetadataRepository: _syncMetadataRepository,
      syncQueueRepository: _syncQueueRepository,
      featureKey: featureKey,
      cashEventFeatureKey: SyncFeatureKeys.cashEvents,
      cancellationFeatureKey: cancellationFeatureKey,
      financialEventFeatureKey: financialEventFeatureKey,
    );
  }

  static const String featureKey = SyncFeatureKeys.sales;
  static const String cancellationFeatureKey =
      SyncFeatureKeys.saleCancellations;
  static const String financialEventFeatureKey =
      SyncFeatureKeys.financialEvents;

  final Future<Database> Function() _databaseLoader;
  final AppOperationalContext _operationalContext;
  final SqliteSyncMetadataRepository _syncMetadataRepository;
  final SqliteSyncQueueRepository _syncQueueRepository;
  final OperationalSyncQueueRepository? _operationalSyncQueueRepository;
  late final SaleSyncStateSupport _syncStateSupport;

  @override
  Future<CompletedSale> completeCashSale({required CheckoutInput input}) async {
    final database = await _databaseLoader();

    return database.transaction<CompletedSale>((txn) async {
      return completeCashSaleWithinTransaction(txn, input: input);
    });
  }

  @override
  Future<CompletedSale> completeCreditSale({
    required CheckoutInput input,
  }) async {
    final database = await _databaseLoader();

    return database.transaction<CompletedSale>((txn) async {
      return _completeSale(
        txn,
        input: input,
        saleType: SaleType.fiado,
        inventoryMovementType: InventoryMovementType.saleOut,
        inventoryReferenceType: 'sale',
      );
    });
  }

  Future<CompletedSale> completeCashSaleWithinTransaction(
    DatabaseExecutor txn, {
    required CheckoutInput input,
    InventoryMovementType inventoryMovementType = InventoryMovementType.saleOut,
    String inventoryReferenceType = 'sale',
    int? inventoryReferenceId,
    String? inventoryNotes,
  }) {
    return _completeSale(
      txn,
      input: input,
      saleType: SaleType.cash,
      inventoryMovementType: inventoryMovementType,
      inventoryReferenceType: inventoryReferenceType,
      inventoryReferenceId: inventoryReferenceId,
      inventoryNotes: inventoryNotes,
    );
  }

  Future<void> registerCashEventForSyncWithinTransaction(
    DatabaseExecutor txn, {
    required int movementId,
    required String movementUuid,
    required DateTime createdAt,
  }) {
    return _registerCashMovementForSync(
      txn,
      movementId: movementId,
      movementUuid: movementUuid,
      createdAt: createdAt,
    );
  }

  @override
  Future<void> cancelSale({required int saleId, required String reason}) async {
    final database = await _databaseLoader();

    await database.transaction((txn) async {
      final saleRows = await txn.rawQuery(
        '''
        SELECT
          v.*,
          f.id AS fiado_id,
          f.valor_original_centavos AS fiado_valor_original_centavos,
          f.valor_aberto_centavos AS fiado_valor_aberto_centavos,
          f.status AS fiado_status
        FROM ${TableNames.vendas} v
        LEFT JOIN ${TableNames.fiado} f ON f.venda_id = v.id
        WHERE v.id = ?
        LIMIT 1
      ''',
        [saleId],
      );

      if (saleRows.isEmpty) {
        throw const ValidationException(
          'Venda nao encontrada para cancelamento.',
        );
      }

      final saleRow = saleRows.first;
      if ((saleRow['status'] as String) == SaleStatus.cancelled.dbValue) {
        throw const ValidationException('Esta venda ja foi cancelada.');
      }

      await _requireLocalCancellationContract(txn, saleRow['uuid'] as String);
      final soldItems = await txn.query(
        TableNames.itensVenda,
        where: 'venda_id = ?',
        whereArgs: [saleId],
      );

      final now = DateTime.now();
      final nowIso = now.toUtc().toIso8601String();
      final affectedSupplyIds =
          await SupplyInventorySupport.reverseSaleConsumption(
            txn,
            saleUuid: saleRow['uuid'] as String,
            saleRemoteId: null,
            occurredAt: now,
          );
      await SupplySyncMutationSupport.markSuppliesForSync(
        txn,
        supplyIds: affectedSupplyIds,
        changedAt: now,
        syncMetadataRepository: _syncMetadataRepository,
        syncQueueRepository: _syncQueueRepository,
      );

      final stockChanges = <InventoryBalanceMutation>[];
      for (final itemRow in soldItems) {
        final productId = itemRow['produto_id'] as int;
        final variantId = itemRow['produto_variante_id'] as int?;
        final quantityMil = itemRow['quantidade_mil'] as int;
        final itemLabel = _buildSoldItemLabel(itemRow);
        final change = await InventoryBalanceSupport.applyStockDelta(
          txn,
          productId: productId,
          productVariantId: variantId,
          quantityDeltaMil: quantityMil,
          allowNegativeStock: false,
          productNotFoundMessage:
              'Produto da venda cancelada nao foi encontrado: $itemLabel.',
          variantNotFoundMessage:
              'Variante da venda cancelada nao foi encontrada: $itemLabel.',
          insufficientProductStockMessage:
              'Nao foi possivel recompor o estoque de $itemLabel.',
          insufficientVariantStockMessage:
              'Nao foi possivel recompor o estoque de $itemLabel.',
          changedAt: now,
        );
        stockChanges.add(change);
      }

      await InventoryMovementWriter.writeSaleCancelIn(
        txn,
        changes: stockChanges,
        referenceId: saleId,
        notes: SaleValidationSupport.cleanNullable(reason),
        createdAt: now,
      );

      final saleType = SaleTypeX.fromDb(saleRow['tipo_venda'] as String);
      final paymentMethod = PaymentMethodX.fromDb(
        saleRow['forma_pagamento'] as String,
      );
      final finalCents = saleRow['valor_final_centavos'] as int;
      final creditUsedCents = saleRow['haver_utilizado_centavos'] as int? ?? 0;
      final creditGeneratedCents =
          saleRow['haver_gerado_centavos'] as int? ?? 0;
      final immediateReceivedCents =
          saleRow['valor_recebido_imediato_centavos'] as int? ?? finalCents;
      final receiptNumber = saleRow['numero_cupom'] as String;
      final clientId = saleRow['cliente_id'] as int?;

      if (saleType == SaleType.cash) {
        if (immediateReceivedCents > 0) {
          final cashMovement =
              await SaleCashEffectsSupport.registerSaleCancellation(
                txn,
                timestamp: now,
                userId: _operationalContext.currentLocalUserId,
                saleId: saleId,
                amountCents: immediateReceivedCents,
                receiptNumber: receiptNumber,
                reason: reason,
                paymentMethod: paymentMethod,
              );
          await _registerCashMovementForSync(
            txn,
            movementId: cashMovement.id,
            movementUuid: cashMovement.uuid,
            createdAt: now,
          );
        }
        if (clientId != null && creditUsedCents > 0) {
          await _reverseOrCompensateCreditUsage(
            txn,
            saleId: saleId,
            customerId: clientId,
            fallbackAmountCents: creditUsedCents,
            description:
                'Estorno do haver usado na venda $receiptNumber cancelada.',
          );
        }
        if (clientId != null && creditGeneratedCents > 0) {
          await _reverseCreditGeneration(
            txn,
            saleId: saleId,
            description:
                'Reversao do haver gerado na venda $receiptNumber cancelada.',
          );
        }
      } else {
        final fiadoId = saleRow['fiado_id'] as int?;
        final fiadoOriginalCents =
            saleRow['fiado_valor_original_centavos'] as int? ?? 0;
        final fiadoOpenCents =
            saleRow['fiado_valor_aberto_centavos'] as int? ?? 0;
        final totalPaidCents = fiadoOriginalCents - fiadoOpenCents;
        int? cashMovementId;

        if (totalPaidCents > 0) {
          final receipts = await txn.rawQuery(
            'SELECT l.valor_centavos, l.observacao, m.descricao AS movement_description '
            'FROM ${TableNames.fiadoLancamentos} l '
            'LEFT JOIN ${TableNames.caixaMovimentos} m ON m.id = l.caixa_movimento_id '
            "WHERE l.fiado_id = ? AND l.tipo_lancamento = 'pagamento'",
            [fiadoId],
          );
          final byMethod = <PaymentMethod, int>{};
          for (final receipt in receipts) {
            final method =
                PaymentMethodNoteCodec.parse(
                  receipt['observacao'] as String?,
                ) ??
                PaymentMethodNoteCodec.parse(
                  receipt['movement_description'] as String?,
                );
            if (method == null || !method.isImmediateReceipt) {
              throw const ValidationException(
                'Um recebimento antigo não informa a forma de pagamento. Confira os recebimentos antes de estornar esta venda.',
              );
            }
            byMethod.update(
              method,
              (value) => value + (receipt['valor_centavos'] as int),
              ifAbsent: () => receipt['valor_centavos'] as int,
            );
          }
          if (byMethod.values.fold<int>(0, (sum, value) => sum + value) !=
              totalPaidCents) {
            throw const ValidationException(
              'Os recebimentos desta venda precisam de conferência antes do estorno.',
            );
          }
          for (final receipt in byMethod.entries) {
            final cashMovement =
                await SaleCashEffectsSupport.registerFiadoReceiptRefund(
                  txn,
                  timestamp: now,
                  userId: _operationalContext.currentLocalUserId,
                  fiadoId: fiadoId,
                  amountCents: receipt.value,
                  receiptNumber: receiptNumber,
                  reason: reason,
                  paymentMethod: receipt.key,
                );
            cashMovementId ??= cashMovement.id;
            await _registerCashMovementForSync(
              txn,
              movementId: cashMovement.id,
              movementUuid: cashMovement.uuid,
              createdAt: now,
            );
          }
        }

        if (fiadoId != null) {
          await txn.update(
            TableNames.fiado,
            {
              'valor_aberto_centavos': 0,
              'status': 'cancelado',
              'atualizado_em': nowIso,
              'quitado_em': null,
            },
            where: 'id = ?',
            whereArgs: [fiadoId],
          );

          if (clientId != null) {
            await _updateClientDebt(
              txn,
              clientId: clientId,
              deltaCents: -fiadoOpenCents,
              updatedAtIso: nowIso,
            );
          }

          await txn.insert(TableNames.fiadoLancamentos, {
            'uuid': IdGenerator.next(),
            'fiado_id': fiadoId,
            'cliente_id': clientId,
            'tipo_lancamento': 'cancelamento',
            'valor_centavos': -fiadoOpenCents,
            'data_lancamento': nowIso,
            'observacao': SaleCancellationSupport.buildCancellationMessage(
              receiptNumber: receiptNumber,
              reason: reason,
            ),
            'caixa_movimento_id': cashMovementId,
          });
        }
      }

      await SaleCancellationSupport.persistSaleCancellation(
        txn,
        saleId: saleId,
        nowIso: nowIso,
        existingNotes: saleRow['observacao'] as String?,
        reason: reason,
      );

      final saleSync = await _syncMetadataRepository.findByLocalId(
        txn,
        featureKey: featureKey,
        localId: saleId,
      );
      final remoteSaleId = saleSync?.identity.remoteId;
      if (remoteSaleId == null) {
        await _syncMetadataRepository.markPendingUpload(
          txn,
          featureKey: featureKey,
          localId: saleId,
          localUuid: saleRow['uuid'] as String,
          createdAt: BusinessTime.parseInstant(saleRow['data_venda'] as String),
          updatedAt: now,
        );
        await _syncQueueRepository.enqueueMutation(
          txn,
          featureKey: featureKey,
          entityType: 'sale',
          localEntityId: saleId,
          localUuid: saleRow['uuid'] as String,
          remoteId: null,
          operation: SyncQueueOperation.create,
          localUpdatedAt: now,
        );
      }

      await _syncStateSupport.registerCancellationForSync(
        txn,
        saleId: saleId,
        saleUuid: saleRow['uuid'] as String,
        canceledAt: now,
      );
    });
  }

  Future<void> _requireLocalCancellationContract(
    DatabaseExecutor db,
    String saleUuid,
  ) async {
    if (!_operationalContext.hasRemoteSession) return;
    final rows = await db.rawQuery(
      'SELECT 1 FROM ${TableNames.syncRegistros} '
      "WHERE feature_key='sales' AND local_uuid=? AND remote_id IS NOT NULL "
      'UNION ALL SELECT 1 FROM ${TableNames.operationalSyncEvents} e '
      "WHERE e.entity='sale' AND e.entity_local_id=? AND ("
      "json_extract(e.payload_json, '\$.creditLedger.version')=1 OR "
      "EXISTS (SELECT 1 FROM ${TableNames.configuracoes} c WHERE "
      "c.chave='cash.owner:' || json_extract(e.payload_json, '\$.cashSessionUuid') "
      "AND json_extract(c.valor_json, '\$.version')=3))",
      [saleUuid, saleUuid],
    );
    if (rows.isNotEmpty) {
      throw const ValidationException(
        'Conclua o cancelamento no painel do proprietário com a conferência da devolução e do estoque.',
      );
    }
  }

  Future<CompletedSale> _completeSale(
    DatabaseExecutor txn, {
    required CheckoutInput input,
    required SaleType saleType,
    required InventoryMovementType inventoryMovementType,
    required String inventoryReferenceType,
    int? inventoryReferenceId,
    String? inventoryNotes,
  }) async {
    final now = DateTime.now();
    final nowIso = now.toUtc().toIso8601String();
    final totalCents = input.itemsTotalCents;
    final finalCents = input.finalTotalCents;
    final creditUsedCents = input.customerCreditUsedCents;
    final creditGeneratedCents = input.changeLeftAsCreditCents;
    final immediateReceivedCents = input.immediateReceivedCents;
    final saleUuid = IdGenerator.next();

    SaleValidationSupport.validateCompletionInput(
      input: input,
      saleType: saleType,
    );

    if (input.clientId != null) {
      await SaleValidationSupport.ensureClientExists(txn, input.clientId!);
    }
    final usesCentralCredit =
        _operationalContext.currentRemoteCompanyId != null &&
        (creditUsedCents > 0 || creditGeneratedCents > 0);
    if (usesCentralCredit) {
      final available = await CentralCheckoutCredit.available(
        txn,
        input.clientId!,
      );
      if (available == null || available < creditUsedCents) {
        throw const ValidationException(
          'Confira o haver central disponível antes de finalizar a venda.',
        );
      }
    }

    if (input.operationalOrderId != null) {
      await SaleValidationSupport.ensureOperationalOrderCanBeConverted(
        txn,
        orderId: input.operationalOrderId!,
      );
    }
    await SaleValidationSupport.ensureImmediateReceiptHasOpenCashSession(
      txn,
      input: input,
      saleType: saleType,
    );

    final productSnapshots =
        await SaleItemPersistenceSupport.loadProductSnapshots(txn, input.items);
    final receiptNumber = now.microsecondsSinceEpoch.toString();

    final saleId = await txn.insert(TableNames.vendas, {
      'uuid': saleUuid,
      'cliente_id': input.clientId,
      'tipo_venda': saleType.dbValue,
      'forma_pagamento': input.paymentMethod.dbValue,
      'status': SaleStatus.active.dbValue,
      'desconto_centavos': input.discountCents,
      'acrescimo_centavos': input.surchargeCents,
      'valor_total_centavos': totalCents,
      'valor_final_centavos': finalCents,
      'haver_utilizado_centavos': creditUsedCents,
      'haver_gerado_centavos': creditGeneratedCents,
      'valor_recebido_imediato_centavos': immediateReceivedCents,
      'numero_cupom': receiptNumber,
      'data_venda': nowIso,
      'usuario_id': _operationalContext.currentLocalUserId,
      'seller_remote_user_id': _operationalContext.currentRemoteUserId,
      'observacao': SaleValidationSupport.cleanNullable(input.notes),
      'cancelada_em': null,
      'venda_origem_id': null,
    });

    final stockChanges =
        await SaleItemPersistenceSupport.persistItemsAndDecreaseStock(
          txn,
          soldAtIso: nowIso,
          saleId: saleId,
          items: input.items,
          snapshots: productSnapshots,
        );
    await _recordSaleInventoryMovement(
      txn,
      changes: stockChanges,
      movementType: inventoryMovementType,
      referenceType: inventoryReferenceType,
      referenceId: inventoryReferenceId ?? saleId,
      notes: inventoryNotes ?? SaleValidationSupport.cleanNullable(input.notes),
      createdAt: now,
    );
    final supplyConsumption =
        await SupplyInventorySupport.recordSaleConsumption(
          txn,
          saleUuid: saleUuid,
          items: input.items,
          occurredAt: now,
        );
    await SupplySyncMutationSupport.markSuppliesForSync(
      txn,
      supplyIds: supplyConsumption.affectedSupplyIds,
      changedAt: now,
      syncMetadataRepository: _syncMetadataRepository,
      syncQueueRepository: _syncQueueRepository,
    );

    int? fiadoId;
    Map<String, dynamic>? fiadoNote;
    int? paymentMovementId;
    String? paymentMovementUuid;
    int? paymentMovementSessionId;
    String? paymentMovementSessionUuid;
    if (saleType == SaleType.cash) {
      if (creditUsedCents > 0 && !usesCentralCredit) {
        await CustomerCreditDatabaseSupport.applyCreditToSale(
          txn,
          customerId: input.clientId!,
          saleId: saleId,
          amountCents: creditUsedCents,
          description: 'Haver usado na venda $receiptNumber.',
        );
      }

      if (immediateReceivedCents > 0) {
        final cashMovement =
            await SaleCashEffectsSupport.registerCashSaleReceipt(
              txn,
              timestamp: now,
              userId: _operationalContext.currentLocalUserId,
              saleId: saleId,
              amountCents: immediateReceivedCents,
              receiptNumber: receiptNumber,
              paymentMethod: input.paymentMethod,
            );
        await _registerCashMovementForSync(
          txn,
          movementId: cashMovement.id,
          movementUuid: cashMovement.uuid,
          createdAt: now,
          enqueueOperational: false,
        );
        paymentMovementId = cashMovement.id;
        paymentMovementUuid = cashMovement.uuid;
        paymentMovementSessionId = cashMovement.sessionId;
        paymentMovementSessionUuid = cashMovement.sessionUuid;
      }

      if (creditGeneratedCents > 0 && !usesCentralCredit) {
        await CustomerCreditDatabaseSupport.createCreditFromOverpayment(
          txn,
          customerId: input.clientId!,
          amountCents: creditGeneratedCents,
          saleId: saleId,
          description:
              'Troco da venda $receiptNumber mantido como haver do cliente.',
          type: CustomerCreditTransactionType.changeLeftAsCredit,
        );
      }
    } else {
      final fiadoUuid = IdGenerator.next();
      final openingUuid = IdGenerator.next();
      fiadoNote = {
        'version': 1,
        'companyId': _operationalContext.currentRemoteCompanyId,
        'saleUuid': saleUuid,
        'localUuid': fiadoUuid,
        'openingUuid': openingUuid,
        'originalCents': finalCents,
        'dueAt': BusinessTime.dateOnlyOnWire(input.dueDate!),
        'openedAt': nowIso,
      };
      fiadoId = await txn.insert(TableNames.fiado, {
        'uuid': fiadoUuid,
        'venda_id': saleId,
        'cliente_id': input.clientId,
        'valor_original_centavos': finalCents,
        'valor_aberto_centavos': finalCents,
        'vencimento': BusinessTime.dateOnly(input.dueDate!),
        'status': 'pendente',
        'criado_em': nowIso,
        'atualizado_em': nowIso,
        'quitado_em': null,
      });

      await txn.insert(TableNames.fiadoLancamentos, {
        'uuid': openingUuid,
        'fiado_id': fiadoId,
        'cliente_id': input.clientId,
        'tipo_lancamento': 'abertura',
        'valor_centavos': finalCents,
        'data_lancamento': nowIso,
        'observacao': 'Abertura da nota referente a venda $receiptNumber.',
        'caixa_movimento_id': null,
      });

      await _updateClientDebt(
        txn,
        clientId: input.clientId!,
        deltaCents: finalCents,
        updatedAtIso: nowIso,
      );
    }

    await _syncStateSupport.registerSaleForSync(
      txn,
      saleId: saleId,
      saleUuid: saleUuid,
      createdAt: now,
    );

    if (input.operationalOrderId != null) {
      await _linkOperationalOrderToSale(
        txn,
        orderId: input.operationalOrderId!,
        saleId: saleId,
        linkedAtIso: nowIso,
      );
      await _markActiveReservationsConvertedByOrderId(
        txn,
        orderId: input.operationalOrderId!,
        saleId: saleId,
        convertedAtIso: nowIso,
      );
    }

    await _registerOperationalSaleEvents(
      txn,
      saleId: saleId,
      saleUuid: saleUuid,
      receiptNumber: receiptNumber,
      input: input,
      saleType: saleType,
      finalCents: finalCents,
      occurredAt: now,
      fiadoNote: fiadoNote,
      stockChanges: stockChanges,
      paymentMovementId: paymentMovementId,
      paymentMovementUuid: paymentMovementUuid,
      paymentMovementSessionId: paymentMovementSessionId,
      paymentMovementSessionUuid: paymentMovementSessionUuid,
    );
    if (paymentMovementId != null && paymentMovementUuid != null) {
      await _registerOperationalCashMovementEvent(
        txn,
        movementId: paymentMovementId,
        movementUuid: paymentMovementUuid,
        createdAt: now,
      );
    }

    return CompletedSale(
      saleId: saleId,
      receiptNumber: receiptNumber,
      totalCents: finalCents,
      itemsCount: input.items.length,
      soldAt: now,
      saleType: saleType,
      paymentMethod: input.paymentMethod,
      supplyConsumption: supplyConsumption,
      clientId: input.clientId,
      fiadoId: fiadoId,
    );
  }

  Future<void> _registerOperationalSaleEvents(
    DatabaseExecutor txn, {
    required int saleId,
    required String saleUuid,
    required String receiptNumber,
    required CheckoutInput input,
    required SaleType saleType,
    required int finalCents,
    required DateTime occurredAt,
    required Map<String, dynamic>? fiadoNote,
    required Iterable<InventoryBalanceMutation> stockChanges,
    required int? paymentMovementId,
    required String? paymentMovementUuid,
    required int? paymentMovementSessionId,
    required String? paymentMovementSessionUuid,
  }) async {
    final queue = _operationalSyncQueueRepository;
    if (queue == null) {
      return;
    }
    final remoteIdentityByLocalKey =
        <String, _OperationalProductRemoteIdentity>{
          for (final item in input.items)
            _productIdentityKey(
              item.productId,
              item.productVariantId,
            ): _OperationalProductRemoteIdentity(
              productRemoteId: SaleValidationSupport.cleanNullable(
                item.productRemoteId,
              ),
              productVariantRemoteId: SaleValidationSupport.cleanNullable(
                item.productVariantRemoteId,
              ),
            ),
        };

    final customerRows = input.clientId == null
        ? <Map<String, Object?>>[]
        : await txn.rawQuery(
            'SELECT c.*, s.remote_id FROM ${TableNames.clientes} c LEFT JOIN ${TableNames.syncRegistros} s ON s.feature_key = ? AND s.local_id = c.id WHERE c.id = ? LIMIT 1',
            [SyncFeatureKeys.customers, input.clientId],
          );
    final customer = customerRows.isEmpty ? null : customerRows.first;
    await queue.enqueue(
      txn,
      event: OperationalSyncEvent(
        eventId: OperationalSyncEvent.buildEventId(
          entity: 'sale',
          operation: 'create',
          localIdentity: saleUuid,
        ),
        feature: 'pdv',
        entity: 'sale',
        operation: 'create',
        entityLocalId: saleUuid,
        occurredAt: occurredAt,
        payload: <String, dynamic>{
          'localId': saleId,
          'uuid': saleUuid,
          if (paymentMovementSessionUuid != null)
            'cashSessionLocalId': paymentMovementSessionUuid,
          if (paymentMovementSessionUuid != null)
            'cashSessionUuid': paymentMovementSessionUuid,
          if (paymentMovementSessionId != null)
            'cashSessionLocalNumericId': paymentMovementSessionId,
          'receiptNumber': receiptNumber,
          if (fiadoNote != null)
            'fiadoNote': {...fiadoNote, 'customerUuid': customer?['uuid']},
          'saleType': saleType.dbValue,
          'paymentMethod': input.paymentMethod.dbValue,
          'clientId': input.clientId,
          'customerServerId': customer?['remote_id'],
          'customerUuid': customer?['uuid'],
          'operationalOrderId': input.operationalOrderId,
          'subtotalCents': input.itemsTotalCents,
          'itemsTotalCents': input.itemsTotalCents,
          'discountCents': input.discountCents,
          'surchargeCents': input.surchargeCents,
          'totalCents': finalCents,
          'finalCents': finalCents,
          'creditUsedCents': input.customerCreditUsedCents,
          'creditGeneratedCents': input.changeLeftAsCreditCents,
          'immediateReceivedCents': input.immediateReceivedCents,
          if (_operationalContext.currentRemoteCompanyId != null &&
              (input.customerCreditUsedCents > 0 ||
                  input.changeLeftAsCreditCents > 0))
            'creditLedger': {
              'version': 1,
              'generationAuthorized': input.changeLeftAsCreditCents > 0,
              if (paymentMovementUuid != null)
                'paymentUuid': paymentMovementUuid,
            },
          'soldAt': occurredAt.toUtc().toIso8601String(),
          'notes': SaleValidationSupport.cleanNullable(input.notes),
        },
      ),
    );

    final saleItemRows = await txn.query(
      TableNames.itensVenda,
      where: 'venda_id = ?',
      whereArgs: [saleId],
      orderBy: 'id ASC',
    );
    for (final row in saleItemRows) {
      final itemUuid = row['uuid'] as String;
      final productId = row['produto_id'] as int;
      final productVariantId = row['produto_variante_id'] as int?;
      final productIdentity =
          await _resolveOperationalProductRemoteIdentity(
            txn,
            productId: productId,
            productVariantId: productVariantId,
            context: 'saleItem/create:$itemUuid',
          ).then(
            (identity) => identity.withFallback(
              remoteIdentityByLocalKey[_productIdentityKey(
                productId,
                productVariantId,
              )],
            ),
          );
      await queue.enqueue(
        txn,
        event: OperationalSyncEvent(
          eventId: OperationalSyncEvent.buildEventId(
            entity: 'saleItem',
            operation: 'create',
            localIdentity: itemUuid,
          ),
          feature: 'pdv',
          entity: 'saleItem',
          operation: 'create',
          entityLocalId: itemUuid,
          occurredAt: occurredAt,
          payload: <String, dynamic>{
            'localId': row['id'],
            'uuid': itemUuid,
            'saleLocalId': saleId,
            'saleUuid': saleUuid,
            'productId': productIdentity.productRemoteId,
            'productServerId': productIdentity.productRemoteId,
            'productLocalId': productId,
            'productVariantId': productIdentity.productVariantRemoteId,
            'productVariantServerId': productIdentity.productVariantRemoteId,
            'productVariantLocalId': productVariantId,
            'productNameSnapshot': row['nome_produto_snapshot'],
            'quantityMil': row['quantidade_mil'],
            'unitPriceCents': row['valor_unitario_centavos'],
            'subtotalCents': row['subtotal_centavos'],
            'unitCostCents': row['custo_unitario_centavos'],
            'totalCostCents': row['custo_total_centavos'],
            'unitMeasureSnapshot': row['unidade_medida_snapshot'],
            'productTypeSnapshot': row['tipo_produto_snapshot'],
          },
        ),
      );
    }

    if (paymentMovementId != null &&
        paymentMovementUuid != null &&
        input.immediateReceivedCents > 0) {
      await queue.enqueue(
        txn,
        event: OperationalSyncEvent(
          // The movement UUID is the stable identity of this payment on the server.
          eventId: paymentMovementUuid,
          feature: 'pdv',
          entity: 'payment',
          operation: 'create',
          entityLocalId: paymentMovementUuid,
          occurredAt: occurredAt,
          payload: <String, dynamic>{
            'localMovementId': paymentMovementId,
            'localMovementUuid': paymentMovementUuid,
            'saleLocalId': saleId,
            'saleUuid': saleUuid,
            'receiptNumber': receiptNumber,
            'paymentMethod': input.paymentMethod.dbValue,
            'amountCents': input.immediateReceivedCents,
            'occurredAt': occurredAt.toUtc().toIso8601String(),
          },
        ),
      );
    }

    for (final change in stockChanges) {
      final localIdentity =
          '$saleUuid:${change.productId}:${change.productVariantId ?? 0}';
      final productIdentity =
          await _resolveOperationalProductRemoteIdentity(
            txn,
            productId: change.productId,
            productVariantId: change.productVariantId,
            context: 'stockDeduction/create:$localIdentity',
          ).then(
            (identity) => identity.withFallback(
              remoteIdentityByLocalKey[_productIdentityKey(
                change.productId,
                change.productVariantId,
              )],
            ),
          );
      await queue.enqueue(
        txn,
        event: OperationalSyncEvent(
          eventId: OperationalSyncEvent.buildEventId(
            entity: 'stockDeduction',
            operation: 'create',
            localIdentity: localIdentity,
          ),
          feature: 'pdv',
          entity: 'stockDeduction',
          operation: 'create',
          entityLocalId: localIdentity,
          occurredAt: occurredAt,
          payload: <String, dynamic>{
            'saleLocalId': saleId,
            'saleUuid': saleUuid,
            if (_operationalContext.currentRemoteCompanyId != null &&
                (input.customerCreditUsedCents > 0 ||
                    input.changeLeftAsCreditCents > 0))
              'requiresAcceptedSale': true,
            'productId': productIdentity.productRemoteId,
            'productServerId': productIdentity.productRemoteId,
            'productLocalId': change.productId,
            'productVariantId': productIdentity.productVariantRemoteId,
            'productVariantServerId': productIdentity.productVariantRemoteId,
            'productVariantLocalId': change.productVariantId,
            'quantityDeltaMil': change.quantityDeltaMil,
            'stockBeforeMil': change.stockBeforeMil,
            'stockAfterMil': change.stockAfterMil,
            'occurredAt': occurredAt.toUtc().toIso8601String(),
          },
        ),
      );
    }

    if (input.operationalOrderId != null) {
      final reservationRows = await txn.query(
        TableNames.estoqueReservas,
        where: 'venda_id = ?',
        whereArgs: [saleId],
        orderBy: 'id ASC',
      );
      for (final row in reservationRows) {
        final reservationUuid = row['uuid'] as String;
        final productId = row['produto_id'] as int;
        final productVariantId = row['produto_variante_id'] as int?;
        final productIdentity = await _resolveOperationalProductRemoteIdentity(
          txn,
          productId: productId,
          productVariantId: productVariantId,
          context: 'stockReservation/update:$reservationUuid',
        );
        await queue.enqueue(
          txn,
          event: OperationalSyncEvent(
            eventId: OperationalSyncEvent.buildEventId(
              entity: 'stockReservation',
              operation: 'update',
              localIdentity: reservationUuid,
            ),
            feature: 'pdv',
            entity: 'stockReservation',
            operation: 'update',
            entityLocalId: reservationUuid,
            occurredAt: occurredAt,
            payload: <String, dynamic>{
              'localId': row['id'],
              'uuid': reservationUuid,
              'operationalOrderId': row['pedido_operacional_id'],
              'operationalOrderItemId': row['item_pedido_operacional_id'],
              'productId': productIdentity.productRemoteId,
              'productServerId': productIdentity.productRemoteId,
              'productLocalId': productId,
              'productVariantId': productIdentity.productVariantRemoteId,
              'productVariantServerId': productIdentity.productVariantRemoteId,
              'productVariantLocalId': productVariantId,
              'quantityMil': row['quantidade_mil'],
              'status': row['status'],
              'saleLocalId': saleId,
              'convertedAt': row['convertido_em_venda_em'],
            },
          ),
        );
      }
    }
  }

  Future<_OperationalProductRemoteIdentity>
  _resolveOperationalProductRemoteIdentity(
    DatabaseExecutor database, {
    required int productId,
    required int? productVariantId,
    required String context,
  }) async {
    final rows = await database.rawQuery(
      '''
      SELECT
        product_sync.remote_id AS product_remote_id,
        variant.remote_id AS variant_remote_id
      FROM ${TableNames.produtos} product
      LEFT JOIN ${TableNames.syncRegistros} product_sync
        ON product_sync.feature_key = ?
        AND product_sync.local_id = product.id
      LEFT JOIN ${TableNames.produtoVariantes} variant
        ON variant.id = ?
        AND variant.produto_id = product.id
      WHERE product.id = ?
      LIMIT 1
      ''',
      <Object?>[SyncFeatureKeys.products, productVariantId, productId],
    );
    final row = rows.isEmpty ? const <String, Object?>{} : rows.first;
    final identity = _OperationalProductRemoteIdentity(
      productRemoteId: SaleValidationSupport.cleanNullable(
        row['product_remote_id'] as String?,
      ),
      productVariantRemoteId: SaleValidationSupport.cleanNullable(
        row['variant_remote_id'] as String?,
      ),
    );

    if (identity.productRemoteId == null ||
        (productVariantId != null && identity.productVariantRemoteId == null)) {
      AppLogger.warn(
        '[OperationalSync] missing remote product identity | '
        'context=$context productLocalId=$productId '
        'productVariantLocalId=$productVariantId '
        'productRemoteId=${identity.productRemoteId} '
        'productVariantRemoteId=${identity.productVariantRemoteId}',
      );
    }

    return identity;
  }

  Future<void> _linkOperationalOrderToSale(
    DatabaseExecutor txn, {
    required int orderId,
    required int saleId,
    required String linkedAtIso,
  }) async {
    try {
      await txn.insert(
        TableNames.vendasPedidosOperacionais,
        {
          'uuid': IdGenerator.next(),
          'venda_id': saleId,
          'pedido_operacional_id': orderId,
          'criado_em': linkedAtIso,
          'atualizado_em': linkedAtIso,
        },
        conflictAlgorithm: ConflictAlgorithm.abort,
      );
    } on DatabaseException catch (_) {
      throw ValidationException(
        'Pedido de venda #$orderId ja foi convertido em venda.',
      );
    }

    await txn.update(
      TableNames.pedidosOperacionais,
      {
        'status': 'delivered',
        'atualizado_em': linkedAtIso,
        'fechado_em': linkedAtIso,
      },
      where: 'id = ?',
      whereArgs: [orderId],
    );
  }

  Future<void> _markActiveReservationsConvertedByOrderId(
    DatabaseExecutor txn, {
    required int orderId,
    required int saleId,
    required String convertedAtIso,
  }) async {
    await txn.update(
      TableNames.estoqueReservas,
      {
        'status': StockReservationStatus.converted.storageValue,
        'venda_id': saleId,
        'atualizado_em': convertedAtIso,
        'convertido_em_venda_em': convertedAtIso,
      },
      where: 'pedido_operacional_id = ? AND status = ?',
      whereArgs: [orderId, StockReservationStatus.active.storageValue],
    );
  }

  Future<SaleSyncPayload?> findSaleForSync(int saleId) async {
    final database = await _databaseLoader();
    return SaleSyncPayloadLoader.loadSale(
      database,
      saleId: saleId,
      featureKey: featureKey,
    );
  }

  Future<SaleCancellationSyncPayload?> findSaleCancellationForSync(
    int saleId,
  ) async {
    final database = await _databaseLoader();
    return SaleSyncPayloadLoader.loadCancellation(
      database,
      saleId: saleId,
      featureKey: featureKey,
      cancellationFeatureKey: cancellationFeatureKey,
    );
  }

  Future<void> markSynced({
    required SaleSyncPayload sale,
    required String remoteId,
    required DateTime syncedAt,
  }) async {
    final database = await _databaseLoader();

    await database.transaction((txn) async {
      await _syncStateSupport.markSynced(
        txn,
        sale: sale,
        remoteId: remoteId,
        syncedAt: syncedAt,
      );
    });
  }

  Future<void> markSyncError({
    required SaleSyncPayload sale,
    required String message,
    required SyncErrorType errorType,
  }) async {
    final database = await _databaseLoader();
    final now = DateTime.now();

    await database.transaction((txn) async {
      await _syncStateSupport.markSyncError(
        txn,
        sale: sale,
        message: message,
        errorType: errorType,
        updatedAt: now,
      );
    });
  }

  Future<void> markConflict({
    required SaleSyncPayload sale,
    required String message,
    required DateTime detectedAt,
  }) async {
    final database = await _databaseLoader();

    await database.transaction((txn) async {
      await _syncStateSupport.markConflict(
        txn,
        sale: sale,
        message: message,
        detectedAt: detectedAt,
      );
    });
  }

  Future<void> markCancellationSynced({
    required SaleCancellationSyncPayload sale,
    required String remoteId,
    required DateTime syncedAt,
  }) async {
    final database = await _databaseLoader();

    await database.transaction((txn) async {
      await _syncStateSupport.markCancellationSynced(
        txn,
        sale: sale,
        remoteId: remoteId,
        syncedAt: syncedAt,
      );
    });
  }

  Future<void> markCancellationConflict({
    required SaleCancellationSyncPayload sale,
    required String message,
    required DateTime detectedAt,
  }) async {
    final database = await _databaseLoader();

    await database.transaction((txn) async {
      await _syncStateSupport.markCancellationConflict(
        txn,
        sale: sale,
        message: message,
        detectedAt: detectedAt,
      );
    });
  }

  Future<void> _registerCashMovementForSync(
    DatabaseExecutor txn, {
    required int movementId,
    required String movementUuid,
    required DateTime createdAt,
    bool enqueueOperational = true,
  }) async {
    await _syncStateSupport.registerCashEventForSync(
      txn,
      movementId: movementId,
      movementUuid: movementUuid,
      createdAt: createdAt,
    );
    if (enqueueOperational) {
      await _registerOperationalCashMovementEvent(
        txn,
        movementId: movementId,
        movementUuid: movementUuid,
        createdAt: createdAt,
      );
    }
  }

  String _productIdentityKey(int productId, int? productVariantId) {
    return '$productId:${productVariantId ?? 0}';
  }

  Future<void> _registerOperationalCashMovementEvent(
    DatabaseExecutor txn, {
    required int movementId,
    required String movementUuid,
    required DateTime createdAt,
  }) async {
    final queue = _operationalSyncQueueRepository;
    if (queue == null) {
      return;
    }

    final rows = await txn.query(
      TableNames.caixaMovimentos,
      where: 'id = ?',
      whereArgs: [movementId],
      limit: 1,
    );
    if (rows.isEmpty) {
      return;
    }

    final row = rows.first;
    final sessionRows = await txn.query(
      TableNames.caixaSessoes,
      columns: const ['uuid'],
      where: 'id = ?',
      whereArgs: [row['sessao_id']],
      limit: 1,
    );
    final sessionUuid = sessionRows.isEmpty
        ? null
        : sessionRows.first['uuid'] as String?;
    await queue.enqueue(
      txn,
      event: OperationalSyncEvent(
        eventId: OperationalSyncEvent.buildEventId(
          entity: 'cashMovement',
          operation: 'create',
          localIdentity: movementUuid,
        ),
        feature: 'pdv',
        entity: 'cashMovement',
        operation: 'create',
        entityLocalId: movementUuid,
        occurredAt: createdAt,
        payload: <String, dynamic>{
          'localId': movementId,
          'uuid': movementUuid,
          'cashSessionLocalId': sessionUuid,
          'cashSessionUuid': sessionUuid,
          'cashSessionLocalNumericId': row['sessao_id'],
          'sessionId': row['sessao_id'],
          'type': row['tipo_movimento'],
          'referenceType': row['referencia_tipo'],
          'referenceId': row['referencia_id'],
          'amountCents': row['valor_centavos'],
          'description': row['descricao'],
          'paymentMethod': PaymentMethodNoteCodec.parse(
            row['descricao'] as String?,
          )?.dbValue,
          'createdAt': row['criado_em'],
        },
      ),
    );
  }

  Future<void> _recordSaleInventoryMovement(
    DatabaseExecutor txn, {
    required Iterable<InventoryBalanceMutation> changes,
    required InventoryMovementType movementType,
    required String referenceType,
    required int referenceId,
    required DateTime createdAt,
    String? notes,
  }) {
    switch (movementType) {
      case InventoryMovementType.saleOut:
        return InventoryMovementWriter.writeSaleOut(
          txn,
          changes: changes,
          referenceId: referenceId,
          referenceType: referenceType,
          notes: notes,
          createdAt: createdAt,
        );
      case InventoryMovementType.exchangeOut:
        return InventoryMovementWriter.writeExchangeOut(
          txn,
          changes: changes,
          referenceId: referenceId,
          referenceType: referenceType,
          notes: notes,
          createdAt: createdAt,
        );
      default:
        return InventoryMovementWriter.recordChanges(
          txn,
          changes: changes,
          movementType: movementType,
          referenceType: referenceType,
          referenceId: referenceId,
          notes: notes,
          createdAt: createdAt,
        );
    }
  }

  String _buildSoldItemLabel(Map<String, Object?> itemRow) {
    final productName =
        (itemRow['nome_produto_snapshot'] as String?)?.trim().isNotEmpty == true
        ? (itemRow['nome_produto_snapshot'] as String).trim()
        : 'Produto';
    final variantParts = <String>[
      if ((itemRow['cor_variante_snapshot'] as String?)?.trim().isNotEmpty ==
          true)
        (itemRow['cor_variante_snapshot'] as String).trim(),
      if ((itemRow['tamanho_variante_snapshot'] as String?)
              ?.trim()
              .isNotEmpty ==
          true)
        (itemRow['tamanho_variante_snapshot'] as String).trim(),
    ];
    if (variantParts.isEmpty) {
      return productName;
    }
    return '$productName (${variantParts.join(' / ')})';
  }

  Future<void> _updateClientDebt(
    DatabaseExecutor txn, {
    required int clientId,
    required int deltaCents,
    required String updatedAtIso,
  }) async {
    final clientRows = await txn.query(
      TableNames.clientes,
      columns: ['saldo_devedor_centavos'],
      where: 'id = ?',
      whereArgs: [clientId],
      limit: 1,
    );

    if (clientRows.isEmpty) {
      throw const ValidationException('Cliente vinculado nao foi encontrado.');
    }

    final currentDebt = clientRows.first['saldo_devedor_centavos'] as int? ?? 0;
    final nextDebt = currentDebt + deltaCents;

    await txn.update(
      TableNames.clientes,
      {
        'saldo_devedor_centavos': nextDebt < 0 ? 0 : nextDebt,
        'atualizado_em': updatedAtIso,
      },
      where: 'id = ?',
      whereArgs: [clientId],
    );
  }

  Future<void> _reverseOrCompensateCreditUsage(
    DatabaseExecutor txn, {
    required int saleId,
    required int customerId,
    required int fallbackAmountCents,
    required String description,
  }) async {
    final rows = await txn.query(
      TableNames.customerCreditTransactions,
      columns: ['id'],
      where: 'sale_id = ? AND type = ?',
      whereArgs: [saleId, CustomerCreditTransactionType.creditUsedInSale],
      orderBy: 'id DESC',
      limit: 1,
    );
    if (rows.isNotEmpty) {
      await CustomerCreditDatabaseSupport.reverseCreditTransaction(
        txn,
        transactionId: rows.first['id'] as int,
        description: description,
      );
      return;
    }

    await CustomerCreditDatabaseSupport.createCreditFromSaleCancel(
      txn,
      customerId: customerId,
      saleId: saleId,
      amountCents: fallbackAmountCents,
      description: description,
    );
  }

  Future<void> _reverseCreditGeneration(
    DatabaseExecutor txn, {
    required int saleId,
    required String description,
  }) async {
    final rows = await txn.query(
      TableNames.customerCreditTransactions,
      columns: ['id'],
      where: 'sale_id = ? AND type = ?',
      whereArgs: [saleId, CustomerCreditTransactionType.changeLeftAsCredit],
      orderBy: 'id DESC',
      limit: 1,
    );
    if (rows.isEmpty) {
      return;
    }

    await CustomerCreditDatabaseSupport.reverseCreditTransaction(
      txn,
      transactionId: rows.first['id'] as int,
      description: description,
    );
  }
}

class _OperationalProductRemoteIdentity {
  const _OperationalProductRemoteIdentity({
    required this.productRemoteId,
    required this.productVariantRemoteId,
  });

  final String? productRemoteId;
  final String? productVariantRemoteId;

  _OperationalProductRemoteIdentity withFallback(
    _OperationalProductRemoteIdentity? fallback,
  ) {
    if (fallback == null) {
      return this;
    }
    return _OperationalProductRemoteIdentity(
      productRemoteId: productRemoteId ?? fallback.productRemoteId,
      productVariantRemoteId:
          productVariantRemoteId ?? fallback.productVariantRemoteId,
    );
  }
}
