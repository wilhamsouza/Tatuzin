import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tatuzin/app/theme/app_theme.dart';
import 'package:tatuzin/modules/fiado/domain/entities/fiado_account.dart';
import 'package:tatuzin/modules/fiado/domain/entities/fiado_detail.dart';
import 'package:tatuzin/modules/fiado/presentation/pages/fiado_detail_page.dart';
import 'package:tatuzin/modules/fiado/presentation/providers/fiado_providers.dart';

void main() {
  for (final confirmed in <int?>[3000, null]) {
    testWidgets('quitação local com saldo central $confirmed', (tester) async {
      final date = DateTime(2026, 11, 26);
      final account = FiadoAccount(
        id: 1,
        uuid: 'note',
        saleId: 1,
        clientId: 1,
        clientName: 'Cliente',
        originalCents: 10000,
        openCents: 0,
        confirmedOpenCents: confirmed,
        pendingCents: 3000,
        disputedCents: 7000,
        dueDate: date,
        status: 'quitado',
        createdAt: date,
        updatedAt: date,
        settledAt: date,
        receiptNumber: 'F-100',
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            fiadoDetailProvider(1).overrideWith(
              (ref) async => FiadoDetail(account: account, entries: const []),
            ),
          ],
          child: MaterialApp(
            theme: AppTheme.light(),
            home: const FiadoDetailPage(fiadoId: 1),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Quitação local'), findsOneWidget);
      expect(find.text('Quitado'), findsNothing);
      expect(find.text('Saldo local estimado'), findsOneWidget);
      expect(find.text(r'R$ 0,00'), findsOneWidget);
      expect(
        find.text(
          confirmed == null
              ? 'Saldo central ainda não confirmado'
              : r'Confirmado na última sincronização: R$ 30,00',
        ),
        findsOneWidget,
      );
      expect(find.text(r'Aguardando sincronização: R$ 30,00'), findsOneWidget);
      expect(find.text(r'Em conflito ou rejeitado: R$ 70,00'), findsOneWidget);
    });
  }
}
