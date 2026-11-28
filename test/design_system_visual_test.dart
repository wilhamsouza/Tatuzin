import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tatuzin_design_system/tatuzin_design_system.dart';

void main() {
  setUpAll(() async {
    await (FontLoader('NotoSans')
          ..addFont(rootBundle.load('assets/fonts/NotoSans-Regular.ttf'))
          ..addFont(rootBundle.load('assets/fonts/NotoSans-Bold.ttf')))
        .load();
    await (FontLoader(
      'MaterialIcons',
    )..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'))).load();
  });

  for (final dark in [false, true]) {
    final mode = dark ? 'dark' : 'light';
    final theme = dark ? AppTheme.dark() : AppTheme.light();
    test('contraste AA dos tokens $mode', () {
      final scheme = theme.colorScheme;
      final colors = theme.extension<AppColorTokens>()!;
      void contrast(Color foreground, Color background) {
        final a = foreground.computeLuminance();
        final b = background.computeLuminance();
        final ratio = (a > b ? a + .05 : b + .05) / (a > b ? b + .05 : a + .05);
        expect(
          ratio,
          greaterThanOrEqualTo(4.5),
          reason: '$foreground sobre $background',
        );
      }

      contrast(scheme.onSurface, colors.cardBackground);
      contrast(scheme.onSurfaceVariant, colors.pageBackground);
      contrast(scheme.onPrimary, scheme.primary);
      for (final tone in [
        colors.brand,
        colors.info,
        colors.success,
        colors.warning,
        colors.danger,
      ]) {
        contrast(tone.onBase, tone.base);
        contrast(tone.onSurface, tone.surface);
      }
    });

    for (final width in [320.0, 390.0, 768.0, 1280.0]) {
      testWidgets('componentes $mode largura $width com fonte ampliada', (
        tester,
      ) async {
        tester.view.physicalSize = Size(width, 1100);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await tester.pumpWidget(
          MaterialApp(
            theme: theme,
            home: MediaQuery(
              data: MediaQueryData(
                size: Size(width, 1100),
                textScaler: TextScaler.linear(width == 320 ? 2 : 1),
              ),
              child: const RepaintBoundary(
                key: ValueKey('components'),
                child: Scaffold(body: _Components()),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        if (width == 390 || width == 320) {
          await expectLater(
            find.byKey(const ValueKey('components')),
            matchesGoldenFile('goldens/components-$mode-${width.toInt()}.png'),
          );
        }
        await tester.tap(find.text('Fiado'));
        await tester.pumpAndSettle();
        expect(find.text('Todos'), findsOneWidget);
        expect(find.text('Nenhuma movimentação de fiado.'), findsOneWidget);
        await tester.tap(find.text('Todos'));
        await tester.pumpAndSettle();
        expect(find.text('Venda em dinheiro'), findsOneWidget);
        await tester.tap(find.text('Conferir caixa'));
        await tester.pumpAndSettle();
        expect(find.byType(AlertDialog), findsOneWidget);
        expect(tester.takeException(), isNull);
        await tester.tap(find.text('Voltar'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Ver filtros'));
        await tester.pumpAndSettle();
        expect(find.text('Filtros de movimentações'), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }
  }
}

class _Components extends StatefulWidget {
  const _Components();
  @override
  State<_Components> createState() => _ComponentsState();
}

class _ComponentsState extends State<_Components> {
  bool fiado = false;
  @override
  Widget build(BuildContext context) => ListView(
    padding: EdgeInsets.all(context.appLayout.pagePadding),
    children: [
      AppSectionCard(
        title: 'Movimentações e conferência do caixa',
        subtitle: 'Resumo do período selecionado',
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'R\$ 1.250,00',
              style: Theme.of(context).textTheme.headlineSmall,
            ),
            const SizedBox(height: 12),
            const Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                AppStatusBadge(
                  label: 'Recebido',
                  tone: AppStatusTone.success,
                  icon: Icons.check_circle_outline,
                ),
                AppStatusBadge(label: 'Pendente', tone: AppStatusTone.warning),
                AppStatusBadge(label: 'Cancelado', tone: AppStatusTone.danger),
                AppStatusBadge(label: 'Informação', tone: AppStatusTone.info),
              ],
            ),
          ],
        ),
      ),
      const SizedBox(height: 12),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          ChoiceChip(
            label: const Text('Todos'),
            selected: !fiado,
            onSelected: (_) => setState(() => fiado = false),
          ),
          ChoiceChip(
            label: const Text('Fiado'),
            selected: fiado,
            onSelected: (_) => setState(() => fiado = true),
          ),
          const Chip(
            label: Text('Dinheiro'),
            avatar: Icon(Icons.payments_outlined),
          ),
        ],
      ),
      const SizedBox(height: 12),
      AppCard(
        child: Text(
          fiado ? 'Nenhuma movimentação de fiado.' : 'Venda em dinheiro',
        ),
      ),
      const SizedBox(height: 12),
      const AppInput(
        labelText: 'Valor contado',
        hintText: '0,00',
        prefixIcon: Icon(Icons.payments_outlined),
      ),
      const SizedBox(height: 12),
      AppButton.primary(
        label: 'Conferir caixa',
        icon: Icons.check_rounded,
        expand: true,
        onPressed: () => showDialog<void>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('Conferência do caixa'),
            content: const Text('Confira os valores informados.'),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('Voltar'),
              ),
            ],
          ),
        ),
      ),
      const SizedBox(height: 12),
      AppButton.secondary(
        label: 'Ver filtros',
        icon: Icons.filter_list_rounded,
        expand: true,
        onPressed: () => showModalBottomSheet<void>(
          context: context,
          builder: (context) => SafeArea(
            child: Padding(
              padding: EdgeInsets.all(context.appLayout.sheetPadding),
              child: Text(
                'Filtros de movimentações',
                style: Theme.of(context).textTheme.titleLarge,
              ),
            ),
          ),
        ),
      ),
      const SizedBox(height: 12),
      const AppButton.primary(label: 'Indisponível', expand: true),
    ],
  );
}
