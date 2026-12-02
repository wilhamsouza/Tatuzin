import 'package:flutter/material.dart';

import '../../../core/network/owner_api_service.dart';
import '../../../core/widgets/owner_formatters.dart';

class OwnerFiadoConflictDialog extends StatefulWidget {
  const OwnerFiadoConflictDialog({super.key, required this.service});
  final OwnerApiService service;

  @override
  State<OwnerFiadoConflictDialog> createState() =>
      _OwnerFiadoConflictDialogState();
}

class _OwnerFiadoConflictDialogState extends State<OwnerFiadoConflictDialog> {
  bool _resolved = false;
  late Future<List<Map<String, dynamic>>> _items;

  @override
  void initState() {
    super.initState();
    _load();
  }

  void _load() {
    _items = widget.service.getFiadoConflicts(resolved: _resolved);
  }

  Future<void> _review(Map<String, dynamic> item) async {
    final updated = await showDialog<bool>(
      context: context,
      builder: (_) => _ReviewPayment(service: widget.service, item: item),
    );
    if (mounted && updated == true) setState(_load);
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Conciliação de recebimentos de fiado'),
    scrollable: true,
    content: SizedBox(
      width: 560,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SwitchListTile(
            title: const Text('Mostrar decisões registradas'),
            value: _resolved,
            onChanged: (value) => setState(() {
              _resolved = value;
              _load();
            }),
          ),
          FutureBuilder(
            future: _items,
            builder: (context, snapshot) {
              if (snapshot.connectionState != ConnectionState.done) {
                return const CircularProgressIndicator();
              }
              if (snapshot.hasError) {
                return SelectableText(snapshot.error.toString());
              }
              final items = snapshot.data ?? [];
              if (items.isEmpty) {
                return const Text('Nenhum recebimento nesta situação.');
              }
              return Column(
                children: [
                  for (final item in items)
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.all(12),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              "${item['customer']?['name'] ?? 'Cliente a conferir'} • ${_money(item['localReceipt']['amountCents'])}",
                              style: Theme.of(context).textTheme.titleMedium,
                            ),
                            Text(
                              "Registrado por ${item['employee']['name']} • ${item['device']['deviceLabel'] ?? 'Aparelho'}",
                            ),
                            SelectableText(
                              "Caixa ${item['cash']?['localUuid'] ?? 'a conferir'} • ${item['localReceipt']['paymentMethod']}",
                            ),
                            SelectableText(
                              "Nota ${item['sale']?['noteUuid'] ?? 'a conferir'} • saldo central ${_money(item['sale']?['confirmedOpenCents'])}",
                            ),
                            if (!_resolved) ...[
                              const Text(
                                'Entrada de dinheiro aguarda verificação.',
                              ),
                              TextButton(
                                onPressed: () => _review(item),
                                child: const Text('Registrar conferência'),
                              ),
                            ] else ...[
                              Text(
                                _decisionLabel(item['resolution']?['decision']),
                              ),
                              SelectableText(
                                "${item['resolution']?['reason']} • ${item['resolution']?['evidenceReference']}",
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                ],
              );
            },
          ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Fechar'),
      ),
    ],
  );
}

String _money(Object? value) =>
    value is int ? OwnerFormatters.moneyFromCents(value) : 'a conferir';

String _decisionLabel(Object? decision) => switch (decision) {
  'NOT_RECEIVED' => 'Recebimento não ocorreu',
  'REFUNDED_EXTERNALLY' => 'Valor integral devolvido fora deste caixa',
  'CREDIT_AUTHORIZED' => 'Haver autorizado pelo cliente',
  _ => 'Decisão indisponível',
};

class _ReviewPayment extends StatefulWidget {
  const _ReviewPayment({required this.service, required this.item});
  final OwnerApiService service;
  final Map<String, dynamic> item;

  @override
  State<_ReviewPayment> createState() => _ReviewPaymentState();
}

class _ReviewPaymentState extends State<_ReviewPayment> {
  final _form = GlobalKey<FormState>();
  final _reason = TextEditingController();
  final _evidence = TextEditingController();
  final _reference = TextEditingController();
  String? _decision;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _reason.dispose();
    _evidence.dispose();
    _reference.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_decision == null || !_form.currentState!.validate()) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    final id = widget.item['id'] as String;
    final amount = widget.item['localReceipt']['amountCents'];
    try {
      await widget.service.resolveFiadoConflict(id, {
        'requestId': id,
        'decision': _decision,
        'reason': _reason.text.trim(),
        'evidenceReference': _evidence.text.trim(),
        if (_decision == 'REFUNDED_EXTERNALLY') ...{
          'refundReference': _reference.text.trim(),
          'refundedAmountCents': amount,
          'refundOutsideCashSession': true,
        },
        if (_decision == 'CREDIT_AUTHORIZED') ...{
          'consentReference': _reference.text.trim(),
          'receivedAmountCents': amount,
          'fundsConfirmedInSourceCash': true,
        },
      });
      if (mounted) Navigator.pop(context, true);
    } catch (error) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = error.toString();
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Conferir recebimento'),
    scrollable: true,
    content: SizedBox(
      width: 475,
      child: Form(
        key: _form,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            DropdownButtonFormField<String>(
              isExpanded: true,
              decoration: const InputDecoration(
                labelText: 'Resultado verificado',
              ),
              items: [
                for (final decision in [
                  'NOT_RECEIVED',
                  'REFUNDED_EXTERNALLY',
                  'CREDIT_AUTHORIZED',
                ])
                  DropdownMenuItem(
                    value: decision,
                    child: Text(_decisionLabel(decision)),
                  ),
              ],
              onChanged: _busy
                  ? null
                  : (value) => setState(() => _decision = value),
            ),
            TextFormField(
              controller: _reason,
              enabled: !_busy,
              maxLength: 500,
              decoration: const InputDecoration(labelText: 'Justificativa'),
              validator: (value) => (value?.trim().length ?? 0) < 8
                  ? 'Informe a justificativa da conferência.'
                  : null,
            ),
            _referenceField(_evidence, 'Referência da evidência'),
            if (_decision == 'REFUNDED_EXTERNALLY')
              _referenceField(_reference, 'Comprovante da devolução integral'),
            if (_decision == 'CREDIT_AUTHORIZED') ...[
              const Text(
                'Confirme o recebimento integral no caixa de origem e a autorização expressa do cliente.',
              ),
              _referenceField(
                _reference,
                'Referência da autorização do cliente',
              ),
            ],
            if (_error case final error?) Text(error),
          ],
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: _busy ? null : () => Navigator.pop(context),
        child: const Text('Voltar'),
      ),
      FilledButton(
        onPressed: _busy || _decision == null ? null : _save,
        child: const Text('Registrar decisão'),
      ),
    ],
  );

  Widget _referenceField(TextEditingController controller, String label) =>
      TextFormField(
        controller: controller,
        enabled: !_busy,
        maxLength: 180,
        decoration: InputDecoration(labelText: label),
        validator: (value) =>
            (value ?? '').trim().isEmpty ? 'Informe a referência.' : null,
      );
}

class OwnerExceptionalClosureDialog extends StatefulWidget {
  const OwnerExceptionalClosureDialog({super.key});

  @override
  State<OwnerExceptionalClosureDialog> createState() =>
      _OwnerExceptionalClosureDialogState();
}

class _OwnerExceptionalClosureDialogState
    extends State<OwnerExceptionalClosureDialog> {
  String _reason = '';

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Fechar com pendências de conciliação'),
    content: SizedBox(
      width: 450,
      child: TextField(
        decoration: const InputDecoration(
          labelText: 'Justificativa do fechamento excepcional',
        ),
        onChanged: (value) => setState(() => _reason = value.trim()),
        maxLength: 500,
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Voltar'),
      ),
      FilledButton(
        onPressed: _reason.length < 8
            ? null
            : () => Navigator.pop(context, _reason),
        child: const Text('Autorizar fechamento excepcional'),
      ),
    ],
  );
}
