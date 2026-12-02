import 'report_customer_credit_summary.dart';
import 'report_payment_summary.dart';
import 'report_period.dart';
import 'report_sold_product_summary.dart';
import 'report_variant_summary.dart';

class ReportSummary {
  const ReportSummary({
    required this.period,
    required this.range,
    required this.totalSalesCents,
    required this.totalReceivedCents,
    required this.costOfGoodsSoldCents,
    required this.realizedProfitCents,
    this.isRealizedProfitAvailable = true,
    this.isRealizedProfitPartial = false,
    this.realizedProfitUnavailableReason,
    required this.salesCount,
    required this.pendingFiadoCents,
    required this.pendingFiadoCount,
    required this.cancelledSalesCount,
    required this.cancelledSalesCents,
    required this.totalPurchasedCents,
    required this.totalPurchasePaymentsCents,
    required this.totalPurchasePendingCents,
    required this.cashSalesReceivedCents,
    required this.fiadoReceiptsCents,
    required this.totalCreditGeneratedCents,
    required this.totalCreditUsedCents,
    required this.totalOutstandingCreditCents,
    required this.topCreditCustomers,
    required this.paymentSummaries,
    required this.soldProducts,
    required this.variantSummaries,
  });

  final ReportPeriod period;
  final ReportDateRange range;
  final int totalSalesCents;
  final int totalReceivedCents;
  final int costOfGoodsSoldCents;
  final int realizedProfitCents;
  final bool isRealizedProfitAvailable;
  final bool isRealizedProfitPartial;
  final String? realizedProfitUnavailableReason;
  final int salesCount;
  final int pendingFiadoCents;
  final int pendingFiadoCount;
  final int cancelledSalesCount;
  final int cancelledSalesCents;
  final int totalPurchasedCents;
  final int totalPurchasePaymentsCents;
  final int totalPurchasePendingCents;
  final int cashSalesReceivedCents;
  final int fiadoReceiptsCents;
  final int totalCreditGeneratedCents;
  final int totalCreditUsedCents;
  final int totalOutstandingCreditCents;
  final List<ReportCustomerCreditSummary> topCreditCustomers;
  final List<ReportPaymentSummary> paymentSummaries;
  final List<ReportSoldProductSummary> soldProducts;
  final List<ReportVariantSummary> variantSummaries;
}
