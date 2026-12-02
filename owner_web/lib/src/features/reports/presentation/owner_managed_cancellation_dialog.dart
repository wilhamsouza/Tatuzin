import 'package:flutter/material.dart';

import '../../../core/network/owner_api_service.dart';
import '../../../core/widgets/owner_formatters.dart';

class OwnerManagedCancellationDialog extends StatefulWidget {
  const OwnerManagedCancellationDialog({
    super.key,
    required this.service,
    required this.saleId,
    required this.requestId,
  });

  final OwnerApiService service;
  final String saleId;
  final String requestId;

  @override
  State<OwnerManagedCancellationDialog> createState() =>
      _OwnerManagedCancellationDialogState();
}

class _OwnerManagedCancellationDialogState
    extends State<OwnerManagedCancellationDialog> {
  late final Future<Map<String, dynamic>> _preview;
  final _form = GlobalKey<FormState>();
  final _reason = TextEditingController();
  final _stockEvidence = TextEditingController();
  final _refundEvidence = TextEditingController();
  final _inventory = <String>{};
  final _returnQuantities = <String, int>{};
  String? _method;
  String? _destination;
  String? _error;
  bool _refunded = false;
  bool _confirmedStock = false;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _preview = widget.service.previewManagedCancellation(widget.saleId).then((
      data,
    ) {
      final reason = data['request']?['reason'];
      if (mounted && reason is String) _reason.text = reason;
      return data;
    });
  }

  @override
  void dispose() {
    _reason.dispose();
    _stockEvidence.dispose();
    _refundEvidence.dispose();
    super.dispose();
  }

  Future<void> _save(Map<String, dynamic> data) async {
    if (!_form.currentState!.validate() || !_confirmedStock) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final amount = data['refundAmountCents'] as int?;
      final items = (data['items'] as List).where(
        (item) => _inventory.contains(item['id']),
      );
      final confirmed = _refunded && amount != null && amount > 0;
      final response = await widget.service.cancelManagedSale(widget.saleId, {
        'disposition': {
          'kind': items.isEmpty ? 'NO_STOCK_RETURN' : 'RETURNED',
          'evidenceReference': _stockEvidence.text.trim(),
          if (items.isNotEmpty)
            'items': [
              for (final item in items)
                {
                  'deductionId': item['id'],
                  'quantityMil':
                      _returnQuantities[item['id']] ?? item['quantityMil'],
                },
            ],
        },
        'refund': {
          'requestId': data['request']?['requestId'] ?? widget.requestId,
          'reason': _reason.text.trim(),
          'refundConfirmed': confirmed,
          if (confirmed) ...{
            'refundedAmountCents': amount,
            'refundMethod': _method,
            'refundReference': _refundEvidence.text.trim(),
            if (_method == 'dinheiro' && _destination != null)
              'refundCashSessionUuid': _destination,
          },
        },
      });
      if (mounted) {
        Navigator.pop(
          context,
          response['status'] == 'PENDING'
              ? 'Cancelamento registrado para conferência.'
              : 'Cancelamento registrado.',
        );
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _error = error.toString();
          _busy = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: _preview,
    builder: (context, snapshot) {
      final data = snapshot.data;
      final amount = data?['refundAmountCents'] as int?;
      return AlertDialog(
        title: const Text('Conferir cancelamento da venda'),
        scrollable: true,
        content: SizedBox(
          width: 520,
          child: data == null
              ? snapshot.hasError
                    ? Text(snapshot.error.toString())
                    : const Center(child: CircularProgressIndicator())
              : Form(
                  key: _form,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      TextFormField(
                        controller: _reason,
                        readOnly: data['request'] != null,
                        enabled: !_busy,
                        maxLength: 500,
                        decoration: const InputDecoration(
                          labelText: 'Justificativa',
                        ),
                        validator: (value) => (value?.trim().length ?? 0) < 8
                            ? 'Informe a justificativa.'
                            : null,
                      ),
                      SwitchListTile(
                        title: const Text('Conferi a devolução de mercadorias'),
                        value: _confirmedStock,
                        onChanged: _busy
                            ? null
                            : (value) =>
                                  setState(() => _confirmedStock = value),
                      ),
                      for (final item in data['items'] as List) ...[
                        CheckboxListTile(
                          value: _inventory.contains(item['id']),
                          title: Text(
                            "${item['product']?['name'] ?? 'Produto'} • ${OwnerFormatters.quantityFromMil(item['quantityMil'] as int)}",
                          ),
                          subtitle: const Text(
                            'Mercadoria recebida no estoque',
                          ),
                          onChanged: !_confirmedStock || _busy
                              ? null
                              : (value) => setState(() {
                                  if (value == true) {
                                    _inventory.add(item['id'] as String);
                                  } else {
                                    _inventory.remove(item['id']);
                                    _returnQuantities.remove(item['id']);
                                  }
                                }),
                        ),
                        if (_inventory.contains(item['id']))
                          _returnedQuantity(
                            item['id'] as String,
                            item['quantityMil'] as int,
                          ),
                      ],
                      _evidence(
                        _stockEvidence,
                        'Referência da conferência de mercadorias',
                      ),
                      if (amount == null)
                        const Text(
                          'Os pagamentos da venda exigem conferência antes de concluir.',
                        ),
                      if (amount != null && amount > 0) ...[
                        SwitchListTile(
                          title: Text(
                            'Devolvi ${OwnerFormatters.moneyFromCents(amount)} ao cliente',
                          ),
                          value: _refunded,
                          onChanged: _busy
                              ? null
                              : (value) => setState(() => _refunded = value),
                        ),
                        if (_refunded) ...[
                          DropdownButtonFormField<String>(
                            decoration: const InputDecoration(
                              labelText: 'Meio efetivo da devolução',
                            ),
                            items: const [
                              DropdownMenuItem(
                                value: 'dinheiro',
                                child: Text('Dinheiro'),
                              ),
                              DropdownMenuItem(
                                value: 'pix',
                                child: Text('Pix'),
                              ),
                              DropdownMenuItem(
                                value: 'cartao',
                                child: Text('Cartão'),
                              ),
                            ],
                            onChanged: _busy
                                ? null
                                : (value) => setState(() {
                                    _method = value;
                                    _destination = null;
                                  }),
                            validator: (value) =>
                                value == null ? 'Escolha o meio.' : null,
                          ),
                          if (_method == 'dinheiro')
                            DropdownButtonFormField<String>(
                              decoration: const InputDecoration(
                                labelText: 'Caixa que forneceu o dinheiro',
                              ),
                              items: [
                                for (final cash in data['destinations'] as List)
                                  DropdownMenuItem(
                                    value: cash['localUuid'] as String,
                                    child: Text(
                                      cash['user']?['name'] as String? ??
                                          'Caixa',
                                    ),
                                  ),
                              ],
                              onChanged: _busy
                                  ? null
                                  : (value) =>
                                        setState(() => _destination = value),
                              validator: (value) => value == null
                                  ? 'Selecione o caixa aberto.'
                                  : null,
                            ),
                          _evidence(
                            _refundEvidence,
                            'Comprovante da devolução',
                          ),
                        ],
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
            onPressed: _busy || !_confirmedStock || data == null
                ? null
                : () => _save(data),
            child: const Text('Registrar'),
          ),
        ],
      );
    },
  );

  Widget _returnedQuantity(String id, int soldMil) => TextFormField(
    key: ValueKey('returned-quantity-$id'),
    initialValue: (soldMil / 1000).toStringAsFixed(3).replaceAll('.', ','),
    enabled: !_busy,
    keyboardType: const TextInputType.numberWithOptions(decimal: true),
    decoration: const InputDecoration(labelText: 'Quantidade devolvida'),
    validator: (value) {
      final quantity = _parseQuantity(value ?? '');
      return quantity == null || quantity <= 0 || quantity > soldMil
          ? 'Informe uma quantidade positiva até o total da baixa.'
          : null;
    },
    onChanged: (value) {
      final quantity = _parseQuantity(value);
      if (quantity != null) _returnQuantities[id] = quantity;
    },
  );

  int? _parseQuantity(String value) {
    final trimmed = value.trim();
    if (!RegExp(r'^\d{1,7}([,.]\d{1,3})?$').hasMatch(trimmed)) return null;
    final parts = trimmed.replaceAll(',', '.').split('.');
    return int.parse(parts[0]) * 1000 +
        (parts.length == 1 ? 0 : int.parse(parts[1].padRight(3, '0')));
  }

  Widget _evidence(TextEditingController controller, String label) =>
      TextFormField(
        controller: controller,
        enabled: !_busy,
        maxLength: 180,
        decoration: InputDecoration(labelText: label),
        validator: (value) =>
            (value ?? '').trim().isEmpty ? 'Informe a referência.' : null,
      );
}
