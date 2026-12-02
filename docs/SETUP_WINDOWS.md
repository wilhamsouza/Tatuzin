# Desenvolvimento nativo no Windows 10

Organização de 01/12/2026: Codex Desktop local, i5 de quinta geração, 8 GB e SSD de 220 GB. Todo desenvolvimento ERP ocorre no Windows; a VM Oracle mantém o ambiente oficial de **testes**, sem clientes reais. Leia [AGENTS](../AGENTS.md), [situação](../PROJECT_STATUS.md) e [publicação](DEPLOYMENT.md).

## 1. Ferramentas e espaço

Não usar WSL2, Ubuntu local, Docker Desktop ou VMs. Não instalar emulador/imagens Android. Usar o celular físico por USB. Não é necessário remover ferramentas de outros projetos. Executar apenas um build/suíte pesada por vez; abrir somente o cliente em uso e parar watchers/cluster ao terminar.

| Ferramenta | Versão/contrato |
| --- | --- |
| Flutter / Dart | **3.41.9 stable** (`.flutter-version`); Dart **3.11.5** incluído |
| Node / npm | **24.14.1** (`.node-version`), npm incluído; backend `24.14.x` |
| Prisma / TypeScript | `npm ci`, versões exatas do lockfile; sem CLIs globais |
| JDK | **17 x64**, sem usar o Java 11 anterior do PATH |
| Android SDK | API **36**, Build Tools **35.0.0**, platform-tools e command-line tools |
| NDK / Gradle / Kotlin | **28.2.13676358** / wrapper **8.14** / **2.2.20**, conforme projeto |
| PostgreSQL | **16**, binários Windows; cluster privado em loopback **55442**, iniciado sob demanda |
| Git / GitHub CLI / SSH | Nativos Windows, autenticação pessoal existente; nenhum token no remoto |

Baixar Flutter pelo [arquivo oficial](https://docs.flutter.dev/install/archive), usando `releases_windows.json` e `base_url`/`archive` para resolver o pacote e verificar seu `sha256`. Não executar `flutter upgrade`. [PostgreSQL Windows](https://www.postgresql.org/download/windows/) oferece binários ZIP via EDB, permitindo cluster próprio sem instalar serviço/pgAdmin. Reaproveitar JDK 17 existente ou usar [OpenJDK oficial](https://learn.microsoft.com/en-us/java/openjdk/download). GitHub CLI em [cli.github.com](https://cli.github.com/). Preferir diretórios curtos fora do OneDrive/Program Files para Flutter, com espaço para caches e builds. Não alterar Node/Flutter de outros projetos globalmente.

## 2. Checkout e seleção de ferramentas

Branch `codex/checkpoint-tatuzin-20261121`, checkpoint inicial `75d38fee519a714ebfce18bcd12aa3da588468d2`, PR #3 em draft. Não sobrescrever árvore suja. Nesta preparação, `C:\Simples` tinha alterações locais em `main`; o checkout isolado fica em **`C:\Simples\.tatuzin\workspace`**, na branch solicitada. Abrir essa pasta no Codex Desktop. Ela é um worktree; SDKs portáteis ficam em `C:\Simples\.tatuzin\toolchains`. Checkout, SDKs e dados persistentes ficam fora de diretórios `build`, para sobreviver a `flutter clean`.

Em um clone novo, usar Git nativo, a branch acima e `git config core.autocrlf false`. Nunca copiar caches `.dart_tool`/`node_modules` de Linux ou de outro SDK. Não executar reset, clean ou merge do PR #3 para configurar o ambiente.

No PowerShell 5.1 ou 7, na raiz do checkout:

```powershell
# Somente se ainda não existe. Ajustar caminhos locais; o JSON não contém credenciais.
Copy-Item docs\examples\windows.local.example.json .windows.local.json
. .\scripts\windows\Enter-Environment.ps1
.\scripts\windows\Test-Environment.ps1
flutter doctor -v
gh auth status
# Se necessário: gh auth login --hostname github.com --git-protocol https --web
```

O JSON é ignorado pelo Git. `Enter-Environment` seleciona JDK/Flutter/Android/PostgreSQL/GitHub CLI só no terminal atual, sem alterar PATH/Java dos demais projetos. O comando PowerShell `flutter` envolve o binário fixado com configurações em `.local/flutter-settings`, porque uma seleção Flutter global de JDK prevalece sobre JAVA_HOME. APPDATA é restaurado após cada chamada; não chamar `flutter.bat` diretamente para builds desse fluxo. Execute o script em cada terminal novo. Não use `setx PATH`. O Gradle usa `.local/gradle-home`, heap **2 GB**, um worker e Kotlin no processo; configurações pessoais ficam intactas. Cache e limites de memória sobrevivem a `flutter clean`. Nenhum script instala Docker/WSL ou inicia emulador.

Se faltarem componentes Android, com o JDK 17 selecionado:

```powershell
sdkmanager.bat --sdk_root="$env:ANDROID_HOME" 'platform-tools' 'platforms;android-36' 'build-tools;35.0.0' 'ndk;28.2.13676358'
sdkmanager.bat --licenses
```

Revisar/aceitar licenças na própria máquina. Não executar a instalação se os componentes já existem. Visual Studio C++/Xcode não são necessários para Android/web.

## 3. Dependências preservadas

```powershell
.\scripts\windows\Install-Dependencies.ps1 -Component backend
.\scripts\windows\Install-Dependencies.ps1 -Component app,owner,admin
git diff -- '*lock*'
```

Instalações são sequenciais: `npm ci`, `prisma generate` e `flutter pub get --enforce-lockfile`. Prisma/TypeScript vêm do backend; não instalar CLIs globais. Não usar `npm update`, `npm audit fix`, `pub upgrade` ou regenerar lockfiles por conveniência.

## 4. Banco local, sem dados reais

```powershell
# Initialize uma única vez; recusa diretório/porta já usados.
.\scripts\windows\Local-Database.ps1 -Action Initialize
# Próximas sessões:
.\scripts\windows\Local-Database.ps1 -Action Start
.\scripts\windows\Local-Database.ps1 -Action Status
.\scripts\windows\Initialize-Development.ps1
```

Cria somente `.local/postgres` (ignorado pelo Git e preservado por `flutter clean`), com ACL do usuário, senha aleatória privada, PostgreSQL 16 em `127.0.0.1:55442`, `shared_buffers=64MB`, 20 conexões. Não instala serviço/firewall nem modifica bancos existentes. Bancos separados: `tatuzin_dev`, `tatuzin_cash_test`, `tatuzin_integration_test`. Initialize nunca apaga/reinicializa dados existentes. Uma interrupção na criação deve ser inspecionada antes de qualquer reparo manual.

`Initialize-Development.ps1` cria `backend/.env` e `config/development.json` somente se ausentes. Usa senha do cluster próprio, JWT aleatório, ACL do usuário, `tatuzin_dev`, HOST de loopback e porta da API 4000; preserva arquivos existentes. Não exibir os valores em logs/PR. Nunca copiar ambientes/dumps reais ou chaves da VM. `migrate deploy` aplica o histórico no banco local; `migrate dev` só em tarefa de schema própria. Não executar reset/seed como configuração padrão.

```powershell
Push-Location backend
npm.cmd run prisma:deploy
npm.cmd run prisma:status
npm.cmd run dev
Pop-Location
```

Bootstrap opcional de banco local vazio: `/api/auth/register-initial`, temporariamente com `ALLOW_INITIAL_BOOTSTRAP=true`. Usar conta fictícia, guardar a senha pessoalmente e voltar a flag a false. Se já existem usuários, reutilizar a conta; nunca apagar banco para repetir o bootstrap.

## 5. Clientes e celular

Copiar `config/development.example.json` para `config/development.json` se ausente. Esse arquivo contém apenas URLs locais/fuso e é ignorado. Backend .env e defines Flutter são independentes; nenhum segredo pertence aos clientes. Os defaults apontam para a API oficial: sempre usar defines locais durante desenvolvimento.

```powershell
adb devices
.\scripts\windows\Test-Environment.ps1 -RequireDevice
adb -s SERIAL reverse tcp:4000 tcp:4000
flutter run -d SERIAL --dart-define-from-file=config/development.json
```

Ativar depuração USB, desbloquear e autorizar o notebook na tela do celular. O reverse vai diretamente à API nativa Windows; renovar após reconexão. Não desinstalar o piloto oficial ou apagar dados offline para instalar debug com outra assinatura. Nenhum aparelho é necessário para analisar, testar ou compilar.

A variante debug possui política Android própria permitindo HTTP somente em `127.0.0.1` e `localhost`, necessário para `adb reverse`. A configuração release continua exigindo HTTPS. O manifesto debug substitui apenas a referência dessa política, seguindo a [prioridade dos manifestos de variantes](https://developer.android.com/build/manage-manifests) e a [configuração de segurança por domínio](https://developer.android.com/privacy-and-security/security-config).

Owner ou Admin, um de cada vez:

```powershell
Push-Location owner_web
flutter run -d edge --web-port 3000 --dart-define-from-file=../config/development.json
Pop-Location
# Fechar o primeiro cliente se necessário:
Push-Location admin_web
flutter run -d edge --web-port 3001 --dart-define-from-file=../config/development.json
Pop-Location
```

## 6. Testes direcionados

```powershell
.\scripts\windows\Test-Local.ps1 -Component backend -Path src/shared/testing/integration-prisma.test.ts
.\scripts\windows\Test-Local.ps1 -Component backend        # suíte geral, quando pertinente
.\scripts\windows\Test-Local.ps1 -Component backend -Integration
.\scripts\windows\Test-Local.ps1 -Component app -Path test/app_migrations_schema_test.dart
.\scripts\windows\Test-Local.ps1 -Component owner
.\scripts\windows\Test-Local.ps1 -Component admin
.\scripts\windows\Test-Health.ps1 -Target Local
.\scripts\windows\Local-Database.ps1 -Action Stop
```

Escolher arquivos pertinentes à correção. Test-Local analisa/builda o componente e executa testes sequencialmente. Para backend injeta apenas URLs do cluster próprio, aplica migrations nele e restaura o ambiente ao terminar. Integration usa segundo banco diferente de DATABASE_URL. Integrações cash/HTTP adicionais podem ser passadas por Path; a suíte cruzada que inicia Flutter pelo Node continua validada no CI Linux existente. Goldens Linux podem diferir no Windows: registrar divergências sem atualizar referências apenas para obter verde. Skips não validam integrações.

## 7. APK e releases

Build de desenvolvimento, sem assinatura privada, na raiz:

```powershell
flutter build apk --debug --dart-define-from-file=config/development.json
```

Para próxima homologação oficial, após commit/testes, conferir a versão e o versionCode do **APK realmente instalado/publicado**. Não deduzir apenas do nome 1.0.10: candidatos históricos do CI têm outra numeração. O script exige baseline explícito e crescimento de ambos; não muda manifesto/versão durante instalação do ambiente:

```powershell
# Exemplo somente se o APK publicado for de fato 1.0.10 / 15:
.\scripts\windows\Build-Apk.ps1 -PreviousVersion 1.0.10 -PreviousVersionCode 15 -Version 1.0.11 -VersionCode 16
```

Produz piloto **sem assinatura**, pacote `br.com.tatuzin.gestao.pilot2`, flag de piloto oficial, API oficial exata, versão explícita, alinhamento 16 KB, SHA-256 e apk.json com commit/baseline. Mantém o certificado privado na VM. Assinatura, distribuição autorizada, conferência do certificado e teste de atualização estão no [runbook](DEPLOYMENT.md).

Preparar componentes alterados: `Prepare-Release.ps1 -BaseSha SHA_IMPLANTADO [-BuildWeb]`. Usar o baseline correto de cada componente; se backend/Owner/Admin vierem de commits diferentes, criar planos separados. Mudanças só em docs/scripts não geram rebuild. Publish/Send/Rollback imprimem plano por padrão; Execute exige autorização própria da operação/SHA.

Rotina: desenvolver → testar componente → revisar diff/segredos → commit/push normal → Actions do SHA → publicação autorizada por SSH → saúde → homologação no celular. Não fazer merge do PR #3. Nenhum push dispara deploy. Não é necessário manter app, dois painéis e API ativos simultaneamente.
