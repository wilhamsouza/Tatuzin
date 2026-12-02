import 'package:timezone/data/latest.dart' as tz_data;
import 'package:timezone/timezone.dart' as tz;

abstract final class OwnerFormatters {
  static String moneyFromCents(int amountCents, {String currency = 'BRL'}) {
    final value = (amountCents / 100).toStringAsFixed(2).replaceAll('.', ',');
    return currency.toUpperCase() == 'BRL' ? 'R\$ $value' : '$currency $value';
  }

  static String integer(int value) {
    return value.toString();
  }

  static String quantityFromMil(int quantityMil) {
    final value = quantityMil / 1000;
    if (value == value.roundToDouble()) {
      return value.toInt().toString();
    }
    return value
        .toStringAsFixed(3)
        .replaceAll(RegExp(r'0+$'), '')
        .replaceAll(RegExp(r'\.$'), '')
        .replaceAll('.', ',');
  }

  static final _businessZone = _loadZone();

  static tz.Location _loadZone() {
    tz_data.initializeTimeZones();
    return tz.getLocation(
      const String.fromEnvironment(
        'TATUZIN_BUSINESS_TIME_ZONE',
        defaultValue: 'America/Sao_Paulo',
      ),
    );
  }

  static String _formatDate(DateTime value) =>
      '${value.day.toString().padLeft(2, '0')}/'
      '${value.month.toString().padLeft(2, '0')}/${value.year}';

  static String date(String? value) {
    final parsed = DateTime.tryParse(value ?? '');
    return parsed == null
        ? 'Indisponível'
        : _formatDate(tz.TZDateTime.from(parsed, _businessZone));
  }

  static String dateTime(String? value) {
    final parsed = DateTime.tryParse(value ?? '');
    if (parsed == null) return 'Indisponível';
    final local = tz.TZDateTime.from(parsed, _businessZone);
    return '${_formatDate(local)} ${local.hour.toString().padLeft(2, '0')}:${local.minute.toString().padLeft(2, '0')}';
  }

  static String calendarDate(String? value) {
    final match = RegExp(r'^\d{4}-\d{2}-\d{2}').stringMatch(value ?? '');
    final date = match == null ? null : DateTime.tryParse('${match}T00:00:00Z');
    return date == null ? 'Indisponível' : _formatDate(date);
  }

  static String status(String? value) {
    switch (value?.trim().toLowerCase()) {
      case 'active':
      case 'ativo':
        return 'Ativo';
      case 'pending':
        return 'Pendente';
      case 'in_process':
        return 'Em processamento';
      case 'paid':
      case 'approved':
        return 'Pago';
      case 'failed':
        return 'Falhou';
      case 'rejected':
        return 'Rejeitado';
      case 'cancelled':
      case 'canceled':
        return 'Cancelado';
      case 'refunded':
        return 'Estornado';
      case 'blocked':
        return 'Bloqueado';
      case 'revoked':
        return 'Revogado';
      default:
        return value == null || value.trim().isEmpty ? 'Indefinido' : value;
    }
  }
}
