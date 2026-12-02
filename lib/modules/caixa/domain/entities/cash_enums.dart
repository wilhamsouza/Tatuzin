enum CashSessionStatus { open, pendingSync, reviewRequired, closed }

const cashLegacyRecoveryLabel = 'Caixa legado em recuperação';
const cashLegacyRecoveryMessage =
    'Existe um caixa antigo aberto neste aparelho. É necessária uma recuperação administrativa antes de abrir outro caixa.';

extension CashSessionStatusX on CashSessionStatus {
  String get dbValue => this == CashSessionStatus.closed ? 'fechado' : 'aberto';
  String get label => switch (this) {
    CashSessionStatus.open => 'Aberto',
    CashSessionStatus.pendingSync => 'Fechamento pendente',
    CashSessionStatus.reviewRequired => 'Revisão necessária',
    CashSessionStatus.closed => 'Fechado',
  };
  static CashSessionStatus fromDb(String value) => switch (value) {
    'fechado' ||
    'CLOSED' ||
    'CLOSED_WITH_PENDING_RECONCILIATION' => CashSessionStatus.closed,
    'PENDING_SYNC' => CashSessionStatus.pendingSync,
    'REVIEW_REQUIRED' => CashSessionStatus.reviewRequired,
    _ => CashSessionStatus.open,
  };
}

enum CashMovementType {
  sale,
  fiadoReceipt,
  sangria,
  supply,
  adjustment,
  cancellation,
}

extension CashMovementTypeX on CashMovementType {
  String get dbValue {
    switch (this) {
      case CashMovementType.sale:
        return 'venda';
      case CashMovementType.fiadoReceipt:
        return 'recebimento_fiado';
      case CashMovementType.sangria:
        return 'sangria';
      case CashMovementType.supply:
        return 'suprimento';
      case CashMovementType.adjustment:
        return 'ajuste';
      case CashMovementType.cancellation:
        return 'cancelamento';
    }
  }

  String get label {
    switch (this) {
      case CashMovementType.sale:
        return 'Venda';
      case CashMovementType.fiadoReceipt:
        return 'Recebimento de fiado';
      case CashMovementType.sangria:
        return 'Sangria';
      case CashMovementType.supply:
        return 'Suprimento';
      case CashMovementType.adjustment:
        return 'Ajuste';
      case CashMovementType.cancellation:
        return 'Cancelamento';
    }
  }

  static CashMovementType fromDb(String value) {
    switch (value) {
      case 'recebimento_fiado':
        return CashMovementType.fiadoReceipt;
      case 'sangria':
        return CashMovementType.sangria;
      case 'suprimento':
        return CashMovementType.supply;
      case 'ajuste':
      case 'audited_cash_adjustment':
      case 'sale_refund':
      case 'estorno_recebimento_fiado':
      case 'fiado_conflict_credit':
      case 'fiado_conflict_credit_reversal':
        return CashMovementType.adjustment;
      case 'cancelamento':
        return CashMovementType.cancellation;
      default:
        return CashMovementType.sale;
    }
  }
}
