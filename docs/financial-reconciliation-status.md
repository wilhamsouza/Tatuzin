# Escopo de pagamentos e estado da reconciliação

## Checkout atual

O checkout operacional possui um único meio imediato por venda: `CheckoutInput.paymentMethod` é um único `PaymentMethod`, e `SqliteSaleRepository` grava `forma_pagamento` na venda e um recebimento imediato. O valor imediato corresponde ao total final menos haver usado, acrescido do troco explicitamente mantido em haver. O modelo não descreve uma divisão de uma mesma venda entre dinheiro, Pix e cartão. Portanto, criar interface e regras de venda com múltiplos meios é uma evolução separada; não se deve inventar alocações nem aceitar meios divergentes como se estivessem comprovados.

Isso não elimina recebimentos parciais de fiado por meios diferentes: cada recebimento é uma operação própria, registrada em `fiado_lancamentos` com seu meio de pagamento. Esses recebimentos continuam sujeitos à reconciliação e à autorização próprias.

Referências: `lib/modules/vendas/domain/entities/checkout_input.dart`, `lib/modules/vendas/data/sqlite_sale_repository.dart` e `lib/modules/fiado/data/sqlite_fiado_repository.dart`.

## Livro central de haver

As transações e o saldo de haver anteriores estão no SQLite (`customer_credit_transactions` e `clientes.credit_balance`). O backend ainda não tem uma origem autoritativa para importar esses saldos com segurança. A migração do livro central não cria contas para clientes existentes nem interpreta saldos locais desconhecidos como zero. A primitiva interna de abertura exige conferência, motivo, dono ou administrador e permissão específica, e não está exposta por HTTP nem conectada ao sync.

Antes de liberar débitos, créditos, fiado ou vendas com haver, é necessário sincronizar operações com identidades estáveis, tratar estornos e cancelamentos, validar a conversão explícita de excedentes e definir a reconciliação de saldos legados e conflitos entre aparelhos. Uma abertura administrativa não deve ser invocada automaticamente para evitar esses passos.

A migração é aditiva. O rollback da aplicação deve manter as novas tabelas e lançamentos; qualquer remoção posterior exige uma migração revisada e preservação prévia dos dados. Não aplicar em produção sem ensaio de migração, backup e validação operacional separados.
