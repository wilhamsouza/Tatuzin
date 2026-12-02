import '../utils/business_time.dart';
import '../../../modules/caixa/data/cash_workspace_store.dart';
import '../../../modules/caixa/data/cash_database_support.dart';
import 'dart:convert';
import '../../../modules/fiado/data/fiado_balance.dart';

import 'package:sqflite/sqflite.dart';

import '../app_context/record_identity.dart';
import '../database/app_database.dart';
import '../database/table_names.dart';
import '../utils/app_logger.dart';
import '../utils/payment_method_note_codec.dart';
import '../../../modules/vendas/domain/entities/sale_enums.dart';
import 'operational_sync_policy.dart';
import 'operational_sync_remote_datasource.dart';
import 'sqlite_sync_metadata_repository.dart';
import 'sync_feature_keys.dart';
import 'sync_status.dart';

const operationalSyncPartialDataMessage = 'Dados parcialmente atualizados';
const _cashSessionMetadataPrefix = '__cash_session_meta__:';

abstract interface class OperationalSyncProjectionApplier {
  Future<void> apply(OperationalSyncPulledEvent change);
}

class NoopOperationalSyncProjectionApplier
    implements OperationalSyncProjectionApplier {
  const NoopOperationalSyncProjectionApplier();

  @override
  Future<void> apply(OperationalSyncPulledEvent change) async {}
}

class SqliteOperationalSyncProjectionApplier
    implements OperationalSyncProjectionApplier {
  SqliteOperationalSyncProjectionApplier({
    required AppDatabase appDatabase,
    String? companyRemoteId,
  }) : _appDatabase = appDatabase,
       _companyRemoteId = _clean(companyRemoteId),
       _syncMetadataRepository = SqliteSyncMetadataRepository(appDatabase);

  final AppDatabase _appDatabase;
  final String? _companyRemoteId;
  final SqliteSyncMetadataRepository _syncMetadataRepository;

  bool handlesFiado(OperationalSyncPulledEvent change) =>
      change.entity == 'fiadoReceipt' ||
      change.entity == 'fiadoReceiptReversal' ||
      change.entity == 'fiadoDebtAdjustment' ||
      change.entity == 'fiadoSaleCancellation' ||
      change.entity == 'fiadoNoteRecovery' ||
      (change.entity == 'sale' &&
          (change.projection?['saleType'] == 'fiado' ||
              change.payload['saleType'] == 'fiado' ||
              change.projection?.containsKey('fiadoNote') == true));

  Future<void> _applyVerifiedFiado(OperationalSyncPulledEvent change) async {
    if (change.projection == null) {
      throw StateError('Projeção de fiado indisponível.');
    }
    await apply(change);
    if (change.entity != 'fiadoReceipt' &&
        change.projection!['fiadoNote'] == null &&
        change.projection!['status'] == 'active') {
      final db = await _appDatabase.database;
      final rows = await db.rawQuery(
        'SELECT f.id FROM ${TableNames.fiado} f JOIN ${TableNames.vendas} v ON v.id=f.venda_id WHERE v.uuid=?',
        [change.projection!['localUuid']],
      );
      if (rows.isEmpty) {
        throw StateError('Abertura histórica aguarda conferência na origem.');
      }
    }
  }

  Future<bool> applyOrDeferFiado(OperationalSyncPulledEvent change) async {
    try {
      await _applyVerifiedFiado(change);
      return true;
    } on StateError catch (error) {
      if (_companyRemoteId == null || change.serverVersion == null) rethrow;
      final db = await _appDatabase.database;
      await db.insert('fiado_pull_pending', {
        'company_id': _companyRemoteId,
        'server_version': change.serverVersion,
        'received_at': DateTime.now().toUtc().toIso8601String(),
        'reason': error.message,
        'event_json': jsonEncode(change.toJson()),
      }, conflictAlgorithm: ConflictAlgorithm.ignore);
      return false;
    }
  }

  Future<bool> hasPendingFiado() async {
    final db = await _appDatabase.database;
    return (await db.query(
      'fiado_pull_pending',
      columns: ['server_version'],
      where: 'company_id=? AND applied_at IS NULL',
      whereArgs: [_companyRemoteId],
      limit: 1,
    )).isNotEmpty;
  }

  Future<int> retryPendingFiado(OperationalSyncRemoteDataSource remote) async {
    final db = await _appDatabase.database;
    final rows = await db.query(
      'fiado_pull_pending',
      where: 'company_id=? AND applied_at IS NULL',
      whereArgs: [_companyRemoteId],
      orderBy: 'last_attempt, CAST(server_version AS INTEGER)',
      limit: 100,
    );
    var applied = 0;
    for (final row in rows) {
      var change = OperationalSyncPulledEvent.fromJson(
        jsonDecode(row['event_json'] as String) as Map<String, dynamic>,
      );
      final version = row['server_version'] as String;
      final now = DateTime.now().toUtc().toIso8601String();
      final decision = <String, Object?>{'last_attempt': now};
      try {
        // A recovered historical sale or a missing receipt projection may have
        // gained evidence since its envelope was first persisted.
        if (change.projection == null ||
            change.entity != 'fiadoReceipt' ||
            row['last_attempt'] != null) {
          final page = await remote.pullChanges(
            sinceVersion: (BigInt.parse(version) - BigInt.one).toString(),
            features: [change.feature],
            limit: 1,
          );
          final current = page.changes.firstOrNull;
          if (current == null ||
              current.eventId != change.eventId ||
              current.serverVersion != version ||
              current.entity != change.entity ||
              current.entityServerId != change.entityServerId) {
            throw StateError(
              'Evento original ainda sem comprovação no servidor.',
            );
          }
          change = current;
        }
        await _applyVerifiedFiado(change);
        decision['applied_at'] = now;
        applied++;
      } on StateError catch (error) {
        decision['reason'] = error.message;
      }
      await db.update(
        'fiado_pull_pending',
        decision,
        where: 'company_id=? AND server_version=?',
        whereArgs: [_companyRemoteId, version],
      );
    }
    return applied;
  }

  @override
  Future<void> apply(OperationalSyncPulledEvent change) async {
    if (!_isPdvLocalFirstEntity(change.entity)) {
      AppLogger.warn(
        '[OperationalSync] pull_projection_ignored entity=${change.entity} '
        'eventId=${change.eventId} reason=not_local_first',
      );
      return;
    }

    final projection = change.projection;
    if (projection == null) {
      if (change.entity == 'fiadoReceipt') {
        throw StateError('Recebimento remoto sem projeção verificável.');
      }
      return;
    }
    _assertSameCompany(projection);

    final database = await _appDatabase.database;
    await database.transaction((txn) async {
      switch (change.entity) {
        case 'fiadoConflictReview':
          final decision = projection['decision'];
          final original = _requiredString(
            projection['originalEventId'],
            'originalEventId',
          );
          if (![
            'NOT_RECEIVED',
            'REFUNDED_EXTERNALLY',
            'CREDIT_AUTHORIZED',
          ].contains(decision)) {
            throw StateError('Decisão financeira desconhecida.');
          }
          await txn.update(
            TableNames.operationalSyncEvents,
            {'financial_review_decision': decision},
            where:
                "entity = 'fiadoReceipt' AND status = 'conflict' AND event_id = ?",
            whereArgs: [original],
          );
          break;
        case 'cashSession':
          await _applyCashSession(txn, change, projection);
          break;
        case 'cashMovement':
        case 'cashExpensePayment':
          await _applyCashMovement(txn, change, projection);
          break;
        case 'operationalOrder':
          await _applyOperationalOrder(txn, change, projection);
          break;
        case 'operationalOrderItem':
          await _applyOperationalOrderItem(txn, change, projection);
          break;
        case 'sale':
        case 'fiadoNoteRecovery':
        case 'fiadoSaleCancellation':
          await _applySale(txn, change, projection);
          break;
        case 'saleCustomerAssignment':
        case 'saleCustomerLock':
          await _applySaleCustomerAssignment(txn, projection);
          break;
        case 'saleItem':
          await _applySaleItem(txn, change, projection);
          break;
        case 'payment':
          await _applyPayment(txn, change, projection);
          break;
        case 'fiadoReceipt':
          await _applyFiadoReceipt(txn, projection);
          break;
        case 'fiadoDebtAdjustment':
          await _applyFiadoDebtAdjustment(txn, projection);
          break;
        case 'fiadoReceiptReversal':
          await _applyFiadoReversal(txn, projection);
          break;
        case 'receipt':
          await _applyReceipt(txn, change, projection);
          break;
        case 'stockReservation':
          await _applyStockReservation(txn, change, projection);
          break;
        case 'stockDeduction':
          await _applyStockDeduction(txn, change, projection);
          break;
      }
    });
  }

  Future<void> _applyFiadoDebtAdjustment(
    DatabaseExecutor db,
    Map<String, dynamic> projection,
  ) async {
    final uuid = _requiredString(
      projection['adjustmentUuid'],
      'adjustmentUuid',
    );
    final occurredAt = _requiredString(projection['occurredAt'], 'occurredAt');
    final delta = projection['deltaCents'];
    final revision = projection['confirmedLedgerRevision'];
    if (delta is! int ||
        delta == 0 ||
        revision is! int ||
        revision <= 0 ||
        DateTime.tryParse(occurredAt) == null ||
        projection['confirmedOpenCents'] is! int) {
      throw StateError('Ajuste sem saldo e vínculo comprovados.');
    }
    final rows = await db.rawQuery(
      'SELECT f.id, f.cliente_id FROM ${TableNames.fiado} f '
      'JOIN ${TableNames.vendas} v ON v.id=f.venda_id JOIN ${TableNames.clientes} c ON c.id=f.cliente_id '
      "WHERE f.uuid=? AND v.uuid=? AND c.uuid=? AND f.status<>'cancelado'",
      [
        projection['noteUuid'],
        projection['saleUuid'],
        projection['customerUuid'],
      ],
    );
    if (rows.length != 1) throw StateError('Ajuste aguarda a nota de origem.');
    final note = rows.single;
    final prior = await db.query(
      TableNames.fiadoLancamentos,
      where: 'uuid=?',
      whereArgs: [uuid],
    );
    if (prior.isEmpty) {
      await db.insert(TableNames.fiadoLancamentos, {
        'uuid': uuid,
        'fiado_id': note['id'],
        'cliente_id': note['cliente_id'],
        'tipo_lancamento': 'ajuste',
        'valor_centavos': -delta,
        'data_lancamento': occurredAt,
        'observacao': 'Ajuste administrativo confirmado.',
        'confirmed_by_pull': 1,
      });
    } else if (prior.single['tipo_lancamento'] != 'ajuste' ||
        prior.single['fiado_id'] != note['id'] ||
        prior.single['valor_centavos'] != -delta ||
        prior.single['confirmed_by_pull'] != 1) {
      throw StateError('Ajuste diverge do histórico local.');
    }
    await refreshFiadoEstimate(
      db,
      note['id'] as int,
      occurredAt,
      central: projection['confirmedOpenCents'],
      revision: revision,
    );
  }

  Future<void> _applyFiadoReversal(
    DatabaseExecutor db,
    Map<String, dynamic> projection,
  ) async {
    final originalUuid = _requiredString(
      projection['originalPaymentUuid'],
      'originalPaymentUuid',
    );
    final reversalUuid = _requiredString(
      projection['reversalUuid'],
      'reversalUuid',
    );
    final occurredAt = _requiredString(projection['occurredAt'], 'occurredAt');
    final amount = projection['amountCents'];
    final revision = projection['confirmedLedgerRevision'];
    if (amount is! int ||
        amount <= 0 ||
        revision is! int ||
        revision <= 0 ||
        DateTime.tryParse(occurredAt) == null ||
        projection['confirmedOpenCents'] is! int) {
      throw StateError('Estorno sem saldo e vínculos comprovados.');
    }
    final rows = await db.rawQuery(
      'SELECT p.* FROM ${TableNames.fiadoLancamentos} p '
      'JOIN ${TableNames.fiado} f ON f.id = p.fiado_id '
      'JOIN ${TableNames.vendas} v ON v.id = f.venda_id '
      'JOIN ${TableNames.clientes} c ON c.id = f.cliente_id '
      "WHERE p.uuid = ? AND p.tipo_lancamento = 'pagamento' AND p.confirmed_by_pull = 1 "
      "AND f.status <> 'cancelado' AND f.uuid = ? AND v.uuid = ? AND c.uuid = ?",
      [
        originalUuid,
        projection['noteUuid'],
        projection['saleUuid'],
        projection['customerUuid'],
      ],
    );
    if (rows.length != 1 ||
        rows.single['valor_centavos'] != amount ||
        PaymentMethodNoteCodec.parse(
              rows.single['observacao'] as String?,
            )?.dbValue !=
            (projection['originalPaymentMethod'] ??
                projection['paymentMethod'])) {
      throw StateError('Estorno aguarda recebimento original e seus vínculos.');
    }
    final original = rows.single;
    final prior = await db.query(
      TableNames.fiadoLancamentos,
      where: 'uuid = ? OR reverses_payment_uuid = ?',
      whereArgs: [reversalUuid, originalUuid],
    );
    if (prior.isEmpty) {
      await db.insert(TableNames.fiadoLancamentos, {
        'uuid': reversalUuid,
        'fiado_id': original['fiado_id'],
        'cliente_id': original['cliente_id'],
        'tipo_lancamento': 'ajuste',
        'valor_centavos': -amount,
        'data_lancamento': occurredAt,
        'observacao': PaymentMethodNoteCodec.withPaymentMethod(
          'Estorno de recebimento confirmado.',
          paymentMethod: PaymentMethodX.fromDb(
            projection['paymentMethod'] as String,
          ),
        ),
        'reverses_payment_uuid': originalUuid,
        'confirmed_by_pull': 1,
      });
    } else if (prior.length != 1 ||
        prior.single['uuid'] != reversalUuid ||
        prior.single['reverses_payment_uuid'] != originalUuid ||
        prior.single['valor_centavos'] != -amount ||
        prior.single['fiado_id'] != original['fiado_id']) {
      throw StateError('O estorno diverge do histórico local.');
    }
    await refreshFiadoEstimate(
      db,
      original['fiado_id'] as int,
      occurredAt,
      central: projection['confirmedOpenCents'],
      revision: revision,
    );
  }

  Future<void> _applyFiadoReceipt(
    DatabaseExecutor db,
    Map<String, dynamic> projection,
  ) async {
    final company = _requiredString(projection['companyId'], 'companyId');
    if (_companyRemoteId == null || company != _companyRemoteId) {
      throw StateError('Empresa do recebimento não pode ser comprovada.');
    }
    final paymentUuid = _requiredString(
      projection['paymentUuid'],
      'paymentUuid',
    );
    final saleUuid = _requiredString(projection['saleUuid'], 'saleUuid');
    final customerUuid = _requiredString(
      projection['customerUuid'],
      'customerUuid',
    );
    final method = _requiredString(
      projection['paymentMethod'],
      'paymentMethod',
    );
    final occurredAt = _requiredString(projection['occurredAt'], 'occurredAt');
    final amount = projection['amountCents'];
    if (amount is! int ||
        amount <= 0 ||
        !['dinheiro', 'pix', 'cartao'].contains(method) ||
        DateTime.tryParse(occurredAt) == null) {
      throw StateError('Recebimento remoto inválido.');
    }
    final debts = await db.rawQuery(
      '''
      SELECT f.id, f.uuid, f.cliente_id, f.valor_aberto_centavos, f.valor_original_centavos,
             f.status, c.saldo_devedor_centavos
      FROM ${TableNames.fiado} f
      JOIN ${TableNames.vendas} v ON v.id = f.venda_id
      JOIN ${TableNames.clientes} c ON c.id = f.cliente_id
      WHERE v.uuid = ? AND c.uuid = ? LIMIT 1
    ''',
      [saleUuid, customerUuid],
    );
    if (debts.length != 1) {
      throw StateError(
        'Venda ou cliente do fiado ainda não está disponível localmente.',
      );
    }
    final debt = debts.single;
    final central = projection['confirmedOpenCents'];
    if (projection.containsKey('confirmedOpenCents') &&
        (projection['noteUuid'] != debt['uuid'] ||
            debt['status'] == 'cancelado')) {
      throw StateError('Identidade ou situação da nota requer conferência.');
    }
    final revision = projection['confirmedLedgerRevision'] as int?;
    final prior = await db.query(
      TableNames.fiadoLancamentos,
      where: 'uuid = ?',
      whereArgs: [paymentUuid],
      limit: 1,
    );
    if (prior.isNotEmpty) {
      final row = prior.single;
      if (row['fiado_id'] != debt['id'] ||
          row['cliente_id'] != debt['cliente_id'] ||
          row['tipo_lancamento'] != 'pagamento' ||
          row['valor_centavos'] != amount ||
          PaymentMethodNoteCodec.parse(row['observacao'] as String?)?.dbValue !=
              method) {
        throw StateError(
          'Identidade do recebimento remoto diverge do histórico local.',
        );
      }
      await db.update(
        TableNames.fiadoLancamentos,
        {'confirmed_by_pull': 1},
        where: 'id=?',
        whereArgs: [row['id']],
      );
      if (central != null || revision != null) {
        // A closed support conflict alone does not prove this receipt was posted.
        await db.update(
          TableNames.operationalSyncEvents,
          {'status': 'duplicate'},
          where:
              "entity = 'fiadoReceipt' AND event_id = ? AND status IN ('conflict','rejected')",
          whereArgs: [paymentUuid],
        );
        await refreshFiadoEstimate(
          db,
          debt['id'] as int,
          occurredAt,
          central: central,
          revision: revision,
        );
      }
      return;
    }
    final open = debt['valor_aberto_centavos'] as int;
    final customerDebt = debt['saldo_devedor_centavos'] as int;
    if (central == null &&
        (!['pendente', 'parcial'].contains(debt['status']) ||
            open < amount ||
            customerDebt < amount)) {
      throw StateError(
        'Recebimento remoto diverge do saldo local; revise as operações pendentes.',
      );
    }
    final remaining = open - amount;
    final appliedAt = DateTime.now().toUtc().toIso8601String();
    await db.insert(TableNames.fiadoLancamentos, {
      'uuid': paymentUuid,
      'confirmed_by_pull': 1,
      'fiado_id': debt['id'],
      'cliente_id': debt['cliente_id'],
      'tipo_lancamento': 'pagamento',
      'valor_centavos': amount,
      'data_lancamento': occurredAt,
      'observacao': PaymentMethodNoteCodec.withPaymentMethod(
        'Recebimento sincronizado.',
        paymentMethod: PaymentMethodX.fromDb(method),
      ),
      'caixa_movimento_id': null,
    });
    if (central != null) {
      await refreshFiadoEstimate(
        db,
        debt['id'] as int,
        occurredAt,
        central: central,
        revision: revision,
      );
      return;
    }
    await db.update(
      TableNames.fiado,
      {
        'valor_aberto_centavos': remaining,
        'status': remaining == 0 ? 'quitado' : 'parcial',
        'atualizado_em': appliedAt,
        'quitado_em': remaining == 0 ? occurredAt : null,
      },
      where: 'id = ?',
      whereArgs: [debt['id']],
    );
    await db.update(
      TableNames.clientes,
      {
        'saldo_devedor_centavos': customerDebt - amount,
        'atualizado_em': appliedAt,
      },
      where: 'id = ?',
      whereArgs: [debt['cliente_id']],
    );
  }

  Future<void> _applyCashSession(
    DatabaseExecutor db,
    OperationalSyncPulledEvent change,
    Map<String, dynamic> projection,
  ) async {
    final remoteId = _requiredRemoteId(change, projection);
    final localUuid = _localUuid(change, projection, 'cash-session:$remoteId');
    final existingLocal = await db.query(
      TableNames.caixaSessoes,
      columns: ['id'],
      where: 'uuid = ?',
      whereArgs: [localUuid],
      limit: 1,
    );
    if (existingLocal.isEmpty) {
      await CashWorkspaceStore.write(db, 'cash.remote:$localUuid', {
        'remote': true,
      });
      final opening = _map(projection['openingDetails']);
      if (opening.isNotEmpty) {
        await CashWorkspaceStore.write(db, 'cash.opening:$localUuid', opening);
      }
      final closing = _map(projection['closingDetails']);
      if (closing.isNotEmpty) {
        await CashWorkspaceStore.write(db, 'cash.closing:$localUuid', closing);
      }
    }
    final localOpening = await CashWorkspaceStore.read(
      db,
      'cash.opening:$localUuid',
    );
    final remoteMarker = await CashWorkspaceStore.read(
      db,
      'cash.remote:$localUuid',
    );
    if (existingLocal.isNotEmpty &&
        localOpening['version'] == 2 &&
        remoteMarker.isEmpty) {
      await _markRemoteSynced(
        db,
        featureKey: _featureForEntity('cashSession'),
        localId: existingLocal.first['id'] as int,
        localUuid: localUuid,
        remoteId: remoteId,
        createdAtIso: _iso(projection['openedAt']) ?? change.occurredAtIso,
        updatedAtIso: _iso(projection['updatedAt']) ?? change.occurredAtIso,
      );
      return;
    }
    final openedAt = _iso(projection['openedAt']) ?? change.occurredAtIso;
    final updatedAt =
        _iso(projection['updatedAt']) ??
        _iso(projection['materializedAt']) ??
        change.materializedAt?.toUtc().toIso8601String() ??
        openedAt;
    final totals = _map(projection['totals']);
    final status = _cashSessionStatus(_string(projection['status']));
    final operatorName =
        _string(projection['operatorName']) ??
        _string(change.payload['operatorName']);

    final localId = await _upsertByRemoteOrUuid(
      db,
      featureKey: _featureForEntity('cashSession'),
      remoteId: remoteId,
      localUuid: localUuid,
      tableName: TableNames.caixaSessoes,
      values: <String, Object?>{
        'uuid': localUuid,
        'usuario_id': null,
        'aberta_em': openedAt,
        'fechada_em': _iso(projection['closedAt']),
        'troco_inicial_centavos': _int(totals['openingBalanceCents']) ?? 0,
        'aguardando_confirmacao_troco_inicial': 0,
        'total_entradas_dinheiro_centavos': 0,
        'total_suprimentos_centavos': 0,
        'total_sangrias_centavos': 0,
        'total_vendas_centavos': 0,
        'total_recebimentos_fiado_centavos': 0,
        'total_recebimentos_fiado_dinheiro_centavos': 0,
        'total_recebimentos_fiado_pix_centavos': 0,
        'total_recebimentos_fiado_cartao_centavos': 0,
        'saldo_esperado_centavos': _int(totals['expectedBalanceCents']) ?? 0,
        'saldo_contado_centavos': _int(totals['closingBalanceCents']),
        'diferenca_centavos': null,
        'saldo_final_centavos':
            _int(totals['closingBalanceCents']) ??
            _int(totals['expectedBalanceCents']) ??
            0,
        'status': status,
        'observacao': _encodeSessionNotes(
          visibleNotes:
              _string(projection['notes']) ?? _string(change.payload['notes']),
          operatorName: operatorName,
        ),
      },
      updatedAt: updatedAt,
    );
    await _markRemoteSynced(
      db,
      featureKey: _featureForEntity('cashSession'),
      localId: localId,
      localUuid: localUuid,
      remoteId: remoteId,
      createdAtIso: openedAt,
      updatedAtIso: updatedAt,
    );
  }

  Future<void> _applyCashMovement(
    DatabaseExecutor db,
    OperationalSyncPulledEvent change,
    Map<String, dynamic> projection,
  ) async {
    final remoteId = _requiredRemoteId(change, projection);
    final localUuid = _localUuid(change, projection, 'cash-movement:$remoteId');
    final sessionRemoteId = _string(projection['cashSessionId']);
    if (sessionRemoteId == null) {
      AppLogger.warn(
        '[OperationalSync] cash movement without remote session; preserving sync metadata only | remote_id=$remoteId',
      );
      final createdAt = _iso(projection['createdAt']) ?? change.occurredAtIso;
      await _markRemoteOnlySynced(
        db,
        featureKey: _featureForEntity('cashMovement'),
        remoteId: remoteId,
        localUuid: localUuid,
        createdAtIso: createdAt,
        updatedAtIso: createdAt,
      );
      return;
    }
    final sessionId = await _findLocalIdByRemote(
      db,
      _featureForEntity('cashSession'),
      sessionRemoteId,
    );
    if (sessionId == null) {
      throw StateError(
        'Sessao de caixa remota ainda nao existe localmente para movimento.',
      );
    }

    final createdAt = _iso(projection['createdAt']) ?? change.occurredAtIso;
    final paymentMethod =
        _string(projection['paymentMethod']) ??
        _string(change.payload['paymentMethod']);
    final description = _encodePaymentTaggedDescription(
      _string(projection['reason']) ??
          _string(projection['notes']) ??
          _string(change.payload['description']) ??
          _string(change.payload['notes']),
      paymentMethod: paymentMethod,
    );
    final localId = await _upsertByRemoteOrUuid(
      db,
      featureKey: _featureForEntity('cashMovement'),
      remoteId: remoteId,
      localUuid: localUuid,
      tableName: TableNames.caixaMovimentos,
      values: <String, Object?>{
        'uuid': localUuid,
        'sessao_id': sessionId,
        'tipo_movimento': _cashMovementType(_string(projection['type'])),
        'referencia_tipo':
            _string(projection['referenceType']) ??
            _string(change.payload['referenceType']),
        'referencia_id':
            _string(projection['referenceId']) ??
            _string(change.payload['referenceId']),
        'valor_centavos': _int(projection['amountCents']) ?? 0,
        'descricao': description,
        'criado_em': createdAt,
      },
      updatedAt: createdAt,
    );
    await _markRemoteSynced(
      db,
      featureKey: _featureForEntity('cashMovement'),
      localId: localId,
      localUuid: localUuid,
      remoteId: remoteId,
      createdAtIso: createdAt,
      updatedAtIso: createdAt,
    );
  }

  Future<void> _applyOperationalOrder(
    DatabaseExecutor db,
    OperationalSyncPulledEvent change,
    Map<String, dynamic> projection,
  ) async {
    final remoteId = _requiredRemoteId(change, projection);
    final localUuid = _localUuid(change, projection, 'order:$remoteId');
    final timestamps = _map(projection['timestamps']);
    final createdAt =
        _iso(timestamps['createdAt']) ??
        _iso(projection['createdAt']) ??
        change.occurredAtIso;
    final updatedAt =
        _iso(timestamps['updatedAt']) ??
        _iso(projection['updatedAt']) ??
        change.materializedAt?.toUtc().toIso8601String() ??
        createdAt;
    final status = _orderStatus(_string(projection['status']));
    final localId = await _upsertByRemoteOrUuid(
      db,
      featureKey: _featureForEntity('operationalOrder'),
      remoteId: remoteId,
      localUuid: localUuid,
      tableName: TableNames.pedidosOperacionais,
      values: <String, Object?>{
        'uuid': localUuid,
        'status': status,
        'atendimento_tipo': 'counter',
        'cliente_identificador': null,
        'telefone_cliente': null,
        'observacao': null,
        'ticket_status': 'pending',
        'ticket_tentativas': 0,
        'ticket_ultimo_erro': null,
        'ticket_ultima_tentativa_em': null,
        'ticket_enviado_em': null,
        'enviado_cozinha_em': null,
        'em_preparo_em': status == 'in_preparation' ? updatedAt : null,
        'pronto_em': status == 'ready' ? updatedAt : null,
        'entregue_em': status == 'delivered' ? updatedAt : null,
        'cancelado_em': status == 'canceled'
            ? _iso(timestamps['cancelledAt']) ?? updatedAt
            : null,
        'criado_em': createdAt,
        'atualizado_em': updatedAt,
        'fechado_em': _iso(timestamps['closedAt']),
      },
      updatedAt: updatedAt,
    );
    await _markRemoteSynced(
      db,
      featureKey: _featureForEntity('operationalOrder'),
      localId: localId,
      localUuid: localUuid,
      remoteId: remoteId,
      createdAtIso: createdAt,
      updatedAtIso: updatedAt,
    );
  }

  Future<void> _applyOperationalOrderItem(
    DatabaseExecutor db,
    OperationalSyncPulledEvent change,
    Map<String, dynamic> projection,
  ) async {
    final remoteId = _requiredRemoteId(change, projection);
    final orderRemoteId = _requiredString(
      projection['operationalOrderId'],
      'operationalOrderId',
    );
    final orderId = await _requireLocalIdByRemote(
      db,
      _featureForEntity('operationalOrder'),
      orderRemoteId,
      'Pedido remoto ainda nao existe localmente para item.',
    );
    final productId = await _resolveProductLocalId(db, projection);
    final productVariantId = await _resolveVariantLocalId(db, projection);
    final localUuid = _localUuid(change, projection, 'order-item:$remoteId');
    final nowIso =
        change.materializedAt?.toUtc().toIso8601String() ??
        change.occurredAtIso;
    final totals = _map(projection['totals']);
    final localId = await _upsertByRemoteOrUuid(
      db,
      featureKey: _featureForEntity('operationalOrderItem'),
      remoteId: remoteId,
      localUuid: localUuid,
      tableName: TableNames.pedidosOperacionaisItens,
      values: <String, Object?>{
        'uuid': localUuid,
        'pedido_operacional_id': orderId,
        'produto_id': productId,
        'produto_variante_id': productVariantId,
        'nome_produto_snapshot':
            _string(projection['description']) ?? 'Produto',
        'sku_variante_snapshot': null,
        'cor_variante_snapshot': null,
        'tamanho_variante_snapshot': null,
        'quantidade_mil': _int(projection['quantityMil']) ?? 0,
        'valor_unitario_centavos': _int(totals['unitPriceCents']) ?? 0,
        'subtotal_centavos': _int(totals['totalCents']) ?? 0,
        'observacao': null,
        'criado_em': nowIso,
        'atualizado_em': nowIso,
      },
      updatedAt: nowIso,
    );
    await _markRemoteSynced(
      db,
      featureKey: _featureForEntity('operationalOrderItem'),
      localId: localId,
      localUuid: localUuid,
      remoteId: remoteId,
      createdAtIso: nowIso,
      updatedAtIso: nowIso,
    );
  }

  Future<void> _applySale(
    DatabaseExecutor db,
    OperationalSyncPulledEvent change,
    Map<String, dynamic> projection,
  ) async {
    final remoteId = _requiredRemoteId(change, projection);
    final localUuid = _localUuid(change, projection, 'sale:$remoteId');
    final totals = _map(projection['total']);
    final soldAt = _iso(projection['soldAt']) ?? change.occurredAtIso;
    final createdAt = _iso(projection['createdAt']) ?? soldAt;
    final existingLocalId =
        await _findLocalIdByRemote(db, _featureForEntity('sale'), remoteId) ??
        await _findIdByUuid(db, TableNames.vendas, localUuid);
    final existingRows = existingLocalId == null
        ? const <Map<String, Object?>>[]
        : await db.query(
            TableNames.vendas,
            columns: const [
              'status',
              'tipo_venda',
              'valor_final_centavos',
              'valor_recebido_imediato_centavos',
              'haver_utilizado_centavos',
              'haver_gerado_centavos',
              'cliente_id',
              'customer_assignment_revision',
              'seller_remote_user_id',
            ],
            where: 'id = ?',
            whereArgs: [existingLocalId],
            limit: 1,
          );
    final existingRow = existingRows.isEmpty ? null : existingRows.first;
    final incomingRevision =
        _int(projection['customerAssignmentRevision']) ?? 0;
    final existingRevision =
        _int(existingRow?['customer_assignment_revision']) ?? 0;
    int? saleClientId = existingRow?['cliente_id'] as int?;
    if (projection.containsKey('customerId') &&
        incomingRevision >= existingRevision) {
      saleClientId = await _assignmentCustomerId(
        db,
        projection['customerId'],
        _map(projection['fiadoNote'])['customerUuid'],
      );
    }
    final finalAmountCents =
        _int(totals['totalAmountCents']) ??
        _int(projection['totalCents']) ??
        _int(change.payload['finalCents']) ??
        _int(change.payload['totalCents']) ??
        _int(change.payload['amountCents']) ??
        0;
    final cancellation = _map(projection['fiadoCancellation']);
    final isFiadoCancellation =
        cancellation.isNotEmpty && projection['status'] == 'canceled';
    if (projection.containsKey('fiadoNote') &&
        existingRow?['status'] == 'cancelada' &&
        !isFiadoCancellation) {
      final verified = await db.rawQuery(
        'SELECT l.id FROM ${TableNames.fiadoLancamentos} l JOIN ${TableNames.fiado} f ON f.id=l.fiado_id '
        "WHERE f.venda_id=? AND f.uuid=? AND l.tipo_lancamento='cancelamento' AND l.confirmed_by_pull=1",
        [existingLocalId, _map(projection['fiadoNote'])['localUuid']],
      );
      if (verified.isNotEmpty) return;
    }
    if (projection.containsKey('fiadoNote') &&
        existingRow != null &&
        (existingRow['status'] != 'ativa' &&
                !(isFiadoCancellation &&
                    existingRow['status'] == 'cancelada') ||
            existingRow['tipo_venda'] != 'fiado' ||
            existingRow['cliente_id'] != saleClientId ||
            existingRow['valor_final_centavos'] != finalAmountCents)) {
      throw StateError('A venda local diverge da abertura de fiado.');
    }
    final subtotalCents =
        _int(totals['subtotalCents']) ??
        _int(projection['subtotalCents']) ??
        _int(change.payload['subtotalCents']) ??
        _int(change.payload['itemsTotalCents']) ??
        finalAmountCents;
    final discountCents =
        _int(totals['discountCents']) ??
        _int(projection['discountCents']) ??
        _int(change.payload['discountCents']) ??
        0;
    final surchargeCents =
        _int(totals['surchargeCents']) ??
        _int(projection['surchargeCents']) ??
        _int(change.payload['surchargeCents']) ??
        0;
    final saleType = _saleType(
      _string(projection['saleType']) ??
          _string(change.payload['saleType']) ??
          _string(change.payload['paymentType']),
    );
    final paymentMethod = _paymentMethod(
      _string(projection['paymentMethod']) ??
          _string(change.payload['paymentMethod']),
    );
    final creditUsedCents =
        _int(projection['creditUsedCents']) ??
        _int(change.payload['creditUsedCents']) ??
        _int(change.payload['customerCreditUsedCents']) ??
        _int(existingRow?['haver_utilizado_centavos']) ??
        0;
    final creditGeneratedCents =
        _int(projection['creditGeneratedCents']) ??
        _int(change.payload['creditGeneratedCents']) ??
        _int(change.payload['changeLeftAsCreditCents']) ??
        _int(existingRow?['haver_gerado_centavos']) ??
        0;
    final immediateReceivedCents =
        _explicitImmediateReceivedCents(change, projection) ??
        _int(existingRow?['valor_recebido_imediato_centavos']) ??
        0;
    final localId = await _upsertByRemoteOrUuid(
      db,
      featureKey: _featureForEntity('sale'),
      remoteId: remoteId,
      localUuid: localUuid,
      tableName: TableNames.vendas,
      values: <String, Object?>{
        'uuid': localUuid,
        'cliente_id': saleClientId,
        'customer_assignment_revision': incomingRevision > existingRevision
            ? incomingRevision
            : existingRevision,
        'seller_remote_user_id':
            _string(projection['sellerUserId']) ??
            existingRow?['seller_remote_user_id'],
        'tipo_venda': saleType,
        'forma_pagamento': paymentMethod,
        'status': _saleStatus(_string(projection['status'])),
        'desconto_centavos': discountCents,
        'acrescimo_centavos': surchargeCents,
        'valor_total_centavos': subtotalCents,
        'valor_final_centavos': finalAmountCents,
        'haver_utilizado_centavos': creditUsedCents,
        'haver_gerado_centavos': creditGeneratedCents,
        'valor_recebido_imediato_centavos': immediateReceivedCents,
        'numero_cupom':
            _string(projection['receiptNumber']) ??
            _string(change.payload['receiptNumber']) ??
            remoteId,
        'data_venda': soldAt,
        'usuario_id': null,
        'observacao': null,
        'cancelada_em':
            _saleStatus(_string(projection['status'])) == 'cancelada'
            ? (_iso(cancellation['occurredAt']) ??
                  _iso(projection['canceledAt']) ??
                  change.materializedAt?.toUtc().toIso8601String() ??
                  createdAt)
            : null,
        'venda_origem_id': null,
      },
      updatedAt: createdAt,
    );
    await _markRemoteSynced(
      db,
      featureKey: _featureForEntity('sale'),
      localId: localId,
      localUuid: localUuid,
      remoteId: remoteId,
      createdAtIso: createdAt,
      updatedAtIso: createdAt,
    );
    if (projection.containsKey('fiadoNote')) {
      final note = _map(projection['fiadoNote']);
      if (_companyRemoteId == null ||
          note['companyId'] != _companyRemoteId ||
          projection['companyId'] != _companyRemoteId ||
          note['version'] != 1 ||
          note['saleUuid'] != localUuid ||
          saleType != 'fiado' ||
          (projection['status'] != 'active' && !isFiadoCancellation) ||
          localId <= 0 ||
          saleClientId == null ||
          note['originalCents'] is! int ||
          note['originalCents'] != finalAmountCents ||
          finalAmountCents < 0) {
        throw StateError('A abertura do fiado diverge da venda.');
      }
      final actual = (await db.query(
        TableNames.vendas,
        columns: ['uuid'],
        where: 'id=?',
        whereArgs: [localId],
      )).single['uuid'];
      if (actual != localUuid) {
        if (actual != projection['materializedSaleUuid'] ||
            await _findIdByUuid(db, TableNames.vendas, localUuid) != null) {
          throw StateError('Identidade da venda local requer conferência.');
        }
        await db.update(
          TableNames.vendas,
          {'uuid': localUuid},
          where: 'id=?',
          whereArgs: [localId],
        );
      }
      await _applyFiadoOpening(db, note, localId, saleClientId);
      if (isFiadoCancellation) {
        await _applyFiadoCancellation(db, note, cancellation, localId);
      } else if (note['confirmedOpenCents'] != null ||
          note['confirmedLedgerRevision'] != null) {
        final noteId = await _findIdByUuid(
          db,
          TableNames.fiado,
          note['localUuid'] as String,
        );
        await refreshFiadoEstimate(
          db,
          noteId!,
          createdAt,
          central: note['confirmedOpenCents'],
          revision: note['confirmedLedgerRevision'] as int?,
        );
      }
    }
  }

  Future<void> _applyFiadoCancellation(
    DatabaseExecutor db,
    Map<String, dynamic> note,
    Map<String, dynamic> cancellation,
    int saleId,
  ) async {
    final uuid = _requiredString(cancellation['uuid'], 'cancellation uuid');
    final at = _requiredString(
      cancellation['occurredAt'],
      'cancellation occurredAt',
    );
    final account = (await db.query(
      TableNames.fiado,
      where: 'venda_id = ?',
      whereArgs: [saleId],
    )).single;
    final prior = await db.query(
      TableNames.fiadoLancamentos,
      where: 'uuid = ?',
      whereArgs: [uuid],
    );
    if (prior.isNotEmpty &&
        prior.single['fiado_id'] == account['id'] &&
        prior.single['tipo_lancamento'] == 'cancelamento' &&
        account['status'] == 'cancelado') {
      return;
    }
    if (prior.isNotEmpty ||
        account['status'] == 'cancelado' ||
        account['uuid'] != note['localUuid']) {
      throw StateError('Cancelamento diverge do histórico local.');
    }
    final open = account['valor_aberto_centavos'] as int;
    final customer = account['cliente_id'];
    final updated = await db.rawUpdate(
      'UPDATE ${TableNames.clientes} SET saldo_devedor_centavos = saldo_devedor_centavos - ? '
      'WHERE id = ? AND saldo_devedor_centavos >= ?',
      [open, customer, open],
    );
    if (updated != 1) throw StateError('Saldo do cliente exige conferência.');
    await db.insert(TableNames.fiadoLancamentos, {
      'uuid': uuid,
      'fiado_id': account['id'],
      'cliente_id': customer,
      'tipo_lancamento': 'cancelamento',
      'valor_centavos': note['originalCents'],
      'data_lancamento': at,
      'observacao': 'Venda cancelada na conciliação central.',
      'confirmed_by_pull': 1,
    });
    await db.update(
      TableNames.fiado,
      {
        'status': 'cancelado',
        'valor_aberto_centavos': 0,
        'confirmed_open_cents': null,
        'atualizado_em': at,
        'quitado_em': null,
      },
      where: 'id = ?',
      whereArgs: [account['id']],
    );
  }

  Future<void> _applyFiadoOpening(
    DatabaseExecutor db,
    Map<String, dynamic> note,
    int saleId,
    int customerId,
  ) async {
    String field(String name) {
      final value = note[name];
      if (value is! String || value.trim().isEmpty) {
        throw StateError('Nota sem $name.');
      }
      return value;
    }

    final uuid = field('localUuid');
    final opening = field('openingUuid');
    final due = BusinessTime.dateOnly(
      BusinessTime.parseDateOnly(field('dueAt')),
    );
    final opened = BusinessTime.parseInstant(
      field('openedAt'),
    ).toIso8601String();
    final original = note['originalCents'] as int;
    final customer = await db.query(
      TableNames.clientes,
      where: 'id = ? AND uuid = ?',
      whereArgs: [customerId, field('customerUuid')],
    );
    if (customer.isEmpty ||
        DateTime.tryParse(due) == null ||
        DateTime.tryParse(opened) == null) {
      throw StateError('Cliente ou datas da abertura não conferem.');
    }
    final prior = await db.query(
      TableNames.fiado,
      where: 'uuid = ? OR venda_id = ?',
      whereArgs: [uuid, saleId],
    );
    if (prior.isNotEmpty) {
      final row = prior.single;
      final entries = await db.query(
        TableNames.fiadoLancamentos,
        where: "fiado_id = ? AND tipo_lancamento = 'abertura'",
        whereArgs: [row['id']],
      );
      if (row['uuid'] != uuid ||
          row['venda_id'] != saleId ||
          row['cliente_id'] != customerId ||
          row['valor_original_centavos'] != original ||
          BusinessTime.dateOnly(
                BusinessTime.parseDateOnly(row['vencimento'] as String),
              ) !=
              due ||
          BusinessTime.parseInstant(
                row['criado_em'] as String,
              ).toIso8601String() !=
              opened ||
          entries.length != 1 ||
          entries.single['uuid'] != opening ||
          entries.single['valor_centavos'] != original ||
          entries.single['cliente_id'] != customerId) {
        throw StateError('A abertura remota diverge do histórico local.');
      }
      return;
    }
    if (await _findIdByUuid(db, TableNames.fiadoLancamentos, opening) != null) {
      throw StateError('Identidade da abertura já usada em outro lançamento.');
    }
    final id = await db.insert(TableNames.fiado, {
      'uuid': uuid,
      'venda_id': saleId,
      'cliente_id': customerId,
      'valor_original_centavos': original,
      'valor_aberto_centavos': original,
      'status': 'pendente',
      'vencimento': due,
      'criado_em': opened,
      'atualizado_em': opened,
    });
    await db.insert(TableNames.fiadoLancamentos, {
      'uuid': opening,
      'fiado_id': id,
      'cliente_id': customerId,
      'tipo_lancamento': 'abertura',
      'valor_centavos': original,
      'data_lancamento': opened,
    });
    await db.rawUpdate(
      'UPDATE ${TableNames.clientes} SET saldo_devedor_centavos = saldo_devedor_centavos + ? WHERE id = ?',
      [original, customerId],
    );
  }

  Future<int?> _assignmentCustomerId(
    DatabaseExecutor db,
    Object? remoteId,
    Object? uuid,
  ) async {
    if (remoteId == null && uuid == null) return null;
    final rows = await db.rawQuery(
      '''SELECT c.id FROM ${TableNames.clientes} c
      LEFT JOIN ${TableNames.syncRegistros} s ON s.feature_key=? AND s.local_id=c.id
      WHERE (? IS NOT NULL AND s.remote_id=?) OR (? IS NOT NULL AND c.uuid=?) LIMIT 1''',
      [SyncFeatureKeys.customers, remoteId, remoteId, uuid, uuid],
    );
    if (rows.isEmpty) {
      throw StateError('Cliente remoto ainda não disponível no cache local.');
    }
    return rows.single['id'] as int;
  }

  Future<void> _applySaleCustomerAssignment(
    DatabaseExecutor db,
    Map<String, dynamic> projection,
  ) async {
    final rows = await db.query(
      TableNames.vendas,
      where: 'uuid=?',
      whereArgs: [projection['saleUuid']],
      limit: 1,
    );
    if (rows.isEmpty) {
      throw StateError('Venda da associação ainda não disponível localmente.');
    }
    final revision = _int(projection['revision']);
    if (revision == null ||
        revision < (rows.single['customer_assignment_revision'] as int)) {
      return;
    }
    final customer = await _assignmentCustomerId(
      db,
      projection['customerServerId'],
      projection['customerUuid'],
    );
    await db.update(
      TableNames.vendas,
      {
        'cliente_id': customer,
        'customer_assignment_revision': revision,
        if (projection['locked'] == true) 'customer_assignment_locked': 1,
      },
      where: 'id=?',
      whereArgs: [rows.single['id']],
    );
  }

  Future<void> _applySaleItem(
    DatabaseExecutor db,
    OperationalSyncPulledEvent change,
    Map<String, dynamic> projection,
  ) async {
    final remoteId = _requiredRemoteId(change, projection);
    final saleRemoteId = _requiredString(projection['saleId'], 'saleId');
    final saleId = await _requireLocalIdByRemote(
      db,
      _featureForEntity('sale'),
      saleRemoteId,
      'Venda remota ainda nao existe localmente para item.',
    );
    final productId = await _resolveProductLocalId(db, projection);
    final productVariantId = await _resolveVariantLocalId(db, projection);
    final localUuid = _localUuid(change, projection, 'sale-item:$remoteId');
    final totals = _map(projection['totals']);
    final nowIso =
        change.materializedAt?.toUtc().toIso8601String() ??
        change.occurredAtIso;
    final totalPriceCents =
        _int(totals['totalPriceCents']) ?? _int(totals['totalCents']) ?? 0;
    final localId = await _upsertByRemoteOrUuid(
      db,
      featureKey: _featureForEntity('saleItem'),
      remoteId: remoteId,
      localUuid: localUuid,
      tableName: TableNames.itensVenda,
      values: <String, Object?>{
        'uuid': localUuid,
        'venda_id': saleId,
        'produto_id': productId,
        'produto_variante_id': productVariantId,
        'nome_produto_snapshot':
            _string(projection['description']) ?? 'Produto',
        'sku_variante_snapshot': null,
        'cor_variante_snapshot': null,
        'tamanho_variante_snapshot': null,
        'quantidade_mil': _int(projection['quantityMil']) ?? 0,
        'valor_unitario_centavos': _int(totals['unitPriceCents']) ?? 0,
        'subtotal_centavos': totalPriceCents,
        'custo_unitario_centavos': 0,
        'custo_total_centavos': _int(totals['totalCostCents']) ?? 0,
        'unidade_medida_snapshot': 'un',
        'tipo_produto_snapshot': 'unidade',
        'observacao_item_snapshot': null,
      },
      updatedAt: nowIso,
    );
    await _markRemoteSynced(
      db,
      featureKey: _featureForEntity('saleItem'),
      localId: localId,
      localUuid: localUuid,
      remoteId: remoteId,
      createdAtIso: nowIso,
      updatedAtIso: nowIso,
    );
  }

  Future<void> _applyPayment(
    DatabaseExecutor db,
    OperationalSyncPulledEvent change,
    Map<String, dynamic> projection,
  ) async {
    final remoteId = _requiredRemoteId(change, projection);
    final saleRemoteId = _string(projection['saleId']);
    final saleId = saleRemoteId == null
        ? null
        : await _findLocalIdByRemote(
            db,
            _featureForEntity('sale'),
            saleRemoteId,
          );
    final amountCents =
        _int(projection['amountCents']) ??
        _int(change.payload['amountCents']) ??
        0;
    final paymentMethod =
        _string(projection['method']) ??
        _string(projection['paymentMethod']) ??
        _string(change.payload['paymentMethod']) ??
        _string(change.payload['paymentType']);
    if (saleId != null) {
      await db.update(
        TableNames.vendas,
        {'valor_recebido_imediato_centavos': amountCents},
        where: 'id = ?',
        whereArgs: [saleId],
      );
    }
    final sessionId = await _findCurrentCashSessionId(db);
    final createdAt = _iso(projection['createdAt']) ?? change.occurredAtIso;
    if (sessionId == null) {
      await _markRemoteSynced(
        db,
        featureKey: _featureForEntity('payment'),
        localId: 0,
        localUuid: _localUuid(change, projection, 'payment:$remoteId'),
        remoteId: remoteId,
        createdAtIso: createdAt,
        updatedAtIso: createdAt,
      );
      return;
    }

    final localUuid = _localUuid(change, projection, 'payment:$remoteId');
    final localId = await _upsertByRemoteOrUuid(
      db,
      featureKey: _featureForEntity('payment'),
      remoteId: remoteId,
      localUuid: localUuid,
      tableName: TableNames.caixaMovimentos,
      values: <String, Object?>{
        'uuid': localUuid,
        'sessao_id': sessionId,
        'tipo_movimento': saleId == null ? 'recebimento_fiado' : 'venda',
        'referencia_tipo': saleId == null ? null : 'venda',
        'referencia_id': saleId,
        'valor_centavos': amountCents,
        'descricao': _encodePaymentTaggedDescription(
          _string(change.payload['description']) ??
              _string(projection['notes']) ??
              _string(projection['method']) ??
              _string(projection['paymentMethod']) ??
              'Pagamento recebido',
          paymentMethod: paymentMethod,
        ),
        'criado_em': createdAt,
      },
      updatedAt: createdAt,
    );
    await _markRemoteSynced(
      db,
      featureKey: _featureForEntity('payment'),
      localId: localId,
      localUuid: localUuid,
      remoteId: remoteId,
      createdAtIso: createdAt,
      updatedAtIso: createdAt,
    );
  }

  Future<void> _applyReceipt(
    DatabaseExecutor db,
    OperationalSyncPulledEvent change,
    Map<String, dynamic> projection,
  ) async {
    final remoteId = _requiredRemoteId(change, projection);
    final saleRemoteId = _requiredString(projection['saleId'], 'saleId');
    final saleId = await _requireLocalIdByRemote(
      db,
      _featureForEntity('sale'),
      saleRemoteId,
      'Venda remota ainda nao existe localmente para recibo.',
    );
    final emittedAt = _iso(projection['emittedAt']) ?? change.occurredAtIso;
    await db.update(
      TableNames.vendas,
      {'numero_cupom': _string(projection['receiptNumber']) ?? remoteId},
      where: 'id = ?',
      whereArgs: [saleId],
    );
    await _markRemoteSynced(
      db,
      featureKey: _featureForEntity('receipt'),
      localId: saleId,
      localUuid: _string(projection['receiptNumber']) ?? 'receipt:$remoteId',
      remoteId: remoteId,
      createdAtIso: emittedAt,
      updatedAtIso: emittedAt,
    );
  }

  Future<void> _applyStockReservation(
    DatabaseExecutor db,
    OperationalSyncPulledEvent change,
    Map<String, dynamic> projection,
  ) async {
    final remoteId = _requiredRemoteId(change, projection);
    final localUuid = _localUuid(change, projection, 'reservation:$remoteId');
    final existingLocalId = await _findLocalIdByRemote(
      db,
      _featureForEntity('stockReservation'),
      remoteId,
    );
    if (existingLocalId != null) {
      await db.update(
        TableNames.estoqueReservas,
        {
          'status': _stockReservationStatus(_string(projection['status'])),
          'quantidade_mil': _int(projection['quantityMil']) ?? 0,
          'atualizado_em':
              change.materializedAt?.toUtc().toIso8601String() ??
              change.occurredAtIso,
        },
        where: 'id = ?',
        whereArgs: [existingLocalId],
      );
      return;
    }

    AppLogger.warn(
      '[OperationalSync] stock_reservation_projection_deferred '
      'eventId=${change.eventId} remoteId=$remoteId reason=missing_order_refs',
    );
    await _markRemoteSynced(
      db,
      featureKey: _featureForEntity('stockReservation'),
      localId: 0,
      localUuid: localUuid,
      remoteId: remoteId,
      createdAtIso: change.occurredAtIso,
      updatedAtIso:
          change.materializedAt?.toUtc().toIso8601String() ??
          change.occurredAtIso,
    );
  }

  Future<void> _applyStockDeduction(
    DatabaseExecutor db,
    OperationalSyncPulledEvent change,
    Map<String, dynamic> projection,
  ) async {
    final remoteId = _requiredRemoteId(change, projection);
    final featureKey = _featureForEntity('stockDeduction');
    final existing = await _findLocalIdByRemote(db, featureKey, remoteId);
    if (existing != null) {
      return;
    }

    final productId = await _resolveProductLocalId(db, projection);
    final productVariantId = await _resolveVariantLocalId(db, projection);
    final quantityMil = _int(projection['quantityMil']) ?? 0;
    if (quantityMil <= 0) {
      return;
    }

    final stockBeforeMil = await _readStockMil(
      db,
      productId: productId,
      productVariantId: productVariantId,
    );
    final stockAfterMil = stockBeforeMil - quantityMil;
    await _writeStockMil(
      db,
      productId: productId,
      productVariantId: productVariantId,
      stockMil: stockAfterMil,
    );

    final localUuid = _localUuid(change, projection, 'deduction:$remoteId');
    final nowIso =
        change.materializedAt?.toUtc().toIso8601String() ??
        change.occurredAtIso;
    await _insertInventoryMovementIfAvailable(
      db,
      uuid: localUuid,
      productId: productId,
      productVariantId: productVariantId,
      quantityDeltaMil: -quantityMil,
      stockBeforeMil: stockBeforeMil,
      stockAfterMil: stockAfterMil,
      remoteSaleId: _string(projection['saleId']),
      createdAt: nowIso,
    );
    await _markRemoteSynced(
      db,
      featureKey: featureKey,
      localId: productVariantId ?? productId,
      localUuid: localUuid,
      remoteId: remoteId,
      createdAtIso: nowIso,
      updatedAtIso: nowIso,
    );
  }

  Future<int> _upsertByRemoteOrUuid(
    DatabaseExecutor db, {
    required String featureKey,
    required String remoteId,
    required String localUuid,
    required String tableName,
    required Map<String, Object?> values,
    required String updatedAt,
  }) async {
    final localId =
        await _findLocalIdByRemote(db, featureKey, remoteId) ??
        await _findIdByUuid(db, tableName, localUuid);
    if (localId == null || localId <= 0) {
      return db.insert(
        tableName,
        values,
        conflictAlgorithm: ConflictAlgorithm.ignore,
      );
    }
    final updateValues = Map<String, Object?>.of(values)..remove('uuid');
    await db.update(
      tableName,
      updateValues,
      where: 'id = ?',
      whereArgs: [localId],
    );
    return localId;
  }

  Future<void> _markRemoteSynced(
    DatabaseExecutor db, {
    required String featureKey,
    required int localId,
    required String localUuid,
    required String remoteId,
    required String createdAtIso,
    required String updatedAtIso,
  }) async {
    if (localId <= 0) {
      await _markRemoteOnlySynced(
        db,
        featureKey: featureKey,
        remoteId: remoteId,
        localUuid: localUuid,
        createdAtIso: createdAtIso,
        updatedAtIso: updatedAtIso,
      );
      return;
    }
    await _syncMetadataRepository.saveExplicit(
      db,
      featureKey: featureKey,
      localId: localId,
      localUuid: localUuid,
      remoteId: remoteId,
      status: SyncStatus.synced,
      origin: RecordOrigin.remote,
      createdAt: DateTime.tryParse(createdAtIso) ?? DateTime.now(),
      updatedAt: DateTime.tryParse(updatedAtIso) ?? DateTime.now(),
      lastSyncedAt: DateTime.now(),
    );
  }

  Future<void> _markRemoteOnlySynced(
    DatabaseExecutor db, {
    required String featureKey,
    required String localUuid,
    required String remoteId,
    required String createdAtIso,
    required String updatedAtIso,
  }) async {
    final nowIso = DateTime.now().toUtc().toIso8601String();
    final existing = await _syncMetadataRepository.findByRemoteId(
      db,
      featureKey: featureKey,
      remoteId: remoteId,
    );
    final values = <String, Object?>{
      'feature_key': featureKey,
      'local_id': null,
      'local_uuid': localUuid,
      'remote_id': remoteId,
      'sync_status': SyncStatus.synced.storageValue,
      'origin': recordOriginToStorage(RecordOrigin.remote),
      'created_at': createdAtIso,
      'updated_at': updatedAtIso,
      'last_synced_at': nowIso,
      'last_error': null,
      'last_error_type': null,
      'last_error_at': null,
    };
    if (existing == null) {
      await db.insert(TableNames.syncRegistros, values);
      return;
    }
    await db.update(
      TableNames.syncRegistros,
      values,
      where: 'feature_key = ? AND remote_id = ?',
      whereArgs: [featureKey, remoteId],
    );
  }

  Future<int?> _findIdByUuid(
    DatabaseExecutor db,
    String tableName,
    String uuid,
  ) async {
    final rows = await db.query(
      tableName,
      columns: const ['id'],
      where: 'uuid = ?',
      whereArgs: [uuid],
      limit: 1,
    );
    return rows.isEmpty ? null : rows.first['id'] as int?;
  }

  Future<int?> _findLocalIdByRemote(
    DatabaseExecutor db,
    String featureKey,
    String remoteId,
  ) async {
    final metadata = await _syncMetadataRepository.findByRemoteId(
      db,
      featureKey: featureKey,
      remoteId: remoteId,
    );
    return metadata?.identity.localId;
  }

  Future<int> _requireLocalIdByRemote(
    DatabaseExecutor db,
    String featureKey,
    String remoteId,
    String message,
  ) async {
    final localId = await _findLocalIdByRemote(db, featureKey, remoteId);
    if (localId == null || localId <= 0) {
      throw StateError(message);
    }
    return localId;
  }

  Future<int> _resolveProductLocalId(
    DatabaseExecutor db,
    Map<String, dynamic> projection,
  ) async {
    final remoteId = _requiredString(projection['productId'], 'productId');
    return _requireLocalIdByRemote(
      db,
      SyncFeatureKeys.products,
      remoteId,
      'Produto remoto ainda nao existe no catalogo local.',
    );
  }

  Future<int?> _resolveVariantLocalId(
    DatabaseExecutor db,
    Map<String, dynamic> projection,
  ) async {
    final remoteId = _string(projection['productVariantId']);
    if (remoteId == null) {
      return null;
    }
    final rows = await db.query(
      TableNames.produtoVariantes,
      columns: const ['id'],
      where: 'remote_id = ?',
      whereArgs: [remoteId],
      limit: 1,
    );
    if (rows.isEmpty) {
      throw StateError('Variante remota ainda nao existe no catalogo local.');
    }
    return rows.first['id'] as int?;
  }

  Future<int?> _findCurrentCashSessionId(DatabaseExecutor db) async =>
      (await CashDatabaseSupport.getOpenSessionRow(db))?['id'] as int?;

  Future<int> _readStockMil(
    DatabaseExecutor db, {
    required int productId,
    required int? productVariantId,
  }) async {
    final rows = productVariantId == null
        ? await db.query(
            TableNames.produtos,
            columns: const ['estoque_mil'],
            where: 'id = ?',
            whereArgs: [productId],
            limit: 1,
          )
        : await db.query(
            TableNames.produtoVariantes,
            columns: const ['estoque_mil'],
            where: 'id = ?',
            whereArgs: [productVariantId],
            limit: 1,
          );
    if (rows.isEmpty) {
      throw StateError('Produto de estoque nao encontrado localmente.');
    }
    return rows.first['estoque_mil'] as int? ?? 0;
  }

  Future<void> _writeStockMil(
    DatabaseExecutor db, {
    required int productId,
    required int? productVariantId,
    required int stockMil,
  }) {
    if (productVariantId == null) {
      return db.update(
        TableNames.produtos,
        {
          'estoque_mil': stockMil,
          'atualizado_em': DateTime.now().toUtc().toIso8601String(),
        },
        where: 'id = ?',
        whereArgs: [productId],
      );
    }
    return db.update(
      TableNames.produtoVariantes,
      {
        'estoque_mil': stockMil,
        'atualizado_em': DateTime.now().toUtc().toIso8601String(),
      },
      where: 'id = ?',
      whereArgs: [productVariantId],
    );
  }

  Future<void> _insertInventoryMovementIfAvailable(
    DatabaseExecutor db, {
    required String uuid,
    required int productId,
    required int? productVariantId,
    required int quantityDeltaMil,
    required int stockBeforeMil,
    required int stockAfterMil,
    required String? remoteSaleId,
    required String createdAt,
  }) async {
    if (!await _tableExists(db, TableNames.inventoryMovements)) {
      return;
    }
    await db.insert(TableNames.inventoryMovements, {
      'uuid': uuid,
      'product_id': productId,
      'product_variant_id': productVariantId,
      'movement_type': 'sale_out',
      'quantity_delta_mil': quantityDeltaMil,
      'stock_before_mil': stockBeforeMil,
      'stock_after_mil': stockAfterMil,
      'reference_type': 'sale',
      'reference_id': remoteSaleId == null ? null : 0,
      'reason': null,
      'notes': 'Baixa aplicada pela sincronizacao operacional.',
      'created_at': createdAt,
      'updated_at': createdAt,
    }, conflictAlgorithm: ConflictAlgorithm.ignore);
  }

  Future<bool> _tableExists(DatabaseExecutor db, String tableName) async {
    final rows = await db.rawQuery(
      "SELECT name FROM sqlite_master WHERE type = 'table' AND name = ? LIMIT 1",
      [tableName],
    );
    return rows.isNotEmpty;
  }

  void _assertSameCompany(Map<String, dynamic> projection) {
    final projectionCompanyId = _string(projection['companyId']);
    if (_companyRemoteId == null || projectionCompanyId == null) {
      return;
    }
    if (projectionCompanyId != _companyRemoteId) {
      throw StateError('Projection de outra empresa bloqueada.');
    }
  }

  bool _isPdvLocalFirstEntity(String entity) {
    return OperationalSyncPolicy.isLocalFirstEntity(entity) &&
        !OperationalSyncPolicy.blockedServerFirstEntities.contains(entity);
  }

  String _requiredRemoteId(
    OperationalSyncPulledEvent change,
    Map<String, dynamic> projection,
  ) {
    return _string(projection['entityServerId']) ??
        _string(projection['id']) ??
        change.entityServerId ??
        (throw StateError('Change sem entityServerId remoto.'));
  }

  String _localUuid(
    OperationalSyncPulledEvent change,
    Map<String, dynamic> projection,
    String fallback,
  ) {
    return _clean(_string(projection['localUuid'])) ??
        _clean(change.entityLocalId) ??
        _stableUuid(fallback);
  }

  String _requiredString(Object? value, String field) {
    final string = _string(value);
    if (string == null) {
      throw StateError('Projection sem $field remoto.');
    }
    return string;
  }

  String _stableUuid(String value) {
    return 'remote:${value.trim().replaceAll(RegExp(r'[^a-zA-Z0-9:_-]+'), '_')}';
  }

  String _featureForEntity(String entity) {
    switch (entity) {
      case 'cashSession':
        return 'cash_sessions';
      case 'cashMovement':
        return SyncFeatureKeys.cashEvents;
      case 'operationalOrder':
        return 'operational_orders';
      case 'operationalOrderItem':
        return 'operational_order_items';
      case 'sale':
        return SyncFeatureKeys.sales;
      case 'saleItem':
        return 'sale_items';
      case 'payment':
        return SyncFeatureKeys.financialEvents;
      case 'receipt':
        return 'receipts';
      case 'stockReservation':
        return 'stock_reservations';
      case 'stockDeduction':
        return 'stock_deductions';
      default:
        return entity;
    }
  }

  String _cashSessionStatus(String? status) {
    return switch (status) {
      'closed' || 'fechado' => 'fechado',
      _ => 'aberto',
    };
  }

  String _cashMovementType(String? type) {
    return switch (type) {
      'saida' || 'retirada' || 'withdrawal' || 'sangria' => 'sangria',
      'fiado_pagamento' || 'recebimento_fiado' => 'recebimento_fiado',
      'venda' || 'sale' => 'venda',
      'cancelamento' || 'cancellation' => 'cancelamento',
      _ => 'suprimento',
    };
  }

  String _orderStatus(String? status) {
    return switch (status) {
      'open' => 'open',
      'in_preparation' => 'in_preparation',
      'ready' => 'ready',
      'delivered' => 'delivered',
      'canceled' || 'cancelled' => 'canceled',
      _ => 'draft',
    };
  }

  String _saleStatus(String? status) {
    return switch (status) {
      'canceled' || 'cancelled' || 'cancelada' => 'cancelada',
      _ => 'ativa',
    };
  }

  String _saleType(String? value) {
    return switch (value) {
      'fiado' => 'fiado',
      _ => 'vista',
    };
  }

  String _paymentMethod(String? value) {
    return switch (value) {
      'pix' => 'pix',
      'cartao' || 'card' => 'cartao',
      'fiado' => 'fiado',
      _ => 'dinheiro',
    };
  }

  int? _explicitImmediateReceivedCents(
    OperationalSyncPulledEvent change,
    Map<String, dynamic> projection,
  ) {
    return _int(projection['immediateReceivedCents']) ??
        _int(projection['receivedCents']) ??
        _int(projection['amountReceivedCents']) ??
        _int(change.payload['immediateReceivedCents']) ??
        _int(change.payload['receivedCents']) ??
        _int(change.payload['amountReceivedCents']);
  }

  String? _encodePaymentTaggedDescription(
    String? description, {
    required String? paymentMethod,
  }) {
    final cleanedDescription = _clean(description);
    final cleanedPaymentMethod = _clean(paymentMethod);
    if (cleanedDescription == null && cleanedPaymentMethod == null) {
      return null;
    }
    if (cleanedPaymentMethod == null) {
      return cleanedDescription;
    }
    return '[pm:$cleanedPaymentMethod] ${cleanedDescription ?? ''}'.trim();
  }

  String? _encodeSessionNotes({String? visibleNotes, String? operatorName}) {
    final cleanedVisibleNotes = _clean(visibleNotes);
    final cleanedOperatorName = _clean(operatorName);
    final lines = <String>[];
    if (cleanedVisibleNotes != null) {
      lines.add(cleanedVisibleNotes);
    }
    if (cleanedOperatorName != null) {
      lines.add(
        '$_cashSessionMetadataPrefix${jsonEncode(<String, String>{'operatorName': cleanedOperatorName})}',
      );
    }
    if (lines.isEmpty) {
      return null;
    }
    return lines.join('\n');
  }

  String _stockReservationStatus(String? status) {
    return switch (status) {
      'released' => 'released',
      'converted' => 'converted',
      _ => 'active',
    };
  }

  Map<String, dynamic> _map(Object? value) {
    return value is Map<String, dynamic> ? value : const <String, dynamic>{};
  }

  String? _string(Object? value) {
    if (value == null) {
      return null;
    }
    if (value is String) {
      return _clean(value);
    }
    if (value is num || value is bool) {
      return value.toString();
    }
    return null;
  }

  int? _int(Object? value) {
    if (value is int) {
      return value;
    }
    if (value is num) {
      return value.toInt();
    }
    if (value is String) {
      return int.tryParse(value.trim());
    }
    return null;
  }

  String? _iso(Object? value) {
    final raw = _string(value);
    if (raw == null) {
      return null;
    }
    return BusinessTime.tryParseInstant(raw)?.toIso8601String() ?? raw;
  }

  static String? _clean(String? value) {
    final trimmed = value?.trim();
    return trimmed == null || trimmed.isEmpty ? null : trimmed;
  }
}

extension on OperationalSyncPulledEvent {
  String get occurredAtIso => occurredAt.toUtc().toIso8601String();
}
