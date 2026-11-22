# Escopo de pagamentos e estado da reconciliação

## Checkout atual

O checkout operacional possui um único meio imediato por venda: `CheckoutInput.paymentMethod` é um único `PaymentMethod`, e `SqliteSaleRepository` grava `forma_pagamento` na venda e um recebimento imediato. O valor imediato corresponde ao total final menos haver usado, acrescido do troco explicitamente mantido em haver. O modelo não descreve uma divisão de uma mesma venda entre dinheiro, Pix e cartão. Portanto, criar interface e regras de venda com múltiplos meios é uma evolução separada; não se deve inventar alocações nem aceitar meios divergentes como se estivessem comprovados.

Isso não elimina recebimentos parciais de fiado por meios diferentes: cada recebimento é uma operação própria, registrada em `fiado_lancamentos` com seu meio de pagamento. Esses recebimentos continuam sujeitos à reconciliação e à autorização próprias.

Referências: `lib/modules/vendas/domain/entities/checkout_input.dart`, `lib/modules/vendas/data/sqlite_sale_repository.dart` e `lib/modules/fiado/data/sqlite_fiado_repository.dart`.

## Livro central de haver

As transações e o saldo de haver anteriores estão no SQLite (`customer_credit_transactions` e `clientes.credit_balance`). O backend ainda não tem uma origem autoritativa para importar esses saldos com segurança. A migração do livro central não cria contas para clientes existentes nem interpreta saldos locais desconhecidos como zero. A primitiva interna de abertura exige conferência, motivo, dono ou administrador e permissão específica, e não está exposta por HTTP nem conectada ao sync.

Antes de liberar débitos, créditos, fiado ou vendas com haver, é necessário sincronizar operações com identidades estáveis, tratar estornos e cancelamentos, validar a conversão explícita de excedentes e definir a reconciliação de saldos legados e conflitos entre aparelhos. Uma abertura administrativa não deve ser invocada automaticamente para evitar esses passos.

A migração é aditiva. O rollback da aplicação deve manter as novas tabelas e lançamentos; qualquer remoção posterior exige uma migração revisada e preservação prévia dos dados. Não aplicar em produção sem ensaio de migração, backup e validação operacional separados.

## Sincronização operacional

O protocolo 2 distingue eventos materializados, duplicados e adiados. Um evento adiado permanece na fila SQLite, respeita um prazo antes do reenvio e é reprocessado pelo servidor com a mesma identidade e os mesmos dados originais. A confirmação só ocorre após a materialização. O cliente novo exige que o servidor confirme o protocolo 2; por isso, o backend compatível deve ser publicado primeiro. Caso encontre um backend antigo, o cliente mantém os eventos para tentativa posterior.

Clientes antigos continuam usando o protocolo 1. Como esse contrato não possui um estado pendente, uma dependência ausente é recusada explicitamente, sem confirmar uma operação que ainda não foi aplicada. A recuperação automática de eventos rejeitados por clientes antigos não está garantida e precisa ser homologada antes de liberar o PR. Este protocolo não substitui a reconciliação financeira nem comprova que aparelhos offline enviaram todos os eventos.

## Recebimentos legados

O endpoint legado de recebimentos de fiado serializa pagamentos por venda e verifica o saldo representado pelos registros `FiadoPayment`. O bloqueio impede que requisições simultâneas por esse endpoint ultrapassem o total conhecido, mas não prova que registros `FinancialEvent`, movimentos de caixa ou eventos ainda armazenados em outros aparelhos estejam conciliados. Assim, este endpoint isoladamente não é uma fonte autoritativa do saldo e não pode ser usado como evidência de fechamento conciliado. Registros históricos sem vínculo verificável permanecem para revisão; não são convertidos automaticamente em entradas do livro central.

Quando um evento histórico de fiado aponta para a venda, mas não corresponde em identidade, valor e meio a um recebimento registrado, novos recebimentos pelo endpoint legado são bloqueados para revisão. Essa checagem não encontra eventos sem vínculo de venda e não substitui um protocolo transacional compartilhado entre as duas rotas.

### Procedimento administrativo ainda necessário

O recebimento operacional também mantém pagamentos e eventos históricos sem correspondência em conflito. A resolução deve apresentar, por empresa e venda, as identidades, valores, meios, datas e vínculos disponíveis, incluindo caixa e aparelho quando identificáveis. Proprietário ou administrador com permissão específica deverá registrar evidência, decisão e justificativa em auditoria imutável. Uma transação deverá validar novamente a revisão, criar somente vínculos sustentados pela evidência e reprocessar a pendência; mera marcação como revisado não pode alterar saldo nem liberar a operação. Casos sem evidência suficiente permanecem pendentes. Essa interface e sua API ainda não foram implementadas.

### Novo recebimento operacional

O evento `fiadoReceipt` registra pagamento, evento financeiro e movimento de caixa vinculados na mesma transação do servidor, para caixa V3 e sem excedente. O SQLite preserva o evento junto à alteração local da dívida. A ausência da venda central adia o evento; divergência de saldo gera conflito. Excedentes, mesmo quando explicitamente autorizados no aparelho, aguardam integração com o livro de haver. Dados de outros aparelhos ainda offline não são conhecidos pelo servidor; novos conflitos devem ser resolvidos sem apagar a operação local.

APKs anteriores que enviam somente `cashMovement` para recebimento de fiado em caixa V3 passam a receber conflito explícito, pois esse evento não comprova qual dívida foi paga. A operação local deve ser preservada para revisão; não existe ainda conversão automática dos eventos antigos. O backend compatível precisa anteceder qualquer cliente que emita `fiadoReceipt`, e esse conjunto não está liberado para implantação.

O teste integrado optativo em `cash-workspace.http.integration.test.ts` executa `test/fiado_cross_stack_test.dart`, transportando o evento real do SQLite para a API local. Exige `TATUZIN_RUN_CROSS_STACK=true`, `FLUTTER_BIN` apontando para o executável Flutter e as variáveis usuais de teste backend; o executor verifica que o PostgreSQL configurado é o banco descartável local esperado. O teste cria uma empresa e dois clientes de teste, consulta contas a receber antes e depois e simula perda da confirmação antes do reenvio.

O pull operacional agora oferece uma projeção por recebimento confirmado e o aplicador SQLite acrescenta o lançamento ao histórico, sem substituir pagamentos locais pendentes. O teste integrado cobre aplicação e reenvio da projeção em um segundo SQLite cuja venda, cliente e dívida foram preparados previamente. O teste ainda invoca o pull e o aplicador diretamente: não demonstra o sincronizador automático completo em dois aparelhos.

A venda fiada importada pelo pull atual não cria a nota de fiado no segundo SQLite. O contrato anterior de venda não transmite todos os dados da nota, incluindo vencimento e identidade da dívida. Se a dívida estiver ausente, a aplicação do recebimento falha sem avançar o cursor; não é seguro inventá-la. Também continuam pendentes a apresentação separada de valores confirmados e locais e a validação de concorrência com duas filas reais. Um job isolado de CI foi preparado para o teste integrado existente, mas ainda precisa passar no GitHub Actions; ele não transforma o teste em uma validação do sincronizador automático completo.

Versões antigas que não conhecem `fiadoReceipt` não aplicam essa projeção ao histórico local. Seu saldo não deve ser tratado como atualizado até que haja um procedimento de recuperação ou atualização compatível.

Pagamentos de vendas com uso ou geração de haver permanecem em conflito até que o livro central possa comprovar os efeitos, inclusive para sessões antigas e pagamentos sem sessão identificada. Isso é uma limitação intencional de compatibilidade: não significa que a venda ou o pagamento foram conciliados.
