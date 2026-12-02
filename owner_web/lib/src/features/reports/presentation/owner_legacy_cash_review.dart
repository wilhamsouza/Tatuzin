import 'package:flutter/material.dart';

import '../../../core/models/owner_models.dart';
import '../../../core/network/owner_api_service.dart';
import '../../../core/widgets/owner_formatters.dart';

class OwnerLegacyCashReview extends StatelessWidget {
  const OwnerLegacyCashReview({
    super.key,
    required this.recovery,
    required this.service,
    required this.newRequestId,
    required this.onReviewed,
  });

  final Map<String, dynamic> recovery;
  final OwnerApiService service;
  final String Function() newRequestId;
  final VoidCallback onReviewed;

  @override
  Widget build(BuildContext context) {
    final status = recovery['status'];
    final canClose = status == 'ADMINISTRATIVE_REVIEW_REQUIRED';
    final reviews = recovery['reviews'] as List? ?? const [];
    final sessionUuid = recovery['sessionUuid'] as String?;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Conferência de caixa legado',
          style: Theme.of(context).textTheme.titleMedium,
        ),
        if (canClose) const Text('Caixa aberto para conferência da origem.'),
        if (status == 'CLOSED_WITH_PENDING_RECONCILIATION')
          const Text('Encerrado com reconciliação pendente.'),
        for (final review in reviews)
          if (review is Map && review['audit'] is Map)
            _reviewSummary(review['audit'] as Map),
        if (sessionUuid != null)
          OutlinedButton(
            onPressed: () async {
              final saved = await showDialog<bool>(
                context: context,
                builder: (_) => _ReviewDialog(
                  requestId: newRequestId(),
                  canClose: canClose,
                  save: (input) => service.reviewLegacyCash(sessionUuid, input),
                ),
              );
              if (context.mounted && saved == true) onReviewed();
            },
            child: const Text('Registrar conferência do caixa legado'),
          ),
      ],
    );
  }

  Widget _reviewSummary(Map audit) {
    final input = audit['input'];
    if (input is! Map) return const SizedBox.shrink();
    final count = input['countedBalanceCents'];
    return ListTile(
      contentPadding: EdgeInsets.zero,
      title: Text(input['reason'] as String? ?? 'Conferência registrada'),
      subtitle: Text(
        'Evidência ${input['evidenceReference'] ?? 'indisponível'}'
        '${count is int ? ' · Contagem administrativa ${OwnerFormatters.moneyFromCents(count)}' : ''}',
      ),
    );
  }
}

class _ReviewDialog extends StatefulWidget {
  const _ReviewDialog({
    required this.requestId,
    required this.canClose,
    required this.save,
  });

  final String requestId;
  final bool canClose;
  final Future<Map<String, dynamic>> Function(Map<String, dynamic>) save;

  @override
  State<_ReviewDialog> createState() => _ReviewDialogState();
}

class _ReviewDialogState extends State<_ReviewDialog> {
  final _form = GlobalKey<FormState>();
  final _reason = TextEditingController();
  final _evidence = TextEditingController();
  final _count = TextEditingController();
  bool _close = false;
  bool _saving = false;
  String? _error;
  Map<String, dynamic>? _request;

  @override
  void dispose() {
    _reason.dispose();
    _evidence.dispose();
    _count.dispose();
    super.dispose();
  }

  int? _countedCents(String text) {
    final value = text.trim();
    if (!RegExp(r'^\d{1,8}([,.]\d{1,2})?$').hasMatch(value)) return null;
    final parts = value.replaceAll(',', '.').split('.');
    final reais = int.parse(parts.first);
    final cents = parts.length == 1 ? 0 : int.parse(parts[1].padRight(2, '0'));
    final amount = reais * 100 + cents;
    return amount <= 2147483647 ? amount : null;
  }

  Future<void> _submit() async {
    if (!_form.currentState!.validate()) return;
    final request =
        _request ??
        {
          'requestId': widget.requestId,
          'decision': _close
              ? 'CLOSED_WITH_PENDING_RECONCILIATION'
              : 'REVIEWED',
          'reason': _reason.text.trim(),
          'evidenceReference': _evidence.text.trim(),
          if (_close) 'countedBalanceCents': _countedCents(_count.text),
        };
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await widget.save(request);
      if (mounted) Navigator.pop(context, true);
    } on OwnerApiException catch (error) {
      if (!mounted) return;
      setState(() {
        _request = error.statusCode == null ? request : null;
        _error = error.message;
      });
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final frozen = _saving || _request != null;
    return AlertDialog(
      scrollable: true,
      title: const Text('Conferir caixa legado'),
      content: Form(
        key: _form,
        child: SizedBox(
          width: 460,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextFormField(
                controller: _reason,
                readOnly: frozen,
                maxLength: 500,
                decoration: const InputDecoration(labelText: 'Justificativa'),
                validator: (value) => (value?.trim().length ?? 0) < 8
                    ? 'Informe uma justificativa com pelo menos 8 caracteres.'
                    : null,
              ),
              TextFormField(
                controller: _evidence,
                readOnly: frozen,
                maxLength: 180,
                decoration: const InputDecoration(
                  labelText: 'Referência da evidência conferida',
                ),
                validator: (value) => (value?.trim().isEmpty ?? true)
                    ? 'Identifique a evidência.'
                    : null,
              ),
              if (widget.canClose)
                SwitchListTile(
                  title: const Text('Encerrar com reconciliação pendente'),
                  value: _close,
                  onChanged: frozen
                      ? null
                      : (value) => setState(() => _close = value),
                ),
              if (_close)
                TextFormField(
                  controller: _count,
                  readOnly: frozen,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  decoration: const InputDecoration(
                    labelText: r'Contagem administrativa em R$',
                  ),
                  validator: (value) => _countedCents(value ?? '') == null
                      ? 'Informe o total contado, por exemplo 120,50.'
                      : null,
                ),
              if (_error != null)
                Semantics(
                  liveRegion: true,
                  child: Text(
                    _error!,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.pop(context),
          child: const Text('Voltar'),
        ),
        FilledButton(
          onPressed: _saving ? null : _submit,
          child: Text(
            _close
                ? 'Registrar encerramento excepcional'
                : 'Registrar conferência',
          ),
        ),
      ],
    );
  }
}
