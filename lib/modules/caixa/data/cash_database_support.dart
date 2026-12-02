import '../../../app/core/utils/business_time.dart';

import '../../../app/core/sync/operational_sync_event.dart';
import '../../../app/core/sync/sqlite_operational_sync_queue_repository.dart';
import 'package:sqflite/sqflite.dart';
import 'cash_workspace_store.dart';

import '../../../app/core/database/table_names.dart';
import '../../../app/core/errors/app_exceptions.dart';
import '../../../app/core/utils/id_generator.dart';
import '../../../app/core/utils/payment_method_note_codec.dart';
import '../domain/entities/cash_enums.dart';
import '../../vendas/domain/entities/sale_enums.dart';

abstract final class CashDatabaseSupport {
  static const String cashEventFeatureKey = 'cash_events';

  static bool isEmployeeWorkspace(Map<String, dynamic> context) =>
      context['employeeId'] is String && context['version'] == 3;

  static Future<List<Map<String, Object?>>> _openSessionRows(
    DatabaseExecutor db,
  ) => db.query(
    TableNames.caixaSessoes,
    where:
        "status = ? AND NOT EXISTS (SELECT 1 FROM configuracoes WHERE chave = 'cash.remote:' || caixa_sessoes.uuid)",
    whereArgs: [CashSessionStatus.open.dbValue],
    orderBy: '${BusinessTime.sqliteOrderTime('aberta_em')} DESC, id DESC',
  );

  static Future<bool> hasOpenLegacySession(DatabaseExecutor db) async {
    for (final row in await _openSessionRows(db)) {
      final owner = await CashWorkspaceStore.read(
        db,
        'cash.owner:${row['uuid']}',
      );
      if (owner['version'] != 3) return true;
    }
    return false;
  }

  static Future<Map<String, Object?>?> getOpenSessionRow(
    DatabaseExecutor db, {
    bool includeUnjoined = false,
  }) async => (await getOpenSessionRows(
    db,
    includeUnjoined: includeUnjoined,
  )).firstOrNull;

  static Future<List<Map<String, Object?>>> getOpenSessionRows(
    DatabaseExecutor db, {
    bool includeUnjoined = false,
  }) async {
    final context = await CashWorkspaceStore.read(db, 'cash.employee.context');
    final rows = await _openSessionRows(db);
    if (isEmployeeWorkspace(context)) {
      final matching = <Map<String, Object?>>[];
      for (final row in rows) {
        final owner = await CashWorkspaceStore.read(
          db,
          'cash.owner:${row['uuid']}',
        );
        if (owner['employeeId'] == context['employeeId'] &&
            owner['version'] == 3 &&
            (includeUnjoined ||
                (owner['joined'] == true &&
                    owner['joinedClientInstanceId'] ==
                        context['clientInstanceId']))) {
          matching.add(row);
        }
      }
      return matching;
    }
    return rows;
  }

  static Future<void> ensureMovementAllowed(
    DatabaseExecutor db,
    int sessionId,
  ) async {
    final rows = await db.query(
      TableNames.caixaSessoes,
      columns: ['uuid'],
      where: 'id = ?',
      whereArgs: [sessionId],
      limit: 1,
    );
    if (rows.isEmpty) throw const ValidationException('Caixa não encontrado.');
    final uuid = rows.first['uuid'] as String;
    final context = await CashWorkspaceStore.read(db, 'cash.employee.context');
    final owner = await CashWorkspaceStore.read(db, 'cash.owner:$uuid');
    if (owner['version'] == 3 && owner['employeeId'] != context['employeeId']) {
      throw const ValidationException(
        'Este caixa pertence a outro funcionário.',
      );
    }
    final workspace = await CashWorkspaceStore.read(db, 'cash.workspace:$uuid');
    if (workspace['status'] == 'PENDING_SYNC' ||
        workspace['status'] == 'REVIEW_REQUIRED') {
      throw const ValidationException(
        'A conferência está pendente. Sincronize e conclua ou revise o fechamento antes de movimentar este caixa.',
      );
    }
  }

  static Future<bool> hasOpenEmployeeCash(DatabaseExecutor db) async {
    final row = await getOpenSessionRow(db);
    if (row == null) return false;
    final owner = await CashWorkspaceStore.read(
      db,
      'cash.owner:${row['uuid']}',
    );
    return owner['version'] == 3;
  }

  static Future<int> requireOpenSessionId(DatabaseExecutor db) async {
    return requireOpenSessionIdWithMessage(
      db,
      message: 'Abra o caixa antes de registrar movimentacoes manuais.',
    );
  }

  static Future<int> requireOpenSessionIdWithMessage(
    DatabaseExecutor db, {
    required String message,
  }) async {
    final row = await getOpenSessionRow(db);
    if (row == null) {
      throw ValidationException(message);
    }

    final id = row['id'] as int;
    await ensureMovementAllowed(db, id);
    return id;
  }

  static Future<int> ensureOpenSession(
    DatabaseExecutor db, {
    required DateTime timestamp,
    int? userId,
    String? notes,
  }) async {
    final existingRow = await getOpenSessionRow(db);
    if (existingRow != null) {
      final id = existingRow['id'] as int;
      await ensureMovementAllowed(db, id);
      return id;
    }
    final context = await CashWorkspaceStore.read(db, 'cash.employee.context');
    if (context['employeeId'] is String && context['version'] == 3) {
      throw const ValidationException(
        'Conecte-se e abra o caixa do funcionário antes de registrar a movimentação. Um aparelho novo precisa associar o caixa na nuvem.',
      );
    }

    final openedAtIso = timestamp.toUtc().toIso8601String();
    final uuid = IdGenerator.next();
    final id = await db.insert(TableNames.caixaSessoes, {
      'uuid': uuid,
      'usuario_id': userId,
      'aberta_em': openedAtIso,
      'fechada_em': null,
      'troco_inicial_centavos': 0,
      'aguardando_confirmacao_troco_inicial': 1,
      'total_entradas_dinheiro_centavos': 0,
      'total_suprimentos_centavos': 0,
      'total_sangrias_centavos': 0,
      'total_vendas_centavos': 0,
      'total_recebimentos_fiado_centavos': 0,
      'total_recebimentos_fiado_dinheiro_centavos': 0,
      'total_recebimentos_fiado_pix_centavos': 0,
      'total_recebimentos_fiado_cartao_centavos': 0,
      'saldo_esperado_centavos': 0,
      'saldo_contado_centavos': null,
      'diferenca_centavos': null,
      'saldo_final_centavos': 0,
      'status': CashSessionStatus.open.dbValue,
      'observacao':
          notes ??
          'Sessão aberta automaticamente para registrar movimento financeiro.',
    });
    final opening = await CashWorkspaceStore.openingPolicy(db, 0);
    await CashWorkspaceStore.write(db, 'cash.opening:$uuid', opening);
    await SqliteOperationalSyncQueueRepository.enqueueInTransaction(
      db,
      event: OperationalSyncEvent(
        eventId: OperationalSyncEvent.buildEventId(
          entity: 'cashSession',
          operation: 'create',
          localIdentity: uuid,
        ),
        feature: 'pdv',
        entity: 'cashSession',
        operation: 'create',
        entityLocalId: uuid,
        occurredAt: timestamp,
        payload: {
          'localId': id,
          'uuid': uuid,
          'openedAt': openedAtIso,
          'closedAt': null,
          'initialFloatCents': 0,
          'expectedBalanceCents': 0,
          'countedBalanceCents': null,
          'differenceCents': null,
          'status': 'aberto',
          'awaitingInitialFloatConfirmation': true,
          'openingDetails': opening,
        },
      ),
    );
    return id;
  }

  static Future<InsertedCashMovement> insertMovement(
    DatabaseExecutor db, {
    required int sessionId,
    required CashMovementType type,
    required int amountCents,
    required DateTime timestamp,
    String? referenceType,
    int? referenceId,
    String? description,
    PaymentMethod? paymentMethod,
    bool enqueueFiadoMovement = true,
    Map<String, Object?>? expenseOrigin,
  }) async {
    await ensureMovementAllowed(db, sessionId);
    final sessionRows = await db.query(
      TableNames.caixaSessoes,
      columns: const ['uuid'],
      where: 'id = ?',
      whereArgs: [sessionId],
      limit: 1,
    );
    if (sessionRows.isEmpty) {
      throw const ValidationException('Sessao de caixa nao encontrada.');
    }

    final sessionUuid = sessionRows.first['uuid'] as String;
    final cashOwner = expenseOrigin == null
        ? const <String, dynamic>{}
        : await CashWorkspaceStore.read(db, 'cash.owner:$sessionUuid');
    final expenseUsesWorkspace = cashOwner['version'] == 3;
    final uuid = IdGenerator.next();
    final id = await db.insert(TableNames.caixaMovimentos, {
      'uuid': uuid,
      'sessao_id': sessionId,
      'tipo_movimento': type.dbValue,
      'referencia_tipo': referenceType,
      'referencia_id': referenceId,
      'valor_centavos': amountCents,
      'descricao': PaymentMethodNoteCodec.withPaymentMethod(
        description ?? type.label,
        paymentMethod: paymentMethod,
      ),
      'criado_em': timestamp.toUtc().toIso8601String(),
    });

    // These financial writers used to enqueue only legacy sync records. Keep
    // the movement and its operational event in the caller's transaction.
    // Sales and manual cash operations enqueue their own events elsewhere.
    if (enqueueFiadoMovement &&
            referenceType == 'fiado' &&
            type == CashMovementType.fiadoReceipt ||
        referenceType == 'compra' ||
        referenceType == 'custo') {
      await SqliteOperationalSyncQueueRepository.enqueueInTransaction(
        db,
        event: OperationalSyncEvent(
          eventId: uuid,
          feature: 'pdv',
          entity: expenseUsesWorkspace ? 'cashExpensePayment' : 'cashMovement',
          operation: 'create',
          entityLocalId: uuid,
          occurredAt: timestamp,
          payload: {
            'localId': id,
            'uuid': uuid,
            'cashSessionLocalId': sessionUuid,
            'cashSessionUuid': sessionUuid,
            'cashSessionLocalNumericId': sessionId,
            'sessionId': sessionId,
            'type': type.dbValue,
            'referenceType': referenceType,
            'referenceId': referenceId,
            if (expenseOrigin != null) 'expenseOrigin': expenseOrigin,
            'amountCents': amountCents,
            'description': PaymentMethodNoteCodec.withPaymentMethod(
              description ?? type.label,
              paymentMethod: paymentMethod,
            ),
            'paymentMethod': paymentMethod?.dbValue,
            'createdAt': timestamp.toUtc().toIso8601String(),
          },
        ),
      );
    }

    return InsertedCashMovement(
      id: id,
      uuid: uuid,
      sessionId: sessionId,
      sessionUuid: sessionUuid,
    );
  }
}

class InsertedCashMovement {
  const InsertedCashMovement({
    required this.id,
    required this.uuid,
    required this.sessionId,
    required this.sessionUuid,
  });

  final int id;
  final String uuid;
  final int sessionId;
  final String sessionUuid;
}

abstract final class CashSessionMathSupport {
  static Future<void> applySessionDeltas(
    DatabaseExecutor db, {
    required int sessionId,
    int cashEntriesDeltaCents = 0,
    int fiadoReceiptsCashDeltaCents = 0,
    int fiadoReceiptsPixDeltaCents = 0,
    int fiadoReceiptsCardDeltaCents = 0,
    int suppliesDeltaCents = 0,
    int withdrawalsDeltaCents = 0,
  }) async {
    final sessionRows = await db.query(
      TableNames.caixaSessoes,
      columns: [
        'troco_inicial_centavos',
        'total_entradas_dinheiro_centavos',
        'total_suprimentos_centavos',
        'total_sangrias_centavos',
        'total_vendas_centavos',
        'total_recebimentos_fiado_centavos',
        'total_recebimentos_fiado_dinheiro_centavos',
        'total_recebimentos_fiado_pix_centavos',
        'total_recebimentos_fiado_cartao_centavos',
      ],
      where: 'id = ?',
      whereArgs: [sessionId],
      limit: 1,
    );

    if (sessionRows.isEmpty) {
      throw const ValidationException('Sessao de caixa nao encontrada.');
    }

    final row = sessionRows.first;
    final initialFloat = row['troco_inicial_centavos'] as int? ?? 0;
    final cashEntries =
        (row['total_entradas_dinheiro_centavos'] as int? ?? 0) +
        cashEntriesDeltaCents;
    final supplies =
        (row['total_suprimentos_centavos'] as int? ?? 0) + suppliesDeltaCents;
    final withdrawals =
        (row['total_sangrias_centavos'] as int? ?? 0) + withdrawalsDeltaCents;
    final legacySales =
        (row['total_vendas_centavos'] as int? ?? 0) + cashEntriesDeltaCents;
    final legacyFiadoReceipts =
        (row['total_recebimentos_fiado_centavos'] as int? ?? 0) +
        fiadoReceiptsCashDeltaCents +
        fiadoReceiptsPixDeltaCents +
        fiadoReceiptsCardDeltaCents;
    final fiadoCash =
        (row['total_recebimentos_fiado_dinheiro_centavos'] as int? ?? 0) +
        fiadoReceiptsCashDeltaCents;
    final fiadoPix =
        (row['total_recebimentos_fiado_pix_centavos'] as int? ?? 0) +
        fiadoReceiptsPixDeltaCents;
    final fiadoCard =
        (row['total_recebimentos_fiado_cartao_centavos'] as int? ?? 0) +
        fiadoReceiptsCardDeltaCents;
    final expectedBalance =
        initialFloat + cashEntries + fiadoCash + supplies - withdrawals;

    await db.update(
      TableNames.caixaSessoes,
      {
        'total_entradas_dinheiro_centavos': cashEntries,
        'total_suprimentos_centavos': supplies,
        'total_sangrias_centavos': withdrawals,
        'total_vendas_centavos': legacySales,
        'total_recebimentos_fiado_centavos': legacyFiadoReceipts,
        'total_recebimentos_fiado_dinheiro_centavos': fiadoCash,
        'total_recebimentos_fiado_pix_centavos': fiadoPix,
        'total_recebimentos_fiado_cartao_centavos': fiadoCard,
        'saldo_esperado_centavos': expectedBalance,
        'saldo_final_centavos': expectedBalance,
      },
      where: 'id = ?',
      whereArgs: [sessionId],
    );
  }

  static int calculateExpectedBalance({
    required int initialFloatCents,
    required int cashEntriesCents,
    required int fiadoReceiptsCashCents,
    required int suppliesCents,
    required int withdrawalsCents,
  }) {
    return initialFloatCents +
        cashEntriesCents +
        fiadoReceiptsCashCents +
        suppliesCents -
        withdrawalsCents;
  }

  static Future<void> rebuildSessionTotals(
    DatabaseExecutor db, {
    required int sessionId,
  }) async {
    final sessionRows = await db.query(
      TableNames.caixaSessoes,
      columns: ['troco_inicial_centavos', 'saldo_contado_centavos'],
      where: 'id = ?',
      whereArgs: [sessionId],
      limit: 1,
    );
    if (sessionRows.isEmpty) {
      throw const ValidationException('Sessao de caixa nao encontrada.');
    }

    final movementRows = await db.query(
      TableNames.caixaMovimentos,
      columns: [
        'tipo_movimento',
        'referencia_tipo',
        'valor_centavos',
        'descricao',
      ],
      where: 'sessao_id = ?',
      whereArgs: [sessionId],
    );

    var cashEntriesCents = 0;
    var suppliesCents = 0;
    var withdrawalsCents = 0;
    var legacySalesCents = 0;
    var legacyFiadoReceiptsCents = 0;
    var fiadoReceiptsCashCents = 0;
    var fiadoReceiptsPixCents = 0;
    var fiadoReceiptsCardCents = 0;

    for (final row in movementRows) {
      final type = row['tipo_movimento'] as String? ?? '';
      final referenceType = row['referencia_tipo'] as String?;
      final amountCents = row['valor_centavos'] as int? ?? 0;
      final paymentMethod = PaymentMethodNoteCodec.parse(
        row['descricao'] as String?,
      );

      switch (type) {
        case 'venda':
          legacySalesCents += amountCents;
          if (paymentMethod == PaymentMethod.cash) {
            cashEntriesCents += amountCents;
          }
          break;
        case 'recebimento_fiado':
          legacyFiadoReceiptsCents += amountCents;
          switch (paymentMethod) {
            case PaymentMethod.cash:
              fiadoReceiptsCashCents += amountCents;
              break;
            case PaymentMethod.pix:
              fiadoReceiptsPixCents += amountCents;
              break;
            case PaymentMethod.card:
              fiadoReceiptsCardCents += amountCents;
              break;
            case PaymentMethod.fiado:
            case null:
              break;
          }
          break;
        case 'cancelamento':
          if (referenceType == 'venda') {
            legacySalesCents += amountCents;
            if (paymentMethod == PaymentMethod.cash) {
              cashEntriesCents += amountCents;
            }
          } else if (referenceType == 'fiado') {
            legacyFiadoReceiptsCents += amountCents;
            switch (paymentMethod) {
              case PaymentMethod.cash:
                fiadoReceiptsCashCents += amountCents;
                break;
              case PaymentMethod.pix:
                fiadoReceiptsPixCents += amountCents;
                break;
              case PaymentMethod.card:
                fiadoReceiptsCardCents += amountCents;
                break;
              case PaymentMethod.fiado:
              case null:
                break;
            }
          }
          break;
        case 'suprimento':
          if (paymentMethod != null && paymentMethod != PaymentMethod.cash) {
            break;
          }
          suppliesCents += amountCents;
          break;
        case 'sangria':
          if (paymentMethod != null && paymentMethod != PaymentMethod.cash) {
            break;
          }
          withdrawalsCents += amountCents.abs();
          break;
        case 'ajuste':
          if (paymentMethod != null && paymentMethod != PaymentMethod.cash) {
            break;
          }
          if (amountCents >= 0) {
            suppliesCents += amountCents;
          } else {
            withdrawalsCents += amountCents.abs();
          }
          break;
      }
    }

    final sessionRow = sessionRows.first;
    final initialFloatCents = sessionRow['troco_inicial_centavos'] as int? ?? 0;
    final expectedBalance = calculateExpectedBalance(
      initialFloatCents: initialFloatCents,
      cashEntriesCents: cashEntriesCents,
      fiadoReceiptsCashCents: fiadoReceiptsCashCents,
      suppliesCents: suppliesCents,
      withdrawalsCents: withdrawalsCents,
    );
    final countedBalanceCents = sessionRow['saldo_contado_centavos'] as int?;

    await db.update(
      TableNames.caixaSessoes,
      {
        'total_entradas_dinheiro_centavos': cashEntriesCents,
        'total_suprimentos_centavos': suppliesCents,
        'total_sangrias_centavos': withdrawalsCents,
        'total_vendas_centavos': legacySalesCents,
        'total_recebimentos_fiado_centavos': legacyFiadoReceiptsCents,
        'total_recebimentos_fiado_dinheiro_centavos': fiadoReceiptsCashCents,
        'total_recebimentos_fiado_pix_centavos': fiadoReceiptsPixCents,
        'total_recebimentos_fiado_cartao_centavos': fiadoReceiptsCardCents,
        'saldo_esperado_centavos': expectedBalance,
        'saldo_final_centavos': countedBalanceCents ?? expectedBalance,
        'diferenca_centavos': countedBalanceCents == null
            ? null
            : countedBalanceCents - expectedBalance,
      },
      where: 'id = ?',
      whereArgs: [sessionId],
    );
  }
}
