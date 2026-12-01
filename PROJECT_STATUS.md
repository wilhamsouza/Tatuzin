# Tatuzin ERP — situação e continuidade

Atualizado em 01/12/2026. Repositório: `wilhamsouza/Tatuzin`; branch `codex/checkpoint-tatuzin-20261121`; [PR #3](https://github.com/wilhamsouza/Tatuzin/pull/3), mantido aberto, sem merge.

## Versão e componentes

- App: **1.0.10+15** (`pubspec.yaml`). Owner/Admin mantêm seus próprios manifests `1.0.0+1`; backend `0.1.0`. Esses números não identificam, sozinhos, o código servido: registrar SHA e release de cada componente.
- Android/Flutter: PDV, vendas, pedidos, caixa, produtos/estoque, clientes, fiado/haver, custos, compras, fornecedores, relatórios, funcionários, assinatura e sincronização.
- Owner Web: gestão da empresa, caixa por funcionário, financeiro, vendas, estoque, equipe, dispositivos e assinatura; domínio `painel.tatuzin.com.br`.
- Admin Web: empresas, licenças, billing, suporte/permissões, auditoria, sessões e saúde de sincronização; domínio `admin.tatuzin.com.br`.
- Backend Express/TypeScript/Prisma/PostgreSQL: API em `https://api.tatuzin.com.br/api`.
- Identidade roxa unificada em `packages/tatuzin_design_system`, compartilhada pelos três clientes.

## Alterações auditadas para a publicação

Havia 20 commits locais além de `d00aba19d58e7433bbf4280894fb8875fbc44c85`, de `ef176d1` até `4c9bad5`. A árvore estava limpa. O conjunto inclui:

- Caixa V3: reconciliação do estado remoto/local, UUIDs persistidos válidos para reenvio, progresso de fechamento, confirmação após drenagem da fila e cobertura da repetição de vendas reais na API.
- Financeiro: apresentação do lucro realizado parcial e alinhamento dos resumos/relatórios com as regras existentes de recebimentos e custos.
- Estoque: filtros de movimentos respeitando os limites do dia comercial, além das correções existentes de inventário, reservas e espelho confirmado.
- Horários: preservação do instante do pagamento, serialização de instantes e distinção entre datas civis e dia comercial `America/Sao_Paulo` no app, API, Owner e Admin.
- Visual: tema roxo comum, componentes compartilhados, ajustes de tabelas/filtros responsivos, alerta de estoque baixo e testes visuais/widget.
- Infraestrutura de continuidade: documentação Windows/deploy, exemplos sem segredos, finais de linha e CI dos três projetos Flutter com o mesmo SDK.
- Auditoria ampliada dos testes backend: o glob do script npm era expandido parcialmente pelo shell e executava somente 22 testes. A descoberta agora ocorre no Node, de modo consistente entre sistemas, com execução sequencial da suíte geral e de plataforma; integrações específicas dos módulos têm comandos separados. A fixture de resumo de custos passou a incluir ontem explicitamente, inclusive quando ele pertence ao mês anterior.
- O CI também identificou o uso incorreto do parser de instantes nas datas civis das séries diárias de vendas/caixa. Ambos passaram a usar `parseDateOnly`, com regressão para datas simples e timestamps de compatibilidade. A fixture de locks/backoff da fila grava UTC explícito e confere a liberação após o prazo.

## Ambiente oficial preservado

Consulta somente por leitura em 01/12/2026: API/readiness com banco e jobs saudáveis; Owner e Admin HTTP 200. Backend ativo: `tatuzin-backend:pr3-time-7d20281`; banco: container `tatuzin-postgres`, PostgreSQL 16. Os painéis apontavam para `owner-identity-9ea25e1` e `admin-identity-9ea25e1`.

O backend foi criado pelo projeto Compose `backend`, usando `backend/docker-compose.vm.yml` e o overlay `docker-compose.experience-test.yml`. Apesar do nome, esse overlay estava associado ao backend oficial: registrar e revisar a composição efetiva no próximo deploy, preservando as flags existentes. Não removê-lo ou ativá-lo automaticamente.

Nginx publica os painéis por `/var/www/tatuzin-owner-current` e `/var/www/tatuzin-admin-current`, com releases preservadas em diretórios separados. A topologia alternativa Caddy de documentos antigos não representa a VM atual.

A publicação no GitHub não atualiza automaticamente esses serviços. Nenhum deploy de produção faz parte desta transferência. A chave persistente de assinatura do piloto permanece na VM, fora do Git; sua preservação foi conferida por checksum privado.

## Decisões de desenvolvimento

- ERP no notebook; OT Crystal 15.30 continua na VM, sem alterações por este trabalho.
- Windows 10 x64 com Flutter/Android SDK/ADB nativos; backend e PostgreSQL 16 no WSL2 Ubuntu 24.04. Sem emulador Android ou Docker Desktop obrigatórios.
- Um clone em `C:\dev\Tatuzin`, acessível pelo WSL em `/mnt/c/dev/Tatuzin`. Somente o Flutter Windows gera caches Flutter; somente o Node WSL instala `backend/node_modules`.
- Flutter **3.41.9**, Dart incluído no SDK, Node **24.14.1**, dependências dos lockfiles. A máquina da auditoria tinha Node 24.22.3 e não tinha mais o SDK Flutter temporário referenciado nos caches antigos; a validação Flutter atual fica a cargo do CI fixado.
- Produção não fornece `.env`, dados reais ou chave de assinatura ao notebook por Git. Desenvolvimento usa contas e bancos fictícios.

## Pendências e limites conhecidos

- Homologar em dois Android físicos fechamento/reabertura, filas offline concorrentes, fiado/haver, devoluções, reconexão e filtros de data; seguir [roteiro do PR](docs/pr3-homologacao-financeira.md).
- Conferir saldos legados sem origem comprovada; importação de caixas existentes apenas no SQLite e recuperação de eventos antigos continuam sujeitas a evidência e decisão administrativa. Não marcar tudo como conciliado.
- Checkout imediato usa um único meio de pagamento. Parcelas de fiado são operações próprias; não inferir divisão de uma venda entre vários meios.
- Compatibilidade exige backend novo antes de clientes novos. Skips de testes não são comprovação de integração.
- Instalar e validar o ambiente no notebook e realizar backup privado recuperável da assinatura, mantendo o original na VM. A chave existente identificada é a do pacote piloto; uma assinatura oficial precisa de sua própria chave original autorizada.
- Planejar publicação futura com autorização e homologação próprias. Não fazer merge do PR #3 nesta etapa.

Detalhes: [reconciliação financeira](docs/financial-reconciliation-status.md), [caixa](docs/cash-workspace-release-runbook.md), [Windows](docs/SETUP_WINDOWS.md), [deploy](docs/DEPLOYMENT.md). Os resultados finais do CI e o SHA publicado são verificáveis no PR #3 e no histórico desta branch.
