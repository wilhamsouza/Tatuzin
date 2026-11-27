# Homologação financeira do PR #3

O roteiro usa dois celulares Android, dois funcionários da mesma empresa fictícia e o proprietário no Owner Web. Uma segunda empresa fictícia permite conferir isolamento. Registre em cada cenário a versão do APK, o commit, o aparelho, o identificador da venda ou da nota, os saldos antes e depois, e o resultado observado. Guarde somente evidências dos dados sintéticos.

## Ambiente e instalação

O pacote do candidato é `br.com.tatuzin.gestao.pilot2`. A versão oficial e o primeiro piloto permanecem em outros pacotes. O candidato usa somente `http://127.0.0.1:45870` pelo túnel USB. O backend separado na VM usa a base descartável `tatuzin_stab_pilot_test`. O Owner Web da sessão de teste usa `http://127.0.0.1:45871`. As contas fictícias e suas senhas ficam no host em um arquivo privado, fora do Git e do instalador.

1. No computador que está conectado aos dois celulares, abra os túneis SSH para a VM de trabalho. Use o mesmo host configurado no Codex para `tatu-vm`.

   ```sh
   ssh -N -L 45870:127.0.0.1:45870 -L 45871:127.0.0.1:45871 tatu-vm
   ```

2. Confirme que `http://127.0.0.1:45870/api/readiness` responde com `ready: true` e `environment: ci`. Abra o Owner Web de teste na porta 45871. Confira o SHA-256 e o certificado do APK contra o arquivo de verificação entregue.
3. Liste os aparelhos com `adb devices`, use os números de série de A e B e faça a instalação ou atualização no perfil Android de teste.

   ```sh
   adb -s SERIAL_A reverse tcp:45870 tcp:45870
   adb -s SERIAL_B reverse tcp:45870 tcp:45870
   adb -s SERIAL_A install -r tatuzin-1.0.5-pilot2.apk
   adb -s SERIAL_B install -r tatuzin-1.0.5-pilot2.apk
   ```

4. Entre como operadores A e B em seus respectivos aparelhos e como proprietário no painel. Se houver pedido de aprovação de dispositivo, aprove apenas os aparelhos de teste pelo painel. No APK, confira em Sistema o endpoint e a empresa fictícia.
5. Para trabalhar offline em determinado aparelho, remova o encaminhamento com `adb -s SERIAL reverse --remove tcp:45870`. Para reconectar, restabeleça-o com `adb -s SERIAL reverse tcp:45870 tcp:45870` e acione a sincronização. O modo avião sozinho pode deixar o túnel USB disponível.
6. Para a prova de atualização a partir de 1.0.4, instale o APK anterior somente em um perfil descartável, sem rede e sem túnel. Crie dados sintéticos locais no modo local e atualize por cima com `install -r`, sem desinstalar. Confira o histórico local e, separadamente, faça novo login no ambiente isolado. Sessões de um endpoint anterior permanecem em seu próprio armazenamento.

## Casos e resultados esperados

| Caso | Execução | Evidência esperada |
| --- | --- | --- |
| Abertura e papéis | A abre com R$ 50 em dinheiro. B abre seu próprio caixa com R$ 80. Confira ambos no painel. | As sessões, operadores e contagens ficam separados. Uma ação administrativa por operador comum recebe recusa e preserva o estado. |
| Venda à vista e estoque | Em A, venda uma unidade do produto de R$ 100 em dinheiro. Em B, confira venda e estoque após sincronizar. Repita o envio. | Uma venda, um recebimento de R$ 100, uma baixa de uma unidade. O saldo físico de A aumenta em R$ 100. Reenvios preservam quantidades e valores. |
| Pix, cartão e sangria | Faça vendas em Pix e cartão. Registre uma sangria em dinheiro de R$ 20. | Pix e cartão aparecem no histórico. O saldo físico varia pela sangria de R$ 20. Autoria e caixa correspondem ao aparelho autenticado. |
| Criação de fiado e instalação nova | A cria uma nota de R$ 100 com vencimento escolhido. Sincronize. B inicia com SQLite vazio e busca os dados. | B recebe a mesma identidade, cliente, valor e vencimento da nota. O saldo confirmado inicial é R$ 100. |
| Fiado concorrente válido | A e B carregam a mesma nota de R$ 100. Offline, A recebe R$ 40 e B recebe R$ 30. Reconecte A e depois B. Repita com outra nota na ordem inversa. | Enquanto offline, cada aparelho distingue saldo confirmado, pagamento pendente e estimativa. Depois há dois pagamentos confirmados e R$ 30 em aberto nos dois aparelhos. O pull e o reenvio preservam esse saldo. |
| Fiado em conflito | Em outra nota de R$ 100, A e B registram R$ 70 offline e reconectam quase juntos. Abra o caixa e o conflito no painel como proprietário. | Um pagamento confirmado, R$ 30 de saldo e um pagamento contestado de R$ 70, preservado com operador, aparelho, meio e caixa. Haver só aparece após decisão expressa com evidência. Repetir a decisão gera um único lançamento. |
| Haver no PDV | Abra administrativamente R$ 100 de haver comprovado para o cliente de teste. Faça duas compras offline de R$ 70 usando esse haver. Teste também a geração autorizada de troco em outro checkout. | Uma venda com saldo disputado é confirmada, o haver fica em R$ 30, a outra venda entra em conflito e ocorre uma única baixa central. Troco autorizado gera uma entrada identificável no caixa e no livro. |
| Compras e custos | Registre compra e custo e sincronize o cadastro. Offline, pague uma compra em Pix e um custo em dinheiro. Interrompa e retome a conexão durante o envio. | Cada pagamento e saída central aparecem uma vez. Pix aparece no histórico do caixa, e o pagamento em dinheiro reduz o numerário. A fila retoma depois da dependência, preservando os comprovantes. |
| Cancelamento e estoque | Cancele como proprietário uma venda paga com dois itens. Registre devolução parcial, depois repita a mesma solicitação. Em outra venda, concorra com um recebimento. | A venda original continua no histórico. O estoque aumenta somente pela quantidade conferida. A devolução tem lançamento separado. Reenvio preserva o resultado. O cancelamento e o recebimento produzem um resultado serializado ou uma pendência auditada. |
| Fechamento normal e excepcional | Feche um caixa sem pendências. Em outro, deixe um recebimento contestado ou uma devolução pendente. Tente fechamento normal; depois solicite o excepcional como proprietário, com justificativa. | O primeiro caixa congela a contagem original. O segundo bloqueia o normal e fica em `CLOSED_WITH_PENDING_RECONCILIATION`, com autor, motivo e pendências. A resolução posterior preserva a contagem. |
| Devolução pós-fechamento | Efetue devolução sintética em dinheiro por outro caixa aberto. Em outra venda encerrada, use Pix ou cartão. Teste também sem caixa aberto. | A saída em dinheiro pertence ao caixa pagador, com vínculo à origem. Pix e cartão geram lançamento financeiro. A ausência de caixa adequado mantém a solicitação pendente. O caixa original permanece congelado. |
| Reversão de haver | Reverta um haver comprovado ainda disponível. Repita após uso parcial e após uso integral em clientes de teste separados. | A primeira reversão é compensatória e idempotente. As demais aguardam conferência. Saldo, compras posteriores e dívida continuam preservados. |
| Compatibilidade e isolamento | Atualize o perfil sintético de 1.0.4. Em seguida, entre no segundo tenant e procure os dados do primeiro pelo catálogo, fiado e caixa. | A atualização preserva os registros locais e exige a sessão do novo endpoint. Cada empresa exibe apenas seus próprios dados, mesmo com chaves locais iguais. |

Os casos em aparelho físico ficam abertos até que haja registro do resultado em A e B. Um resultado divergente deve guardar o horário e os identificadores sintéticos da operação antes da próxima tentativa.

## Revisão de estabilização

A revisão usou `6f12d50` como checkpoint original e `57afd5d` como encerramento da implementação. Incluiu as transações e os vínculos por empresa do caixa, fiado e haver, a origem autenticada das recuperações, a fila SQLite e o cursor de pull, a recuperação pós-falha, e as rotas e telas administrativas relacionadas. O protocolo antigo continua respondendo explicitamente quando falta uma dependência. A rotina de atualização deve prever o tratamento dessas filas antigas e dos caixas abertos antes da troca de versão.

- O PostgreSQL descartável foi criado vazio, e uma segunda base foi montada a partir do checkpoint com dados fictícios. O ensaio populado passou por `21061c5` antes da versão atual. As 60 migrações chegaram ao mesmo esquema. Foram preservados a venda, o recebimento, o fechamento e sua contagem, o movimento de caixa, a nota e seu vencimento, o estoque e sua baixa, o livro de haver e a fila pendente. A restrição rejeitou um vínculo financeiro cruzado entre duas empresas.
- O SQLite executou a cadeia completa e upgrades populados de v37, v39 e v43 para v44. As verificações de integridade e chaves estrangeiras passaram, os registros foram preservados e o histórico sem prova ficou para revisão.
- O APK piloto tem configuração e armazenamento de autenticação por ambiente. A permissão genérica de gerir funcionários tem um limite específico para concessão de ajuste financeiro e troca de credencial de perfis que já o possuem.
- O scanner de texto não detectou credenciais no histórico analisado. O SQLite de dispositivo `_device_db_check/simples_erp_pdv.db` já estava no histórico antes de `6f12d50`, inclusive na referência local de `main` e na referência remota rastreada. A estabilização retirou o arquivo do checkout versionado e preservou o histórico. A procedência do arquivo e o tratamento da cópia no histórico exigem decisão explícita antes da publicação.

### Critérios independentes

| Etapa | Condição |
| --- | --- |
| Homologação | APK piloto local com assinatura e hash verificados, API e painel isolados, e usuários fictícios disponíveis. Os resultados em aparelhos físicos devem ser registrados separadamente. |
| Merge | Resolver o tratamento do SQLite no histórico, autorizar o push, verificar todas as execuções do GitHub Actions no commit publicado, inclusive o job financeiro, e concluir a homologação de risco. O PR segue em draft nesta fase. |
| Lançamento comercial | Homologação física concluída, validação operacional com versões anteriores e plano de atualização das filas, caixas abertos e dados históricos que requerem reconciliação. |
| Melhorias futuras | Automatizar a coleta de evidências para caixas que existem apenas no dispositivo e expandir a automação de ensaios de falha de rede e atualização física. |

A referência local `origin/codex/checkpoint-tatuzin-20261121` é ancestral do candidato. A publicação prevista é um avanço normal de `refs/heads/codex/checkpoint-tatuzin-20261121`. A consulta somente leitura por HTTPS confirmou o PR e a branch em `aae0f293486d1d8fd6be3433360273af130dbf12`. A consulta SSH recusou a chave desta sessão. O push e a verificação dos checks do novo commit continuam aguardando autorização e acesso de escrita.
