part of 'sqlite_cash_repository.dart';

/// Shared employee cash keeps the cloud-confirmed balance separate from local
/// effects awaiting acceptance, keyed by immutable movement UUID/outbox event.
extension CashWorkspaceOperations on SqliteCashRepository {
  Future<void> recordEmployeeWorkspaceError(String? message) async =>
      CashWorkspaceStore.write(
        await _appDatabase.database,
        'cash.workspace.error:${_operationalContext.currentRemoteUserId}',
        {
          if (message != null) 'message': message,
          'at': DateTime.now().toUtc().toIso8601String(),
        },
      );

  Future<bool> employeeOpenJoinedExisting() async =>
      (await CashWorkspaceStore.read(
        await _appDatabase.database,
        'cash.open.result:${_operationalContext.currentRemoteUserId}',
      ))['joinedExisting'] ==
      true;

  Future<List<Map<String, dynamic>>> employeeClosureArchives(
    String uuid,
  ) async {
    final db = await _appDatabase.database;
    final owner = await CashWorkspaceStore.read(db, 'cash.owner:$uuid');
    if (owner['employeeId'] != _operationalContext.currentRemoteUserId) {
      return [];
    }
    final rows = await db.query(
      TableNames.configuracoes,
      columns: ['valor_json'],
      where: 'chave LIKE ?',
      whereArgs: ['cash.closure.archive:$uuid:%'],
    );
    return rows
        .map(
          (row) => Map<String, dynamic>.from(
            jsonDecode(row['valor_json'] as String) as Map,
          ),
        )
        .toList();
  }

  Future<Map<String, dynamic>> employeeClosureDetails(String uuid) async =>
      CashWorkspaceStore.read(
        await _appDatabase.database,
        'cash.pending:$uuid',
      );

  Future<void> _assertEmployeeContext(DatabaseExecutor db) async {
    final active = await CashWorkspaceStore.read(db, 'cash.employee.context');
    if (active['employeeId'] != null &&
        active['employeeId'] != _operationalContext.currentRemoteUserId) {
      throw const ValidationException(
        'O funcionário mudou. Abra novamente o caixa da conta atual.',
      );
    }
  }

  Future<List<Map<String, Object?>>> _unresolvedWorkspaceEvents(
    DatabaseExecutor db,
    String uuid,
  ) async {
    final rows = await db.query(
      TableNames.operationalSyncEvents,
      where:
          "status NOT IN ('accepted', 'duplicate') AND financial_review_decision IS NULL",
      orderBy: 'id',
    );
    return rows.where((row) {
      final payload =
          jsonDecode(row['payload_json'] as String) as Map<String, dynamic>;
      if (payload['cashEmployeeId'] != null &&
          payload['cashEmployeeId'] !=
              _operationalContext.currentRemoteUserId) {
        return false;
      }
      return payload['cashSessionUuid'] == uuid ||
          payload['cashSessionLocalId'] == uuid;
    }).toList();
  }

  bool _isClosedWorkspace(Object? status) =>
      status == 'CLOSED' || status == 'CLOSED_WITH_PENDING_RECONCILIATION';

  Future<int> _pendingCashDelta(DatabaseExecutor db, String uuid) async {
    final workspace = await CashWorkspaceStore.read(db, 'cash.workspace:$uuid');
    final confirmed = (workspace['confirmedMovementUuids'] as List? ?? [])
        .whereType<String>()
        .toSet();
    final hasCoverage = workspace['confirmedMovementUuids'] is List;
    var delta = 0;
    final rows = await db.query(
      TableNames.operationalSyncEvents,
      where:
          "entity IN ('cashMovement', 'cashExpensePayment', 'fiadoReceipt') AND financial_review_decision IS NULL",
    );
    for (final row in rows) {
      final payload =
          jsonDecode(row['payload_json'] as String) as Map<String, dynamic>;
      if (payload['cashSessionUuid'] != uuid &&
          payload['cashSessionLocalId'] != uuid) {
        continue;
      }
      if (payload['cashEmployeeId'] != null &&
          payload['cashEmployeeId'] !=
              _operationalContext.currentRemoteUserId) {
        continue;
      }
      final movementUuid =
          payload['cashMovementUuid'] as String? ??
          payload['uuid'] as String? ??
          row['entity_local_id'] as String?;
      if (confirmed.contains(movementUuid)) continue;
      if (!hasCoverage &&
          (row['status'] == 'accepted' || row['status'] == 'duplicate')) {
        continue;
      }
      final method =
          payload['paymentMethod'] as String? ??
          PaymentMethodNoteCodec.parse(
            payload['description'] as String?,
          )?.dbValue;
      if (method != null && method != 'dinheiro') continue;
      final type = payload['type'] as String?;
      if (method == null &&
          (type == 'venda' ||
              type == 'recebimento_fiado' ||
              type == 'cancelamento')) {
        continue;
      }
      delta += payload['amountCents'] as int? ?? 0;
    }
    return delta;
  }

  Future<Map<String, Object?>> _withEmployeePendingBalance(
    DatabaseExecutor db,
    Map<String, Object?> row,
  ) async {
    final raw = row['cash_workspace_json'];
    if (raw == null) return row;
    final workspace = jsonDecode(raw as String) as Map<String, dynamic>;
    final closed = _isClosedWorkspace(workspace['status']);
    final confirmed = workspace['expectedBalanceCents'] as int?;
    return {
      ...row,
      if (confirmed != null)
        'cash_workspace_expected':
            confirmed +
            (closed ? 0 : await _pendingCashDelta(db, row['uuid'] as String)),
    };
  }

  Future<CashSession> openEmployeeWorkspace({
    required int initialFloatCents,
    CashCountResult? count,
  }) async {
    final db = await _appDatabase.database;
    await _assertEmployeeContext(db);
    final current = await CashDatabaseSupport.getOpenSessionRow(db);
    if (current != null) {
      final state = await CashWorkspaceStore.read(
        db,
        'cash.workspace:${current['uuid']}',
      );
      if (state['status'] != null && state['status'] != 'OPEN') {
        throw const ValidationException(
          'Conclua ou revise a conferência pendente deste funcionário antes de abrir outro caixa.',
        );
      }
    }
    if (await CashDatabaseSupport.hasOpenLegacySession(db)) {
      throw const ValidationException(cashLegacyRecoveryMessage);
    }
    final employee = _operationalContext.currentRemoteUserId!;
    final requestKey = 'cash.open.request:$employee';
    final opening = {
      'openingBalanceCents': initialFloatCents,
      if (count != null) 'denominations': count.breakdown,
      if (count != null) 'coinsCents': count.coinsCents,
    };
    final body = await db.transaction((txn) async {
      await _assertEmployeeContext(txn);
      final draft = await CashWorkspaceStore.read(txn, requestKey);
      if (IdGenerator.isUuid(draft['requestId']) &&
          draft.containsKey('openingBalanceCents')) {
        return draft;
      }
      final body = <String, dynamic>{
        'requestId': IdGenerator.isUuid(draft['requestId'])
            ? draft['requestId']
            : IdGenerator.uuidV4(),
        ...opening,
      };
      await CashWorkspaceStore.write(txn, requestKey, body);
      return body;
    });
    final Map<String, dynamic> response;
    try {
      response = await _workspaceRemote!.post('sessions/open', body);
    } on NetworkRequestException catch (error) {
      if (error.cause == 422) {
        await db.transaction((txn) async {
          final draft = await CashWorkspaceStore.read(txn, requestKey);
          if (draft['requestId'] == body['requestId']) {
            await CashWorkspaceStore.write(txn, requestKey, {});
          }
        });
      }
      rethrow;
    }
    final session = await applyEmployeeWorkspace(response);
    if (session == null) {
      throw const ValidationException(
        'A nuvem não retornou o caixa do funcionário.',
      );
    }
    await db.transaction((txn) async {
      await _assertEmployeeContext(txn);
      final draft = await CashWorkspaceStore.read(txn, requestKey);
      if (draft['requestId'] != body['requestId']) return;
      await CashWorkspaceStore.write(txn, 'cash.open.result:$employee', {
        'joinedExisting':
            response['joinedExisting'] == true ||
            session.initialFloatCents != initialFloatCents,
      });
      await CashWorkspaceStore.write(txn, requestKey, {});
    });
    return session;
  }

  Future<CashSession?> refreshEmployeeWorkspace({
    bool joinIfNeeded = false,
  }) async {
    if (!_usesSharedWorkspace) return null;
    var response = await _workspaceRemote!.read();
    final value = response['session'];
    if (value is Map &&
        value['employeeId'] != _operationalContext.currentRemoteUserId) {
      throw const ValidationException(
        'O caixa recebido pertence a outro funcionário.',
      );
    }
    if (value is Map) {
      final db = await _appDatabase.database;
      await _assertEmployeeContext(db);
      final cached = await CashDatabaseSupport.getOpenSessionRows(
        db,
        includeUnjoined: true,
      );
      for (final row in cached) {
        final uuid = row['uuid'] as String;
        if (uuid == value['uuid']) continue;
        // Another device may have closed and reopened between local pulls.
        // Fetch the original closure so local counts can be reconciled safely.
        final previous = await _workspaceRemote.read(sessionUuid: uuid);
        final earlier = previous['session'];
        if (earlier is Map && earlier['uuid'] == uuid) {
          await applyEmployeeWorkspace(previous);
        }
      }
    }
    if (joinIfNeeded && value is Map && value['status'] == 'OPEN') {
      if (value['currentDeviceJoined'] != true) {
        final uuid = value['uuid'] as String;
        final db = await _appDatabase.database;
        final key =
            'cash.join.request:$uuid:${_operationalContext.session.clientInstanceId}';
        final requestId = await db.transaction((txn) async {
          final saved = await CashWorkspaceStore.read(txn, key);
          final existing = saved['requestId'];
          if (IdGenerator.isUuid(existing)) return existing as String;
          final id = IdGenerator.uuidV4();
          await CashWorkspaceStore.write(txn, key, {'requestId': id});
          return id;
        });
        response = await _workspaceRemote.post('sessions/$uuid/join', {
          'requestId': requestId,
        });
      }
    }
    return applyEmployeeWorkspace(response);
  }

  Future<CashSession?> applyEmployeeWorkspace(
    Map<String, dynamic> response,
  ) async {
    if (response['version'] != 3) {
      throw const ValidationException(
        'Atualize a conexão para acessar o caixa compartilhado.',
      );
    }
    final raw = response['session'];
    if (raw == null) return null;
    final server = Map<String, dynamic>.from(raw as Map);
    final employee = _operationalContext.currentRemoteUserId;
    if (employee == null || server['employeeId'] != employee) {
      throw const ValidationException(
        'O caixa recebido pertence a outro funcionário.',
      );
    }
    final uuid = server['uuid'] as String;
    final db = await _appDatabase.database;
    return db.transaction((txn) async {
      await _assertEmployeeContext(txn);
      final existing = await _findSessionRowByUuid(txn, uuid);
      final savedWorkspace = await CashWorkspaceStore.read(
        txn,
        'cash.workspace:$uuid',
      );
      if (existing != null &&
          ((_isClosedWorkspace(savedWorkspace['status']) &&
                  !_isClosedWorkspace(server['status'])) ||
              (savedWorkspace['revision'] as int? ?? 0) >
                  (server['revision'] as int? ?? 0))) {
        return _mapSession(await _loadSessionRow(txn, existing['id'] as int));
      }
      final pending = await CashWorkspaceStore.read(txn, 'cash.pending:$uuid');
      var status = server['status'] as String;
      final request = server['closureRequest'] is Map
          ? Map<String, dynamic>.from(server['closureRequest'] as Map)
          : <String, dynamic>{};
      final unsentReconfirmation =
          pending['status'] == 'LOCAL_PENDING' &&
          pending['sent'] != true &&
          request['requestId'] != pending['requestId'];
      if (!_isClosedWorkspace(status) &&
          request.isNotEmpty &&
          !unsentReconfirmation) {
        await CashWorkspaceStore.write(txn, 'cash.pending:$uuid', {
          ...pending,
          ...request,
          'serverRequestId': request['requestId'],
          'status': request['status'] ?? status,
          'sent': true,
        });
      } else if (!_isClosedWorkspace(status) &&
          unsentReconfirmation &&
          request.isNotEmpty) {
        status = 'PENDING_SYNC';
      } else if (pending.isNotEmpty &&
          !_isClosedWorkspace(pending['status']) &&
          status == 'OPEN') {
        status = pending['status'] == 'REVIEW_REQUIRED'
            ? 'REVIEW_REQUIRED'
            : 'PENDING_SYNC';
        // The pre-push snapshot can still omit the sales in this device's
        // outbox. Compare the count only after those sales have been drained.
      }
      await CashWorkspaceStore.write(txn, 'cash.owner:$uuid', {
        'version': 3,
        'employeeId': employee,
        'joined': server['currentDeviceJoined'] == true,
        if (server['currentDeviceJoined'] == true)
          'joinedClientInstanceId':
              _operationalContext.session.clientInstanceId,
      });
      await txn.delete(
        TableNames.configuracoes,
        where: 'chave = ?',
        whereArgs: ['cash.remote:$uuid'],
      );
      final workspace = {
        ...server,
        'status': status,
        'serverStatus': server['status'],
      };
      await CashWorkspaceStore.write(txn, 'cash.workspace:$uuid', workspace);
      final opening = await CashWorkspaceStore.read(txn, 'cash.opening:$uuid');
      if (opening.isEmpty) {
        await CashWorkspaceStore.write(txn, 'cash.opening:$uuid', {
          'version': 3,
          'countedAmountCents': server['openingBalanceCents'],
          'blindClosureEnabled': server['blindClosureEnabled'] == true,
          'policyRevision': server['policyRevision'] ?? 0,
        });
      }
      final confirmedBalance = server['expectedBalanceCents'] as int?;
      final expected = confirmedBalance == null
          ? (existing?['saldo_esperado_centavos'] as int? ?? 0)
          : confirmedBalance +
                (_isClosedWorkspace(status)
                    ? 0
                    : await _pendingCashDelta(txn, uuid));
      final values = <String, Object?>{
        'troco_inicial_centavos': server['openingBalanceCents'] as int? ?? 0,
        'aguardando_confirmacao_troco_inicial': 0,
        'saldo_esperado_centavos': expected,
        'saldo_final_centavos': expected,
        'status': _isClosedWorkspace(status) ? 'fechado' : 'aberto',
        'fechada_em': _isClosedWorkspace(status)
            ? (server['closedAt'] as String? ??
                  DateTime.now().toUtc().toIso8601String())
            : null,
      };
      late final int id;
      if (existing == null) {
        id = await txn.insert(TableNames.caixaSessoes, {
          'uuid': uuid,
          'usuario_id': _operationalContext.currentLocalUserId,
          'aberta_em':
              server['openedAt'] as String? ??
              DateTime.now().toUtc().toIso8601String(),
          'total_entradas_dinheiro_centavos': 0,
          'total_suprimentos_centavos': 0,
          'total_sangrias_centavos': 0,
          'total_vendas_centavos': 0,
          'total_recebimentos_fiado_centavos': 0,
          'total_recebimentos_fiado_dinheiro_centavos': 0,
          'total_recebimentos_fiado_pix_centavos': 0,
          'total_recebimentos_fiado_cartao_centavos': 0,
          ...values,
        });
      } else {
        id = existing['id'] as int;
        await txn.update(
          TableNames.caixaSessoes,
          values,
          where: 'id = ?',
          whereArgs: [id],
        );
      }
      if (_isClosedWorkspace(status)) {
        final sameRequest = pending['requestId'] == request['requestId'];
        if (pending.isNotEmpty &&
            !sameRequest &&
            !_isClosedWorkspace(pending['status'])) {
          final draft = await CashWorkspaceStore.read(
            txn,
            'cash.draft:$_draftOwner:close:$uuid',
          );
          await CashWorkspaceStore.write(
            txn,
            'cash.closure.archive:$uuid:${pending['requestId'] ?? IdGenerator.next()}',
            {
              ...pending,
              'draft': draft,
              'sessionUuid': uuid,
              'employeeId': employee,
              'archivedAt': DateTime.now().toUtc().toIso8601String(),
              'message':
                  'Outro fechamento foi concluído na nuvem. Esta conferência local foi preservada e não foi aplicada.',
            },
          );
        }
        if (server['closingDetails'] is! Map) {
          throw const ValidationException(
            'A nuvem não retornou os detalhes finais do fechamento. A conferência local foi preservada para tentar novamente.',
          );
        }
        final frozen = Map<String, dynamic>.from(
          server['closingDetails'] as Map,
        );
        await CashWorkspaceStore.write(txn, 'cash.closing:$uuid', frozen);
        await CashWorkspaceStore.write(txn, 'cash.pending:$uuid', {
          if (sameRequest) ...pending,
          ...request,
          'status': status,
        });
        await CashWorkspaceStore.write(
          txn,
          'cash.draft:$_draftOwner:close:$uuid',
          {},
        );
      }
      return _mapSession(await _loadSessionRow(txn, id));
    });
  }

  Future<CashSession> saveEmployeeClosure({
    required CashClosurePreview preview,
    required int countedBalanceCents,
    String? reason,
    String? notes,
    CashCountResult? count,
  }) async {
    final db = await _appDatabase.database;
    return db.transaction((txn) async {
      await _assertEmployeeContext(txn);
      final row = await _findSessionRowByUuid(txn, preview.session.uuid);
      if (row == null) throw const ValidationException('Caixa não encontrado.');
      final uuid = preview.session.uuid;
      final owner = await CashWorkspaceStore.read(txn, 'cash.owner:$uuid');
      if (owner['employeeId'] != _operationalContext.currentRemoteUserId) {
        throw const ValidationException(
          'Este caixa pertence a outro funcionário.',
        );
      }
      if (owner['joined'] != true ||
          owner['joinedClientInstanceId'] !=
              _operationalContext.session.clientInstanceId) {
        throw const ValidationException(
          'Conecte este aparelho e associe o caixa antes de iniciar a conferência.',
        );
      }
      final current = _mapSession(await _loadSessionRow(txn, row['id'] as int));
      final prior = await CashWorkspaceStore.read(txn, 'cash.pending:$uuid');
      final requestValues = {
        'countedBalanceCents': countedBalanceCents,
        if (reason != null && reason.trim().isNotEmpty) 'reason': reason.trim(),
        if (notes != null && notes.trim().isNotEmpty) 'notes': notes.trim(),
        if (count != null) 'denominations': count.breakdown,
        if (count != null) 'coinsCents': count.coinsCents,
      };
      if (prior['localSnapshotToken'] == preview.snapshotToken &&
          jsonEncode(prior['localRequest']) == jsonEncode(requestValues)) {
        return current;
      }
      if (!current.isOpen && !current.needsReview) {
        throw const ValidationException(
          'Esta conferência já está pendente. Aguarde os aparelhos sincronizarem.',
        );
      }
      if (await _snapshot(txn, row) != preview.snapshotToken) {
        throw const ValidationException(
          'O caixa recebeu movimentações. Revise novamente.',
        );
      }
      if ((current.blindClosureEnabled ||
              countedBalanceCents != current.expectedBalanceCents) &&
          (reason == null || reason.trim().isEmpty)) {
        throw const ValidationException('Informe o motivo da conferência.');
      }
      final requestId = IdGenerator.uuidV4();
      final pending = {
        'requestId': requestId,
        'expectedRevision': current.revision,
        'localExpectedBalanceCents': current.blindClosureEnabled
            ? null
            : current.expectedBalanceCents,
        ...requestValues,
        'status': 'LOCAL_PENDING',
        'sent': false,
        'attempted': false,
        if (current.needsReview && prior['serverRequestId'] != null)
          'previousRequestId': prior['serverRequestId'],
        'localSnapshotToken': preview.snapshotToken,
        'localRequest': requestValues,
      };
      await CashWorkspaceStore.write(txn, 'cash.pending:$uuid', pending);
      final workspace = await CashWorkspaceStore.read(
        txn,
        'cash.workspace:$uuid',
      );
      await CashWorkspaceStore.write(txn, 'cash.workspace:$uuid', {
        ...workspace,
        'status': 'PENDING_SYNC',
      });
      return _mapSession(await _loadSessionRow(txn, row['id'] as int));
    });
  }

  Future<void> prepareEmployeeWorkspaceSynchronization() async {
    _workspaceSyncProof = null;
    if (!_usesSharedWorkspace) return;
    final session = await refreshEmployeeWorkspace();
    if (session == null) return;
    final db = await _appDatabase.database;
    final workspace = await CashWorkspaceStore.read(
      db,
      'cash.workspace:${session.uuid}',
    );
    final closure = workspace['closureRequest'] as Map?;
    _workspaceSyncProof = {
      'uuid': session.uuid,
      'revision': workspace['revision'],
      'generation': closure?['generation'],
      'singleParticipant':
          (workspace['participants'] as List?)?.length == 1 &&
          workspace['currentDeviceJoined'] == true,
      'clientInstanceId': _operationalContext.session.clientInstanceId,
    };
  }

  /// Called only after a successful pull and when local outbox effects drained.
  Future<void> synchronizeEmployeeWorkspaceAfterDrain() async {
    if (!_usesSharedWorkspace) return;
    final proof = _workspaceSyncProof;
    _workspaceSyncProof = null;
    await refreshEmployeeWorkspace();
    if (proof == null) return;
    final db = await _appDatabase.database;
    final row = await CashDatabaseSupport.getOpenSessionRow(db);
    if (row == null) return;
    final uuid = row['uuid'] as String;
    if (proof['uuid'] != uuid ||
        proof['clientInstanceId'] !=
            _operationalContext.session.clientInstanceId ||
        (await _unresolvedWorkspaceEvents(db, uuid)).isNotEmpty) {
      return;
    }
    final pendingKey = 'cash.pending:$uuid';
    var workspace = await CashWorkspaceStore.read(db, 'cash.workspace:$uuid');
    var pending = await db.transaction((txn) async {
      final saved = await CashWorkspaceStore.read(txn, pendingKey);
      if (saved['status'] != 'LOCAL_PENDING' || saved['sent'] == true) {
        return saved;
      }
      if (!IdGenerator.isUuid(saved['requestId'])) {
        saved['requestId'] = IdGenerator.uuidV4();
        saved['attempted'] = false;
      }
      if (saved['attempted'] == false &&
          proof['singleParticipant'] == true &&
          (workspace['participants'] as List?)?.length == 1 &&
          saved['localExpectedBalanceCents'] != null &&
          saved['localExpectedBalanceCents'] ==
              workspace['expectedBalanceCents']) {
        saved['expectedRevision'] = workspace['revision'];
      }
      saved['attempted'] = true;
      await CashWorkspaceStore.write(txn, pendingKey, saved);
      return saved;
    });
    Object? submittedRequestId;
    if (pending['status'] == 'LOCAL_PENDING' && pending['sent'] != true) {
      final body = <String, dynamic>{
        for (final key in [
          'requestId',
          'expectedRevision',
          'countedBalanceCents',
          'localExpectedBalanceCents',
          'reason',
          'notes',
          'denominations',
          'coinsCents',
        ])
          if (pending.containsKey(key)) key: pending[key],
      };
      final previous = pending['previousRequestId'] as String?;
      final path = previous == null
          ? 'sessions/$uuid/closure-requests'
          : 'sessions/$uuid/closure-requests/$previous/reconfirm';
      await applyEmployeeWorkspace(await _workspaceRemote!.post(path, body));
      submittedRequestId = body['requestId'];
      pending = await CashWorkspaceStore.read(db, 'cash.pending:$uuid');
      workspace = await CashWorkspaceStore.read(db, 'cash.workspace:$uuid');
    }
    final sameGeneration =
        proof['revision'] == workspace['revision'] &&
        proof['generation'] == pending['generation'];
    // A sole participant that just submitted its drained count can confirm
    // the exact request and revision returned by the server in this batch.
    final singleParticipantSubmission =
        proof['singleParticipant'] == true &&
        (workspace['participants'] as List?)?.length == 1 &&
        workspace['currentDeviceJoined'] == true &&
        submittedRequestId != null &&
        submittedRequestId == pending['serverRequestId'];
    if ((sameGeneration || singleParticipantSubmission) &&
        workspace['serverStatus'] == 'PENDING_SYNC' &&
        pending['serverRequestId'] != null &&
        (await _unresolvedWorkspaceEvents(db, uuid)).isEmpty) {
      final response = await _workspaceRemote!.post(
        'sessions/$uuid/closure-requests/${pending['serverRequestId']}/ack',
        {
          'generation': pending['generation'],
          'revision': workspace['revision'],
          'drained': true,
        },
      );
      await applyEmployeeWorkspace(response);
    }
  }

  Future<String> employeeClosurePendingReason(String uuid) async {
    final db = await _appDatabase.database;
    final workspace = await CashWorkspaceStore.read(db, 'cash.workspace:$uuid');
    if (workspace['employeeId'] != _operationalContext.currentRemoteUserId) {
      return 'Aguardando atualização da conferência.';
    }
    if ((workspace['financialConflicts'] as List?)?.isNotEmpty == true) {
      return 'Há pendências financeiras deste caixa aguardando reconciliação.';
    }
    final unresolved = await _unresolvedWorkspaceEvents(db, uuid);
    if (unresolved.isNotEmpty) {
      return unresolved.length == 1
          ? 'Uma movimentação deste caixa aguarda envio ou revisão na sincronização.'
          : '${unresolved.length} movimentações deste caixa aguardam envio ou revisão na sincronização.';
    }
    final error = await CashWorkspaceStore.read(
      db,
      'cash.workspace.error:${_operationalContext.currentRemoteUserId}',
    );
    final message = error['message'] as String?;
    if (message != null) return message;
    final closure = workspace['closureRequest'] as Map?;
    final participants = (workspace['participants'] as List?)?.whereType<Map>();
    final awaiting = participants
        ?.where((p) => p['lastAckGeneration'] != closure?['generation'])
        .length;
    if (closure != null &&
        (participants?.length ?? 0) > 1 &&
        (awaiting ?? 0) > 0) {
      return 'Aguardando confirmação de $awaiting de ${participants!.length} aparelhos participantes.';
    }
    return closure == null
        ? 'Conferência salva neste aparelho. Aguardando envio ao servidor.'
        : 'Conferência recebida. Aguardando confirmação da sincronização deste caixa.';
  }
}
