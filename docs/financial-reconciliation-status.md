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

A ordem de compatibilidade é aplicar a migração e disponibilizar o backend que reconhece a abertura antes dos clientes que a enviam. O checkout envia a abertura imutável em `sale.fiadoNote` v1. O servidor grava a venda, a nota e o evento na mesma transação. O pull inclui os identificadores originais da venda, cliente, nota e lançamento de abertura, a empresa, o valor original e as datas do aparelho. O SQLite aplica a abertura uma vez e desconta recebimentos por identidade. A reaplicação confere o histórico e preserva pagamentos pendentes. Cancelamentos e estornos entre aparelhos ainda exigem conciliação própria.

No upgrade do SQLite, a versão 41 confere a nota, o lançamento de abertura, a venda, o cliente e a fila original. A decisão fica em `fiado_origin_review`. Com evidência suficiente, o aparelho enfileira `fiadoNoteRecovery`. O servidor confere a origem contra o evento aceito na mesma empresa e dispositivo. O registro `FiadoNote` aponta para o dispositivo e evento de conferência. O evento preserva o vínculo com a venda original e sua decisão de aceite ou conflito. Histórico incompleto, caixa sem comprovação ou perda do dispositivo podem exigir conferência administrativa. A rotina não recupera vencimento ou identidade a partir do saldo.

O SQLite guarda eventos de fiado pendentes em `fiado_pull_pending` antes de salvar o cursor. O sincronizador tenta reaplicá-los após o pull, inclusive em ciclos sem novos eventos. A pendência mantém o diagnóstico parcial enquanto outras mudanças avançam. O teste HTTP integrado cobre o checkout, a hidratação do cliente via snapshot, o pull de abertura e recebimento, a recuperação histórica e o reenvio em bancos descartáveis. A validação em aparelhos físicos, a concorrência de duas filas offline e a apresentação separada dos saldos confirmado e local continuam pendentes.

Versões antigas que não conhecem `fiadoReceipt` não aplicam essa projeção ao histórico local. Seu saldo não deve ser tratado como atualizado até que haja um procedimento de recuperação ou atualização compatível.

Pagamentos de vendas com uso ou geração de haver permanecem em conflito até que o livro central possa comprovar os efeitos, inclusive para sessões antigas e pagamentos sem sessão identificada. Isso é uma limitação intencional de compatibilidade: não significa que a venda ou o pagamento foram conciliados.
