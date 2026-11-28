import '../../../vendas/domain/entities/sale_enums.dart';
import 'cash_enums.dart';

class CashMovement {
  const CashMovement({
    required this.id,
    required this.uuid,
    required this.sessionId,
    required this.type,
    required this.referenceType,
    required this.referenceId,
    required this.amountCents,
    required this.description,
    required this.createdAt,
    this.paymentMethod,
  });

  final int id;
  final String uuid;
  final int sessionId;
  final CashMovementType type;
  final String? referenceType;
  final String? referenceId;
  final int amountCents;
  final String? description;
  final DateTime createdAt;
  final PaymentMethod? paymentMethod;

  String get displayLabel {
    final action = switch (referenceType) {
      'compra' || 'custo' => 'Pagamento',
      _ => type == CashMovementType.fiadoReceipt ? 'Recebimento' : type.label,
    };
    return switch (paymentMethod) {
      PaymentMethod.cash => '$action em dinheiro',
      PaymentMethod.pix => '$action via Pix',
      PaymentMethod.card => '$action no cartão',
      PaymentMethod.fiado => '$action no fiado',
      null => action,
    };
  }
}
