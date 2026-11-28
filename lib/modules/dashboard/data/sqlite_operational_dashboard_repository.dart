import '../../../app/core/database/app_database.dart';
import '../../../app/core/database/table_names.dart';
import '../../../app/core/utils/business_time.dart';
import '../../relatorios/data/support/report_sql_filters_support.dart';
import '../../relatorios/domain/entities/report_filter.dart';
import '../../caixa/data/cash_database_support.dart';
import '../../caixa/data/cash_workspace_store.dart';
import '../../caixa/domain/entities/cash_enums.dart';
import '../domain/entities/operational_dashboard_snapshot.dart';
import '../domain/repositories/operational_dashboard_repository.dart';

class SqliteOperationalDashboardRepository
    implements OperationalDashboardRepository {
  SqliteOperationalDashboardRepository(this._appDatabase);

  final AppDatabase _appDatabase;

  @override
  Future<OperationalDashboardSnapshot> fetchSnapshot() async {
    final database = await _appDatabase.database;
    final today = BusinessTime.calendarDay(DateTime.now());
    final period = ReportSqlFiltersSupport.dateRangeClause(
      column: 'data_venda',
      filter: ReportFilter(
        start: today,
        endExclusive: DateTime(today.year, today.month, today.day + 1),
      ),
    );

    final salesRows = await database.rawQuery('''
      SELECT COALESCE(SUM(valor_final_centavos), 0) AS total, COUNT(*) AS quantidade
      FROM ${TableNames.vendas}
      WHERE status = 'ativa'
        ${period.sql}
    ''', period.arguments);

    final cash = await CashDatabaseSupport.getOpenSessionRow(
      database,
      includeUnjoined: true,
    );
    final currentCashSessionId = cash?['id'] as int?;
    final employeeWorkspace = CashDatabaseSupport.isEmployeeWorkspace(
      await CashWorkspaceStore.read(database, 'cash.employee.context'),
    );
    final needsLegacyRecovery =
        cash == null &&
        employeeWorkspace &&
        await CashDatabaseSupport.hasOpenLegacySession(database);
    final workspace = cash == null
        ? <String, dynamic>{}
        : await CashWorkspaceStore.read(
            database,
            'cash.workspace:${cash['uuid']}',
          );
    final cashStatus = cash == null
        ? CashSessionStatus.closed
        : CashSessionStatusX.fromDb(
            workspace['status'] as String? ?? cash['status'] as String,
          );

    final pendingFiadoRows = await database.rawQuery('''
      SELECT
        COUNT(*) AS quantidade,
        COALESCE(SUM(valor_aberto_centavos), 0) AS total_aberto
      FROM ${TableNames.fiado}
      WHERE status IN ('pendente', 'parcial')
    ''');

    final operationalOrdersRows = await database.rawQuery('''
      SELECT COUNT(*) AS quantidade
      FROM ${TableNames.pedidosOperacionais}
      WHERE status IN ('draft', 'open', 'in_preparation', 'ready')
    ''');

    final recentMovementRows = employeeWorkspace && currentCashSessionId == null
        ? <Map<String, Object?>>[]
        : await database.rawQuery('''
      SELECT
        tipo_movimento,
        valor_centavos,
        descricao,
        criado_em
      FROM ${TableNames.caixaMovimentos}
      ${currentCashSessionId == null ? '' : 'WHERE sessao_id = ?'}
      ORDER BY ${BusinessTime.sqliteOrderTime('criado_em')} DESC, id DESC
      LIMIT 5
    ''', currentCashSessionId == null ? null : [currentCashSessionId]);

    return OperationalDashboardSnapshot(
      soldTodayCents: salesRows.first['total'] as int? ?? 0,
      todaySalesCount: salesRows.first['quantidade'] as int? ?? 0,
      hasOpenCashSession: cashStatus == CashSessionStatus.open,
      cashStatus: cashStatus,
      cashNeedsLegacyRecovery: needsLegacyRecovery,
      cashBlindClosure: workspace['blindClosureEnabled'] == true,
      cashNeedsConfirmation: cash?['aguardando_confirmacao_troco_inicial'] == 1,
      currentCashCents: cash?['saldo_final_centavos'] as int? ?? 0,
      pendingFiadoCount: pendingFiadoRows.first['quantidade'] as int? ?? 0,
      pendingFiadoCents: pendingFiadoRows.first['total_aberto'] as int? ?? 0,
      activeOperationalOrdersCount:
          operationalOrdersRows.first['quantidade'] as int? ?? 0,
      recentMovements: recentMovementRows.map(_mapRecentMovement).toList(),
    );
  }

  OperationalDashboardRecentMovement _mapRecentMovement(
    Map<String, Object?> row,
  ) {
    final type = row['tipo_movimento'] as String? ?? '';
    return OperationalDashboardRecentMovement(
      label: _movementLabel(type),
      amountCents: row['valor_centavos'] as int? ?? 0,
      createdAt: BusinessTime.parseInstant(row['criado_em'] as String),
      direction: _movementDirection(type),
      description: row['descricao'] as String?,
    );
  }

  String _movementLabel(String type) {
    switch (type) {
      case 'venda':
        return 'Venda recebida';
      case 'recebimento_fiado':
        return 'Recebimento de fiado';
      case 'sangria':
        return 'Sangria';
      case 'suprimento':
        return 'Suprimento';
      case 'cancelamento':
        return 'Venda cancelada';
      case 'ajuste':
        return 'Ajuste manual';
      default:
        return 'Movimento local';
    }
  }

  OperationalDashboardMovementDirection _movementDirection(String type) {
    switch (type) {
      case 'venda':
      case 'recebimento_fiado':
      case 'suprimento':
        return OperationalDashboardMovementDirection.inflow;
      case 'sangria':
        return OperationalDashboardMovementDirection.outflow;
      case 'cancelamento':
      case 'ajuste':
      default:
        return OperationalDashboardMovementDirection.neutral;
    }
  }
}
