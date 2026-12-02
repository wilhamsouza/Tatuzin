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
- Windows 10 x64 e Codex Desktop local para todos os componentes, com Flutter/Dart, Node/npm, Prisma/TypeScript, JDK 17, Android SDK/ADB, Git/GitHub CLI e PostgreSQL 16 nativos. Não usar WSL2, Ubuntu local, Docker Desktop, VMs ou emuladores Android.
- Checkout de trabalho desta preparação: `C:\Simples\.tatuzin\workspace`, na branch de continuidade, criado do checkpoint `75d38fee519a714ebfce18bcd12aa3da588468d2`. A árvore `main` em `C:\Simples` tinha alterações locais e foi preservada. SDKs em `.tatuzin/toolchains`; banco privado em `.local/postgres` do worktree. Dados e ferramentas persistentes ficam fora de `build` e sobrevivem a `flutter clean`.
- Flutter **3.41.9** / Dart **3.11.5** instalados em paralelo ao Flutter de outro projeto; Node **24.14.1**, JDK **17.0.15**, SDK Android API 36/Build Tools 35/NDK 28.2 existentes reaproveitados. GitHub CLI **2.106.0** configurado com credencial existente, sem exposição; PostgreSQL **16.16** portátil, cluster próprio loopback/55442. Versões exatas Prisma/TypeScript vêm do lockfile preservado.
- `scripts/windows` seleciona SDKs por terminal, limita Gradle a 2 GB/um worker e executa instalações/testes por componente. Bancos fictícios separados para desenvolvimento, cash e integrações; nenhum serviço PostgreSQL/firewall ou banco preexistente foi alterado.
- Publicação e rollback têm plano por padrão, SHA/autorização explícitos, CI do commit, backups/ensaio isolado na VM, build somente dos componentes alterados e rollback de imagem/symlink. Push não dispara deploy. Chave piloto fica na VM; Windows produz candidato sem assinatura e SHA-256.
- Produção não fornece `.env`, dados reais ou chave de assinatura ao notebook por Git. Desenvolvimento usa contas e bancos fictícios.

## Validação do ambiente nativo em 01/12/2026

- Flutter 3.41.9/Dart 3.11.5, Node 24.14.1, JDK 17, SDK Android e licenças conferidos; `flutter doctor -v` sem problemas. Uma seleção Flutter global de JDK 21 foi preservada: o wrapper do projeto seleciona JDK 17 em configuração própria.
- Dependências backend/app/Owner/Admin instaladas pelos lockfiles, sem modificá-los. O npm informou 12 vulnerabilidades herdadas (1 baixa, 4 moderadas, 6 altas, 1 crítica); não houve atualização de dependências ou execução de audit fix nesta tarefa de ambiente.
- TypeScript compilado, 60 migrations aplicadas apenas nos três bancos locais; 5 testes da proteção Prisma e 12 integrações backend passaram, sem skips. API local iniciada e readiness HTTP 200; processo de teste e cluster encerrados após validação.
- Testes das travas em Windows PowerShell 5.1 passaram, incluindo caminhos com espaços, plano sem SSH, SHA autorizado, componente inalterado, árvore suja, crescimento de versão/versionCode e ausência de rebuild para docs/scripts. Três testes Python de staging web passaram; sintaxe Bash/PowerShell validada.
- App, Owner e Admin passaram na análise Flutter e em 12 testes locais direcionados (7 migrations SQLite, 1 horário Owner, 4 exibição segura Admin). A primeira execução completa do CI após a meia-noite UTC revelou fixtures com dia UTC e instantes sem fuso; a revisão usa dia comercial nos testes Node, UTC explícito nos instantes Flutter e data civil na compra. Nenhuma regra de execução do produto foi alterada.
- Após a correção das fixtures, passaram mais 36 testes backend e 48 Flutter no Windows. O banco local foi movido sem perda para `.local/postgres`, com reinicialização e parada validadas; `flutter clean` atua apenas nos caches do projeto.
- SSH existente e saúde oficial consultados somente por leitura: API/readiness pronta e Owner/Admin HTTP 200; imagem backend e links web preservados. Nenhum deploy, migration oficial, assinatura, distribuição de APK ou alteração OT foi executado.
- Pré-requisitos remotos conferidos: Python 3.12.3, Compose 2.40.3, aapt/apksigner e utilitários Bash existentes. Alinhamento/verificação 16 KB ocorre no Windows; não depende de instalar zipalign na VM.
- O debug herdava a política Android de HTTPS e bloqueava a API local. O manifesto debug agora permite HTTP apenas em localhost/127.0.0.1 para `adb reverse`, com recurso próprio da variante; a política release exige HTTPS. Não há alteração funcional ou de versão publicada.
- APK debug ARM64 compilado no Windows com JDK 17/Flutter 3.41.9: pacote técnico `br.com.tatuzin.gestao`, `1.0.10+15`, API local, sem instalação/distribuição. Candidatos oficiais usam separadamente `Build-Apk.ps1`, pacote piloto2 e assinatura na VM. Cache Gradle e configurações Flutter ficam em `.local`, preservando SDKs, banco e limite de memória quando se usa `flutter clean`. Cache `.kotlin` gerado foi excluído do versionamento.
- Checks do checkpoint inicial conferidos no GitHub: CI (backend, integração cruzada e três Flutter) e Experience pilot APK bem-sucedidos; PR #3 aberto em draft. Checks de próximos commits devem ser conferidos pelo SHA exato.

## Pendências e limites conhecidos

- Homologar em dois Android físicos fechamento/reabertura, filas offline concorrentes, fiado/haver, devoluções, reconexão e filtros de data; seguir [roteiro do PR](docs/pr3-homologacao-financeira.md).
- Conferir saldos legados sem origem comprovada; importação de caixas existentes apenas no SQLite e recuperação de eventos antigos continuam sujeitas a evidência e decisão administrativa. Não marcar tudo como conciliado.
- Checkout imediato usa um único meio de pagamento. Parcelas de fiado são operações próprias; não inferir divisão de uma venda entre vários meios.
- Compatibilidade exige backend novo antes de clientes novos. Skips de testes não são comprovação de integração.
- Conectar/desbloquear/autorizar o celular físico para homologação e conferir versão/versionCode do APK realmente distribuído antes da próxima versão. Nenhum celular estava conectado durante a preparação. Preservar o backup privado recuperável da assinatura na VM; não transferir a chave ao notebook. A chave existente é a do pacote piloto.
- Planejar publicação futura com autorização e homologação próprias. Não fazer merge do PR #3 nesta etapa.

Detalhes: [reconciliação financeira](docs/financial-reconciliation-status.md), [caixa](docs/cash-workspace-release-runbook.md), [Windows](docs/SETUP_WINDOWS.md), [deploy](docs/DEPLOYMENT.md). Os resultados finais do CI e o SHA publicado são verificáveis no PR #3 e no histórico desta branch.
