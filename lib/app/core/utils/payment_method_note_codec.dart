import '../../../modules/vendas/domain/entities/sale_enums.dart';

abstract final class PaymentMethodNoteCodec {
  static final RegExp _tagPattern = RegExp(r'^\[pm:([a-z_]+)\]\s*');
  static final RegExp _leadingTags = RegExp(r'^(?:\[pm:[a-z_]+\]\s*)+');

  static String withPaymentMethod(
    String message, {
    PaymentMethod? paymentMethod,
  }) {
    final trimmed = clean(message) ?? '';
    final method = paymentMethod ?? parse(message);
    if (method == null) {
      return trimmed;
    }
    return '[pm:${method.dbValue}] $trimmed';
  }

  static PaymentMethod? parse(String? raw) {
    if (raw == null || raw.isEmpty) {
      return null;
    }

    final encoded = _tagPattern.firstMatch(raw.trimLeft())?.group(1);
    return PaymentMethod.values
        .where((method) => method.dbValue == encoded)
        .firstOrNull;
  }

  static String? clean(String? raw) {
    if (raw == null) {
      return null;
    }

    final cleaned = raw.trimLeft().replaceFirst(_leadingTags, '').trim();
    return cleaned.isEmpty ? null : cleaned;
  }
}
