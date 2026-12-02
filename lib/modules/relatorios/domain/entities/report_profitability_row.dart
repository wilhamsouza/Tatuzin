import 'report_filter.dart';

class ReportProfitabilityRow {
  const ReportProfitabilityRow({
    required this.grouping,
    required this.label,
    required this.quantityMil,
    required this.revenueCents,
    required this.costCents,
    required this.profitCents,
    required this.marginBasisPoints,
    this.description,
    this.productId,
    this.variantId,
    this.categoryId,
    int? knownRevenueCents,
    this.knownCostCount = 1,
    this.missingCostCount = 0,
  }) : knownRevenueCents = knownRevenueCents ?? revenueCents;

  final ReportGrouping grouping;
  final String label;
  final String? description;
  final int? productId;
  final int? variantId;
  final int? categoryId;
  final int quantityMil;
  final int revenueCents;
  final int costCents;
  final int profitCents;
  final int marginBasisPoints;
  final int knownRevenueCents;
  final int knownCostCount;
  final int missingCostCount;

  bool get hasKnownCost => knownCostCount > 0;

  double get marginPercent => marginBasisPoints / 100;
}
