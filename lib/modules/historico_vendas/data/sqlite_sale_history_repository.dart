import '../../../app/core/utils/business_time.dart';

import '../../../app/core/database/app_database.dart';
import '../../../app/core/database/table_names.dart';
import '../../vendas/domain/entities/sale_detail.dart';
import '../../vendas/domain/entities/sale_enums.dart';
import '../../vendas/domain/entities/sale_item_detail.dart';
import '../../vendas/domain/entities/sale_record.dart';
import '../domain/repositories/sale_history_repository.dart';

class SqliteSaleHistoryRepository implements SaleHistoryRepository {
  SqliteSaleHistoryRepository(this._appDatabase);

  final AppDatabase _appDatabase;

  @override
  Future<SaleDetail> fetchDetail(int saleId) async {
    final database = await _appDatabase.database;
    final saleRows = await database.rawQuery(
      '''
      SELECT
        v.*,
        vpo.pedido_operacional_id AS pedido_operacional_id,
        c.nome AS cliente_nome,
        f.id AS fiado_id,
        f.status AS fiado_status,
        f.valor_aberto_centavos AS fiado_valor_aberto_centavos,
        f.vencimento AS fiado_vencimento
      FROM ${TableNames.vendas} v
      LEFT JOIN ${TableNames.vendasPedidosOperacionais} vpo
        ON vpo.venda_id = v.id
      LEFT JOIN ${TableNames.clientes} c ON c.id = v.cliente_id
      LEFT JOIN ${TableNames.fiado} f ON f.venda_id = v.id
      WHERE v.id = ?
      LIMIT 1
    ''',
      [saleId],
    );

    if (saleRows.isEmpty) {
      throw StateError('Venda nao encontrada para detalhamento.');
    }

    final itemRows = await database.query(
      TableNames.itensVenda,
      where: 'venda_id = ?',
      whereArgs: [saleId],
      orderBy: 'id ASC',
    );

    final items = <SaleItemDetail>[];
    for (final row in itemRows) {
      final itemId = row['id'] as int;
      final modifierRows = await database.query(
        TableNames.itensVendaModificadores,
        where: 'item_venda_id = ?',
        whereArgs: [itemId],
        orderBy: 'id ASC',
      );
      items.add(_mapItemDetail(row, modifierRows: modifierRows));
    }

    return SaleDetail(sale: _mapSaleRecord(saleRows.first), items: items);
  }

  @override
  Future<List<SaleRecord>> search({
    String query = '',
    SaleStatus? status,
    SaleType? type,
    DateTime? from,
    DateTime? to,
  }) async {
    final database = await _appDatabase.database;
    final args = <Object?>[];
    final buffer = StringBuffer('''
      SELECT DISTINCT
        v.*,
        vpo.pedido_operacional_id AS pedido_operacional_id,
        c.nome AS cliente_nome,
        f.id AS fiado_id,
        f.status AS fiado_status,
        f.valor_aberto_centavos AS fiado_valor_aberto_centavos,
        f.vencimento AS fiado_vencimento
      FROM ${TableNames.vendas} v
      LEFT JOIN ${TableNames.vendasPedidosOperacionais} vpo
        ON vpo.venda_id = v.id
      LEFT JOIN ${TableNames.clientes} c ON c.id = v.cliente_id
      LEFT JOIN ${TableNames.fiado} f ON f.venda_id = v.id
      LEFT JOIN ${TableNames.itensVenda} iv ON iv.venda_id = v.id
      WHERE 1 = 1
    ''');

    if (status != null) {
      buffer.write(' AND v.status = ?');
      args.add(status.dbValue);
    }

    if (type != null) {
      buffer.write(' AND v.tipo_venda = ?');
      args.add(type.dbValue);
    }

    if (from != null) {
      buffer.write(
        ' AND ${BusinessTime.sqliteWallComparison('v.data_venda', '>=')}',
      );
      args.addAll(
        BusinessTime.sqliteInstantArguments(BusinessTime.wallInstant(from)),
      );
    }

    if (to != null) {
      final nextDay = DateTime(to.year, to.month, to.day + 1);
      buffer.write(
        ' AND ${BusinessTime.sqliteWallComparison('v.data_venda', '<')}',
      );
      args.addAll(
        BusinessTime.sqliteInstantArguments(
          BusinessTime.calendarBoundary(nextDay),
        ),
      );
    }

    final trimmedQuery = query.trim();
    if (trimmedQuery.isNotEmpty) {
      buffer.write('''
         AND (
           c.nome LIKE ? COLLATE NOCASE
           OR iv.nome_produto_snapshot LIKE ? COLLATE NOCASE
           OR v.numero_cupom LIKE ? COLLATE NOCASE
           OR CAST(vpo.pedido_operacional_id AS TEXT) LIKE ?
         )
      ''');
      args.add('%$trimmedQuery%');
      args.add('%$trimmedQuery%');
      args.add('%$trimmedQuery%');
      args.add('%$trimmedQuery%');
    }

    buffer.write(
      ' ORDER BY ${BusinessTime.sqliteOrderTime('v.data_venda')} DESC, v.id DESC',
    );

    final rows = await database.rawQuery(buffer.toString(), args);
    return rows.map(_mapSaleRecord).toList();
  }

  SaleRecord _mapSaleRecord(Map<String, Object?> row) {
    return SaleRecord(
      id: row['id'] as int,
      uuid: row['uuid'] as String,
      receiptNumber: row['numero_cupom'] as String,
      saleType: SaleTypeX.fromDb(row['tipo_venda'] as String),
      paymentMethod: PaymentMethodX.fromDb(row['forma_pagamento'] as String),
      operationalOrderId: row['pedido_operacional_id'] as int?,
      status: SaleStatusX.fromDb(row['status'] as String),
      totalCents: row['valor_total_centavos'] as int,
      finalCents: row['valor_final_centavos'] as int,
      discountCents: row['desconto_centavos'] as int? ?? 0,
      surchargeCents: row['acrescimo_centavos'] as int? ?? 0,
      creditUsedCents: row['haver_utilizado_centavos'] as int? ?? 0,
      creditGeneratedCents: row['haver_gerado_centavos'] as int? ?? 0,
      immediateReceivedCents:
          row['valor_recebido_imediato_centavos'] as int? ??
          row['valor_final_centavos'] as int? ??
          0,
      soldAt: BusinessTime.parseInstant(row['data_venda'] as String),
      clientId: row['cliente_id'] as int?,
      clientName: row['cliente_nome'] as String?,
      notes: row['observacao'] as String?,
      cancelledAt: row['cancelada_em'] == null
          ? null
          : BusinessTime.parseInstant(row['cancelada_em'] as String),
      fiadoId: row['fiado_id'] as int?,
      fiadoStatus: row['fiado_status'] as String?,
      fiadoOpenCents: row['fiado_valor_aberto_centavos'] as int?,
      fiadoDueDate: row['fiado_vencimento'] == null
          ? null
          : BusinessTime.parseDateOnly(row['fiado_vencimento'] as String),
    );
  }

  SaleItemDetail _mapItemDetail(
    Map<String, Object?> row, {
    required List<Map<String, Object?>> modifierRows,
  }) {
    return SaleItemDetail(
      id: row['id'] as int,
      productId: row['produto_id'] as int,
      productVariantId: row['produto_variante_id'] as int?,
      productName: row['nome_produto_snapshot'] as String,
      variantSkuSnapshot: row['sku_variante_snapshot'] as String?,
      variantColorSnapshot: row['cor_variante_snapshot'] as String?,
      variantSizeSnapshot: row['tamanho_variante_snapshot'] as String?,
      quantityMil: row['quantidade_mil'] as int,
      unitPriceCents: row['valor_unitario_centavos'] as int,
      subtotalCents: row['subtotal_centavos'] as int,
      costUnitCents: row['custo_unitario_centavos'] as int,
      costTotalCents: row['custo_total_centavos'] as int,
      unitMeasure: row['unidade_medida_snapshot'] as String,
      productType: row['tipo_produto_snapshot'] as String,
      itemNotes: row['observacao_item_snapshot'] as String?,
      modifiers: modifierRows.map(_mapModifierSnapshot).toList(),
    );
  }

  SaleItemModifierSnapshot _mapModifierSnapshot(Map<String, Object?> row) {
    return SaleItemModifierSnapshot(
      modifierGroupId: row['grupo_modificador_id'] as int?,
      modifierOptionId: row['opcao_modificador_id'] as int?,
      groupNameSnapshot: row['nome_grupo_snapshot'] as String?,
      optionNameSnapshot: row['nome_opcao_snapshot'] as String,
      adjustmentTypeSnapshot: row['tipo_ajuste_snapshot'] as String,
      priceDeltaCents: row['preco_delta_centavos'] as int? ?? 0,
      quantity: row['quantidade'] as int? ?? 1,
    );
  }
}
