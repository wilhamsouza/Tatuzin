# Orientações permanentes — Tatuzin ERP

## Contexto e fontes

- Este repositório é o Tatuzin ERP (`wilhamsouza/Tatuzin`). Leia `PROJECT_STATUS.md`, `docs/SETUP_WINDOWS.md` e `docs/DEPLOYMENT.md` antes de atuar.
- O desenvolvimento ERP completo ocorre no Windows 10 nativo, pelo Codex Desktop local. Não usar Ubuntu local, WSL2, Docker Desktop ou VMs no notebook. A VM Oracle hospeda o ERP oficial de testes e o Tatuzin OT Crystal 15.30. Não alterar arquivos, banco, portas, containers ou serviços OT em tarefas ERP.
- Branch de continuidade: `codex/checkpoint-tatuzin-20261121`, PR #3 aberto. Não fazer merge, force push ou reescrever histórico sem nova instrução explícita do usuário.
- Publique somente alterações legítimas relacionadas à tarefa, após revisar diff e dados sensíveis. Preserve alterações de outras tarefas.

## Arquitetura e contratos

- App Android em `lib/`; Owner em `owner_web/`; Admin em `admin_web/`; API em `backend/`; tema compartilhado em `packages/tatuzin_design_system/`.
- PDV/caixa são local-first por `OperationalSyncEvent`. ERP e CRM são server-first/cache. Não criar cadastros gerenciais por eventos operacionais.
- Valores financeiros em centavos inteiros; quantidades seguem a unidade do contrato. Preservar tenant, autoria, dispositivo, sessão, idempotência, fila offline e trilha de auditoria.
- Não confirmar evento adiado antes da materialização. Não apagar pendências/conflitos ou converter saldo desconhecido em zero. Backend compatível deve preceder clientes novos.
- Instantes trafegam com fuso/UTC; datas civis não são instantes. Usar as funções de horário comercial existentes em `business_time.dart` / `business-time.ts`, padrão `America/Sao_Paulo`.
- Reutilizar o design system roxo compartilhado. Não substituir sem necessidade a identidade visual 1.0.10.
- Novas funcionalidades, mudanças financeiras e migrações exigem escopo próprio; uma tarefa de publicação/documentação não as autoriza.

## Ferramentas e validação

- Flutter fixado em `.flutter-version`; Dart vem com esse SDK. Node em `.node-version` e `backend/package.json`. Usar `flutter pub get --enforce-lockfile` e `npm ci`; não atualizar lockfiles por conveniência.
- Notebook com 8 GB: todos os SDKs, Node, Prisma, TypeScript e PostgreSQL nativos Windows; aparelho físico, sem emulador e um processo pesado de cada vez. Não exigir que todos os componentes estejam ativos. Não misturar caches de sistemas/SDKs distintos.
- Usar `scripts/windows/Enter-Environment.ps1`, configuração pessoal ignorada `.windows.local.json` e `Test-Environment.ps1`. Testes pelo `Test-Local.ps1` usam somente o cluster isolado próprio em loopback/55442. Não reutilizar instalações/bancos de outros projetos.
- Analisar e testar os projetos Flutter afetados; validar TypeScript/build e testes backend para alterações da API. Ver comandos no guia Windows. Não atualizar goldens para ocultar regressão.
- Antes de testes backend, apontar explicitamente para banco descartável. Alguns testes usam `DATABASE_URL`; outros exigem `INTEGRATION_TEST_DATABASE_URL` diferente dela. Caixa exige `127.0.0.1:55442/tatuzin_cash_test`. Nunca carregar `.env.production` para testes.
- Informar checks realmente executados, skips e limitações. CI verde não substitui homologação em dois aparelhos Android.

## Segredos, assinatura e produção

- Nunca versionar `.env`, tokens, dumps/bancos reais, chaves privadas, `keystore.properties`, PKCS12/JKS, backups ou evidências com dados de clientes. Arquivos `.example` contêm apenas placeholders e endpoints públicos/locais.
- Credenciais GitHub ficam no gerenciador/CLI; não inserir token na URL remota, em comandos registrados, documentos ou commits.
- Preservar a chave persistente existente e seu backup privado na VM. Não gerar outra para substituir uma chave de atualização. CI gera somente candidato piloto sem assinatura. O script de assinatura existente aceita apenas `br.com.tatuzin.gestao.pilot2`.
- Não remover o ERP da VM. Preservar backend, PostgreSQL, Owner, Admin, volumes e configurações. Push para GitHub não implica autorização para trocar serviços ou aplicar migrações oficiais.
- Scripts `Publish-*`, `Send-Apk` e `Rollback-Release` mostram plano por padrão. `-Execute -AuthorizationSha SHA_COMPLETO` só podem ser usados com autorização explícita para aquela operação/SHA; migrações exigem também `-AllowMigrations`. Não executar deploy para testar a automação. Não conectar push/Actions a deploy automático.
- Deploy futuro deve seguir o runbook: SHA aprovado, backup restaurável, imagem ARM64, migração compatível, troca somente do backend ERP e symlinks web, smoke checks e rollback. Não usar `compose down -v`, `--remove-orphans`, reset de banco, seed ou restauração sobre produção.
- Não copiar comandos antigos de Caddy para a VM atual: ela usa Nginx e `docker-compose.vm.yml`. Conferir a configuração efetiva antes de publicar.
