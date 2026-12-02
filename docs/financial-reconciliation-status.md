# Escopo de pagamentos e estado da reconciliação

## Checkout atual

O checkout operacional possui um único meio imediato por venda: `CheckoutInput.paymentMethod` é um único `PaymentMethod`, e `SqliteSaleRepository` grava `forma_pagamento` na venda e um recebimento imediato. O valor imediato corresponde ao total final menos haver usado, acrescido do troco explicitamente mantido em haver. O modelo não descreve uma divisão de uma mesma venda entre dinheiro, Pix e cartão. Portanto, criar interface e regras de venda com múltiplos meios é uma evolução separada; não se deve inventar alocações nem aceitar meios divergentes como se estivessem comprovados.

Isso não elimina recebimentos parciais de fiado por meios diferentes: cada recebimento é uma operação própria, registrada em `fiado_lancamentos` com seu meio de pagamento. Esses recebimentos continuam sujeitos à reconciliação e à autorização próprias.

Referências: `lib/modules/vendas/domain/entities/checkout_input.dart`, `lib/modules/vendas/data/sqlite_sale_repository.dart` e `lib/modules/fiado/data/sqlite_fiado_repository.dart`.

## Livro central de haver

As transações e o saldo de haver anteriores estão no SQLite (`customer_credit_transactions` e `clientes.credit_balance`). O backend ainda não tem uma origem autoritativa para importar esses saldos com segurança. A migração do livro central não cria contas para clientes existentes nem interpreta saldos locais desconhecidos como zero. A abertura central exige conferência, justificativa, referência da evidência e uma conta de proprietário ou administrador com permissão para escrever em clientes. A rota administrativa é descrita abaixo.

O checkout usa o saldo confirmado da conta central, reserva os débitos locais e sincroniza o troco autorizado com identidades estáveis. A conferência administrativa continua necessária para os saldos anteriores à abertura central.

A migração é aditiva. O rollback da aplicação deve manter as novas tabelas e lançamentos; qualquer remoção posterior exige uma migração revisada e preservação prévia dos dados. Não aplicar em produção sem ensaio de migração, backup e validação operacional separados.

## Sincronização operacional

O protocolo 2 distingue eventos materializados, duplicados e adiados. Um evento adiado permanece na fila SQLite, respeita um prazo antes do reenvio e é reprocessado pelo servidor com a mesma identidade e os mesmos dados originais. A confirmação só ocorre após a materialização. O cliente novo exige que o servidor confirme o protocolo 2; por isso, o backend compatível deve ser publicado primeiro. Caso encontre um backend antigo, o cliente mantém os eventos para tentativa posterior.

Clientes antigos continuam usando o protocolo 1. Como esse contrato não possui um estado pendente, uma dependência ausente é recusada explicitamente, sem confirmar uma operação que ainda não foi aplicada. A recuperação automática de eventos rejeitados por clientes antigos não está garantida e precisa ser homologada antes de liberar o PR. Este protocolo não substitui a reconciliação financeira nem comprova que aparelhos offline enviaram todos os eventos.

## Recebimentos legados

O endpoint legado de recebimentos de fiado serializa pagamentos por venda e verifica o saldo representado pelos registros `FiadoPayment`. O bloqueio impede que requisições simultâneas por esse endpoint ultrapassem o total conhecido, mas não prova que registros `FinancialEvent`, movimentos de caixa ou eventos ainda armazenados em outros aparelhos estejam conciliados. Assim, este endpoint isoladamente não é uma fonte autoritativa do saldo e não pode ser usado como evidência de fechamento conciliado. Registros históricos sem vínculo verificável permanecem para revisão; não são convertidos automaticamente em entradas do livro central.

Quando um evento histórico de fiado aponta para a venda, mas não corresponde em identidade, valor e meio a um recebimento registrado, novos recebimentos pelo endpoint legado são bloqueados para revisão. Essa checagem não encontra eventos sem vínculo de venda e não substitui um protocolo transacional compartilhado entre as duas rotas.

### Procedimento administrativo ainda necessário

O recebimento operacional também mantém pagamentos e eventos históricos sem correspondência em conflito. A resolução deve apresentar, por empresa e venda, as identidades, valores, meios, datas e vínculos disponíveis, incluindo caixa e aparelho quando identificáveis. Proprietário ou administrador com permissão específica deverá registrar evidência, decisão e justificativa em auditoria imutável. Uma transação deverá validar novamente a revisão, criar somente vínculos sustentados pela evidência e reprocessar a pendência; mera marcação como revisado não pode alterar saldo nem liberar a operação. Casos sem evidência suficiente permanecem pendentes. A seção de conciliação administrativa descreve o fluxo que já está disponível para recebimentos contestados. A regularização do histórico sem procedência continua pendente.

### Novo recebimento operacional

O evento `fiadoReceipt` registra pagamento, evento financeiro e movimento de caixa vinculados na mesma transação do servidor, para caixa V3 e sem excedente. O SQLite preserva o evento junto à alteração local da dívida. A ausência da venda central adia o evento; divergência de saldo gera conflito. Excedentes, mesmo quando explicitamente autorizados no aparelho, aguardam integração com o livro de haver. Dados de outros aparelhos ainda offline não são conhecidos pelo servidor; novos conflitos devem ser resolvidos sem apagar a operação local.

APKs anteriores que enviam somente `cashMovement` para recebimento de fiado em caixa V3 passam a receber conflito explícito, pois esse evento não comprova qual dívida foi paga. A operação local deve ser preservada para revisão; não existe ainda conversão automática dos eventos antigos. O backend compatível precisa anteceder qualquer cliente que emita `fiadoReceipt`, e esse conjunto não está liberado para implantação.

O teste integrado optativo em `cash-workspace.http.integration.test.ts` executa `test/fiado_cross_stack_test.dart`, transportando o evento real do SQLite para a API local. Exige `TATUZIN_RUN_CROSS_STACK=true`, `FLUTTER_BIN` apontando para o executável Flutter e as variáveis usuais de teste backend; o executor verifica que o PostgreSQL configurado é o banco descartável local esperado. O teste cria uma empresa e dois clientes de teste, consulta contas a receber antes e depois e simula perda da confirmação antes do reenvio.

A ordem de compatibilidade é aplicar a migração e disponibilizar o backend que reconhece a abertura antes dos clientes que a enviam. O checkout envia a abertura imutável em `sale.fiadoNote` v1. O servidor grava a venda, a nota e o evento na mesma transação. O pull inclui os identificadores originais da venda, cliente, nota e lançamento de abertura, a empresa, o valor original e as datas do aparelho. O SQLite aplica a abertura uma vez e desconta recebimentos por identidade. A reaplicação confere o histórico e preserva pagamentos pendentes. Cancelamentos e estornos entre aparelhos ainda exigem conciliação própria.

No upgrade do SQLite, a versão 41 confere a nota, o lançamento de abertura, a venda, o cliente e a fila original. A decisão fica em `fiado_origin_review`. Com evidência suficiente, o aparelho enfileira `fiadoNoteRecovery`. O servidor confere a origem contra o evento aceito na mesma empresa e dispositivo. O registro `FiadoNote` aponta para o dispositivo e evento de conferência. O evento preserva o vínculo com a venda original e sua decisão de aceite ou conflito. Histórico incompleto, caixa sem comprovação ou perda do dispositivo podem exigir conferência administrativa. A rotina não recupera vencimento ou identidade a partir do saldo.

O SQLite guarda eventos de fiado pendentes em `fiado_pull_pending` antes de salvar o cursor. O sincronizador tenta reaplicá-los após o pull, inclusive em ciclos sem novos eventos. A pendência mantém o diagnóstico parcial enquanto outras mudanças avançam. O teste HTTP integrado cobre o checkout, a hidratação do cliente via snapshot, o pull de abertura e recebimento, a recuperação histórica e o reenvio em bancos descartáveis. A validação em aparelhos físicos continua pendente.

Versões antigas que não conhecem `fiadoReceipt` não aplicam essa projeção ao histórico local. Seu saldo não deve ser tratado como atualizado até que haja um procedimento de recuperação ou atualização compatível.

Pagamentos de vendas com uso ou geração de haver permanecem em conflito até que o livro central possa comprovar os efeitos, inclusive para sessões antigas e pagamentos sem sessão identificada. Isso é uma limitação intencional de compatibilidade: não significa que a venda ou o pagamento foram conciliados.

## Duas filas financeiras offline

O teste HTTP de concorrência cria uma nota de R$ 100, dois participantes de um caixa V3 e dois SQLite independentes. Cada instância do sincronizador operacional Flutter registra o pagamento localmente e usa a API e o PostgreSQL descartáveis. O teste inclui as duas ordens sequenciais, duas requisições liberadas em paralelo e a perda da resposta HTTP após o commit do servidor.

| Recebimentos offline | Efeitos confirmados no servidor | Resultado após o pull |
| --- | --- | --- |
| R$ 40 e R$ 30 | Dois pagamentos, dois eventos financeiros e dois movimentos de caixa vinculados | Ambos os SQLite mostram R$ 30 |
| R$ 70 e R$ 70 | Um pagamento, um evento financeiro e um movimento vinculado | Ambos mostram R$ 30. O aparelho que recebeu o conflito conserva o lançamento de R$ 70 e seu movimento para conferência |

O saldo confirmado é o último saldo de pagamentos observado no servidor para a nota identificada. A versão 42 do SQLite começa com o confirmado desconhecido e mantém o estimado local disponível offline. O detalhe da nota mostra os valores pendentes e contestados. O pull confere a identidade do pagamento local, marca o lançamento e recalcula a estimativa na mesma transação. Um pagamento em conflito sai da estimativa e permanece no histórico. A comprovação cobre o saldo da nota e seus vínculos de caixa. O destino do dinheiro recebido no aparelho em conflito ainda depende de conferência.

### Evidência para a abertura histórica

A recuperação automática exige continuidade da sessão. O servidor registra no evento a sessão autenticada, validada em banco, junto da empresa, do usuário e do aparelho. Uma renovação que preserva a sessão mantém o vínculo. Um novo login, mesmo na mesma instalação, gera outra sessão e exige conferência administrativa. Os eventos anteriores à migração têm o vínculo desconhecido. O reprocessamento usa a procedência registrada ao receber o evento. Essa evidência identifica a sessão operacional e não constitui atestado de hardware.

### Cancelamentos e estornos

O cancelamento local da venda grava, em uma transação SQLite, a mudança de estado e as compensações aplicáveis de caixa, fiado e haver. Para fiado, preserva os recebimentos, agrupa a devolução pelo meio de pagamento comprovado e acrescenta o lançamento de cancelamento. A segunda tentativa encontra a venda cancelada. O estorno local de haver mantém o lançamento original e grava uma compensação ligada a ele por `reversed_transaction_id`. O serviço legado de vendas no servidor mantém a data da primeira transição para cancelada, inclusive em chamadas concorrentes. A rota legada de evento financeiro admite `sale_canceled` e `fiado_payment`. A atualização legada de status, por si só, não registra a autoria nem as compensações necessárias para conciliar uma venda cancelada entre aparelhos. A rota administrativa de estorno por recebimento sincroniza revisões da nota para os aparelhos.

A rota anterior de cancelamento continua disponível para notas sem pagamentos ou estoque. O contrato gerenciado na seção de continuidade cobre vendas pagas e mercadorias devolvidas com comprovação. Quando o cancelamento obtém a trava antes de um recebimento, o recebimento vira conflito.

## Conciliação administrativa do fiado

No painel **Caixa**, a ação **Consultar recebimentos contestados** apresenta o lançamento local, meio, valor, cliente, nota, saldo confirmado, funcionário, aparelho e caixa. A decisão exige proprietário ou administrador da empresa com permissões de relatórios avançados e gestão de funcionários. Para haver, também exige permissão de escrita em clientes.

- **Recebimento não ocorreu** encerra a pendência com evidência e justificativa.
- **Devolvido fora do caixa** exige comprovante de devolução integral. A decisão documenta uma devolução já realizada e preserva os movimentos financeiros do caixa de origem.
- **Haver autorizado** exige prova do recebimento integral, autorização expressa do cliente, conta central previamente conferida e caixa de origem aberto. Registra crédito e entrada vinculada no caixa sem reduzir a nota. O checkout de uma empresa com haver central conferido pode utilizar o crédito após receber o saldo confirmado.

O servidor preserva o conflito e o evento originais. A decisão é idempotente por conflito, registra autor, aparelho, sessão e evidência e é projetada ao aparelho de origem. O suporte genérico não encerra esses conflitos. Pagamento parcial da sobra e realocação de um recebimento contestado entre caixas continuam em conferência. Os ajustes autorizados de caixa, dívida e haver têm seu próprio contrato.

O estorno integral de um recebimento materializado vincula a devolução ao pagamento original. Um estorno em dinheiro exige o caixa V3 aberto que efetivamente forneceu o valor. A revisão da nota recompõe o saldo confirmado em outros aparelhos. A reversão do haver gerado por conflito exige saldo disponível suficiente e origem comprovada. Um débito posterior, parcial ou integral, requer conferência de alocação antes da reversão.

O fechamento normal exige envio dos participantes e ausência de recebimentos contestados e devoluções pendentes daquele caixa. O fechamento administrativo excepcional congela uma conferência já registrada e atual, grava justificativa, autor e as pendências conhecidas e mantém `CLOSED_WITH_PENDING_RECONCILIATION` no histórico. Recebimentos tardios entram como pendência do caixa original. A resolução posterior não reescreve a contagem congelada. A migração PostgreSQL apenas amplia o conjunto de estados permitidos. A versão 43 do SQLite acrescenta a decisão financeira e os vínculos e revisões de estorno. Em rollback de aplicação, preservar as colunas, movimentos e decisões gravados.

## Continuidade de caixas legados, compras e custos

O detalhe gerencial identifica fechamentos legados preservados e caixas antigos em aberto que precisam de conferência de origem. O fundo legado fica separado da abertura V3. A recuperação de um SQLite legado sem vínculo comprovado continua dependendo de obter o banco de origem e de uma decisão sobre quem confirma a sessão antiga. A classificação do painel usa os vínculos já disponíveis em PostgreSQL.

O pagamento de custo com registro no caixa grava o status pago e o movimento no caixa V3 do funcionário na mesma transação. Exige participação do aparelho e data dentro da sessão aberta. Pagamentos em dinheiro alteram o numerário, Pix e cartão permanecem no histórico. O mesmo pagamento pode ser reenviado após fechamento sem tocar na contagem. Compras passam a transportar as identidades da compra e de seu pagamento, e o caixa vincula a saída quando o PostgreSQL confirma empresa, valor e meio. Saídas antigas sem prova conservam a referência genérica de caixa. Compras e custos com pagamento registrado no caixa V3 persistem a operação e a fila na mesma transação SQLite. A API persiste pagamento e movimento na mesma transação PostgreSQL. O caminho legado anterior ao V3 e a recuperação retroativa de vínculos continuam em conferência.

## Contratos financeiros de continuidade

- `POST /app/cash/sales/:uuid/cancel` preserva a venda e registra o cancelamento separadamente da devolução financeira e da reposição de estoque. O painel de caixa consulta `GET /app/cash/sales/:uuid/cancellation` antes da decisão e aceita a conferência de devolução integral ou parcial de mercadorias. Uma reposição exige a identidade e a quantidade da baixa central e uma referência da devolução de mercadoria. O caixa informa o recebimento integral comprovado e o meio efetivo do estorno. Pagamentos de fiado materializados são estornados pelo fluxo próprio antes do cancelamento da nota. O reembolso e a reposição concorrentes são serializados pela venda.
- Os estornos de fiado e haver preservam a sessão de origem. Uma devolução em dinheiro aponta para o caixa V3 aberto que efetivamente forneceu o valor. Pix e cartão são lançados no histórico financeiro. É possível retomar uma solicitação pendente com a mesma identidade, justificativa e nova comprovação. A reversão de haver exige saldo suficiente, vínculo com a entrada que será revertida e evidência de que débitos posteriores não consumiram seu valor. Enquanto o livro não atribuir débitos a uma origem específica, um débito posterior exige conferência.
- `POST /app/cash/financial-adjustments` usa permissões separadas `financial.cash.adjust`, `financial.debt.adjust` e `financial.credit.adjust`. Os ajustes exigem justificativa e referência de evidência. Ajuste de caixa físico exige sessão V3 aberta. Ajuste de dívida corrige a nota dentro de seu valor original. Ajuste de haver exige uma conta conferida e saldo resultante não negativo.
- `POST /app/customers/:uuid/central-credit/open` abre uma conta central mediante conferência expressa e registra o saldo de abertura e a evidência. O checkout mantém o haver reservado no SQLite até a confirmação do servidor, que serializa débitos, troco autorizado e cancelamentos no livro central. A confirmação inclui as identidades de consumo já refletidas no saldo, inclusive quando a resposta do envio se perdeu. Saldos manuais existentes no SQLite permanecem no histórico local para conferência.
- `cashExpensePayment` carrega a identidade da compra e do pagamento ou do custo. Falta da origem central adia o evento para reenvio. Divergência de saldo mantém a operação em conflito e preserva a origem local. A compra e o custo continuam sendo registros independentes do movimento de caixa no SQLite e no PostgreSQL.
- `POST /app/cash/legacy-sessions/:uuid/review` registra evidência e decisão para um caixa legado já identificado no PostgreSQL. Só atribui autor original quando os vínculos do evento aceito conferem com a sessão autenticada e com o cadastro do dispositivo já existente na abertura. O encerramento excepcional registra uma contagem administrativa separada para caixa em aberto, sem reescrever fundo, saldo esperado ou contagem anterior. A importação de caixas que existem apenas no SQLite de origem exige coleta e validação da evidência desse aparelho.

Homologação em aparelhos físicos permanece pendente.
