import 'package:tatuzin/app/core/utils/business_time.dart';

class RemoteCashSessionRecord {
  const RemoteCashSessionRecord({
    this.openingDetails,
    this.closingDetails,
    this.closedWithLegacyRecovery = false,
    required this.remoteId,
    required this.localUuid,
    required this.operatorName,
    required this.status,
    required this.openedAt,
    required this.closedAt,
    required this.initialFloatCents,
    required this.expectedBalanceCents,
    required this.countedBalanceCents,
    required this.notes,
    required this.createdAt,
    required this.updatedAt,
  });

  factory RemoteCashSessionRecord.fromJson(Map<String, dynamic> json) {
    final remoteId = json['id'] as String;
    return RemoteCashSessionRecord(
      openingDetails: json['openingDetails'] is Map
          ? Map<String, dynamic>.from(json['openingDetails'] as Map)
          : null,
      closingDetails: json['closingDetails'] is Map
          ? Map<String, dynamic>.from(json['closingDetails'] as Map)
          : null,
      closedWithLegacyRecovery: json['closedWithLegacyRecovery'] == true,
      remoteId: remoteId,
      localUuid: (json['localUuid'] as String?)?.trim().isNotEmpty == true
          ? json['localUuid'] as String
          : remoteId,
      operatorName: _cleanNullable(json['operatorName'] as String?),
      status: (json['status'] as String?) ?? 'open',
      openedAt: json['openedAt'] == null
          ? BusinessTime.parseInstant(json['createdAt'] as String)
          : BusinessTime.parseInstant(json['openedAt'] as String),
      closedAt: json['closedAt'] == null
          ? null
          : BusinessTime.parseInstant(json['closedAt'] as String),
      initialFloatCents: json['openingBalanceCents'] as int? ?? 0,
      expectedBalanceCents: json['expectedBalanceCents'] as int?,
      countedBalanceCents: json['closingBalanceCents'] as int?,
      notes: json['notes'] as String?,
      createdAt: BusinessTime.parseInstant(json['createdAt'] as String),
      updatedAt: BusinessTime.parseInstant(json['updatedAt'] as String),
    );
  }

  final Map<String, dynamic>? openingDetails;
  final Map<String, dynamic>? closingDetails;
  final bool closedWithLegacyRecovery;
  final String remoteId;
  final String localUuid;
  final String? operatorName;
  final String status;
  final DateTime openedAt;
  final DateTime? closedAt;
  final int initialFloatCents;
  final int? expectedBalanceCents;
  final int? countedBalanceCents;
  final String? notes;
  final DateTime createdAt;
  final DateTime updatedAt;
}

String? _cleanNullable(String? value) {
  final trimmed = value?.trim();
  return trimmed == null || trimmed.isEmpty ? null : trimmed;
}
