# Desenvolvimento no Windows 10 e WSL2

Guia de continuidade de 01/12/2026 para i5 de quinta geração, 8 GB e SSD. Leia também [PROJECT_STATUS](../PROJECT_STATUS.md) e [AGENTS](../AGENTS.md).

## 1. Organização leve

Use Flutter, JDK, Android SDK e ADB **no Windows**. Use Node, PostgreSQL e Codex CLI **no WSL2 Ubuntu 24.04 x64**. O clone fica em `C:\dev\Tatuzin` e é o mesmo diretório acessado como `/mnt/c/dev/Tatuzin` no WSL. Não usar Flutter Linux nesse clone e não instalar dependências Node Windows em `backend/node_modules`.

Prefira VS Code/editor leve, um navegador e celular Android por USB. Android Studio pode ser usado apenas para instalar o SDK e depois fechado; não é obrigatório. Não instalar emulador, imagens Android ou Docker Desktop para o fluxo básico. Execute análises, testes e builds um de cada vez. O acesso Node pelo `/mnt/c` pode ser mais lento; evita dois clones e permite ADB nativo sem atravessar o WSL.

Versões para reproduzir esta branch:

| Ferramenta | Versão/configuração |
| --- | --- |
| Git / GitHub CLI | Versões estáveis, instaladas no WSL; Git também no Windows para Flutter |
| Flutter | **3.41.9 stable**, conforme `.flutter-version` e CI; não executar `flutter upgrade` |
| Dart | O que acompanha Flutter 3.41.9, linha **3.11**; conferir com `dart --version`, sem instalação separada |
| Limites dos manifests | Flutter >=3.38.0 / Dart >=3.10.0; o lockfile raiz já exige Flutter >=3.38.4 / Dart >=3.10.3 |
| Node / npm | **24.14.1** / npm incluído; backend exige `24.14.x` |
| PostgreSQL | **16**, igual à VM/CI; cliente `pg_dump` 16 |
| Prisma / TypeScript | Instalados por `npm ci`: CLI Prisma 6.19.3, client 6.19.2, TypeScript 5.9.3 nos lockfiles desta entrega |
| Java | JDK **17 x64** |
| Android | Platform API **36**, Build Tools **35.0.0** (AGP 8.11.1), Platform Tools/Command-line Tools |
| Gradle / Kotlin | Wrapper **8.14** / plugin **2.2.20**, já definidos no projeto |
| NDK | **28.2.13676358**, usado pelo Flutter fixado; instalar se solicitado pelos plugins/build |
| Aparelho | Android API 24 ou superior para os defaults desse SDK |

SDKs completos e caches podem ocupar dezenas de GB. Mantenha espaço livre para build e swap no SSD. Os exemplos de configuração estão em `docs/examples/`, `config/development.example.json` e `backend/.env.example`.

## 2. Limitar o WSL

No PowerShell, confirme a distribuição:

```powershell
wsl --list --verbose
```

Use o nome mostrado no lugar de `Ubuntu` nos comandos, se diferente. Este guia pressupõe Ubuntu **24.04**; `cat /etc/os-release` no WSL confirma. Em versões anteriores, instale o PostgreSQL 16 pelo repositório oficial PGDG ou use outra distribuição 24.04; não troque para PostgreSQL 14 por acaso.

Depois de clonar, copie `docs\examples\wslconfig.ini` para `$env:USERPROFILE\.wslconfig`, revisando antes se já existe configuração pessoal. O limite sugerido é 3 GB, dois processadores e 2 GB de swap. Execute `wsl --shutdown` para aplicar e reabra o Ubuntu. Esse comando encerra os processos locais WSL, portanto salve o trabalho antes.

## 3. Clonar e abrir no Codex

No PowerShell:

```powershell
New-Item -ItemType Directory -Force C:\dev | Out-Null
wsl -d Ubuntu
```

No WSL:

```bash
sudo apt-get update
sudo apt-get install -y git gh curl ca-certificates unzip xz-utils openssl ripgrep
gh auth login --hostname github.com --git-protocol https --web
gh auth setup-git
cd /mnt/c/dev
gh repo clone wilhamsouza/Tatuzin Tatuzin -- --branch codex/checkpoint-tatuzin-20261121
cd Tatuzin
git config core.autocrlf false
git status --short --branch
git log -1 --oneline
```

Autorize sua própria conta GitHub no navegador. Não copie tokens nem a chave SSH da VM para o repositório. Se a pasta já estiver clonada, use `git fetch origin` e confira alterações locais antes de `git pull --ff-only`; não sobrescreva trabalho existente.

Para iniciar o Codex antes mesmo de instalar Node, pode usar o instalador oficial Linux:

```bash
curl -fsSL https://chatgpt.com/codex/install.sh -o /tmp/install-codex.sh
less /tmp/install-codex.sh
sh /tmp/install-codex.sh
export PATH="$HOME/.local/bin:$PATH"
cd /mnt/c/dev/Tatuzin
codex
```

Siga a indicação de PATH exibida pelo instalador caso use outro diretório. Entre com sua conta no primeiro uso. Outra opção, depois da etapa Node: `npm install -g @openai/codex`, sem `sudo`. Não é necessário guardar uma chave OpenAI no projeto. Prompt inicial sugerido: “Leia AGENTS.md e PROJECT_STATUS.md, confira a branch e os testes disponíveis; vamos continuar o Tatuzin ERP no notebook sem alterar os serviços da VM ou fazer merge do PR #3.”

## 4. Flutter e Android no Windows

Instale Git para Windows, JDK 17 x64 (por exemplo, Temurin) e Chrome/Edge. Baixe o Flutter **3.41.9 Windows x64** do [arquivo oficial](https://docs.flutter.dev/install/archive), confira o checksum fornecido e extraia em `C:\dev\flutter`. Não instalar Flutter em `Program Files` nem no OneDrive. Inclua `C:\dev\flutter\bin` no PATH do usuário e abra outro PowerShell.

Baixe **Command line tools only / Windows** do [Android SDK](https://developer.android.com/studio#command-tools), extraia de modo que exista `C:\dev\Android\sdk\cmdline-tools\latest\bin\sdkmanager.bat`. Não deixe a pasta `cmdline-tools` duplicada entre `latest` e `bin`.

No PowerShell, ajuste o caminho do JDK instalado:

```powershell
$env:JAVA_HOME = 'C:\dev\jdk-17'
$env:ANDROID_HOME = 'C:\dev\Android\sdk'
$env:Path = "$env:JAVA_HOME\bin;$env:ANDROID_HOME\platform-tools;$env:ANDROID_HOME\cmdline-tools\latest\bin;C:\dev\flutter\bin;$env:Path"
sdkmanager.bat --sdk_root="$env:ANDROID_HOME" "platform-tools" "platforms;android-36" "build-tools;35.0.0" "ndk;28.2.13676358"
sdkmanager.bat --licenses
flutter config --android-sdk "$env:ANDROID_HOME"
flutter config --jdk-dir "$env:JAVA_HOME"
flutter --version
dart --version
flutter doctor -v
```

Persista `JAVA_HOME`, `ANDROID_HOME` e as entradas de PATH nas variáveis **do usuário** do Windows; as atribuições acima valem só para o terminal. Se Android Studio instalar outro JDK, mantenha a seleção explícita do JDK 17. Visual Studio/C++ desktop, Xcode e Linux desktop não são necessários ao alvo Android/web. Aceite as licenças manualmente e corrija os erros Android informados por `flutter doctor`.

Limite a memória do Gradle, no PowerShell:

```powershell
New-Item -ItemType Directory -Force "$env:USERPROFILE\.gradle" | Out-Null
# Se o destino já existe, mescle estas opções em vez de sobrescrevê-lo.
Copy-Item C:\dev\Tatuzin\docs\examples\gradle-low-memory.properties "$env:USERPROFILE\.gradle\gradle.properties"
```

O projeto contém um heap Gradle de 8 GB herdado da VM; a configuração pessoal acima o limita a 2 GB e um worker. Não rode um build Android junto com três suítes de testes. Se houver falta de memória, feche processos pesados; não aumente automaticamente o heap para além da RAM disponível.

## 5. Node e dependências backend no WSL

Instalação por arquivo oficial, sem mudar o Node da VM:

```bash
mkdir -p "$HOME/.local/opt" "$HOME/.cache/tatuzin-setup"
cd "$HOME/.cache/tatuzin-setup"
curl -fLO https://nodejs.org/dist/v24.14.1/node-v24.14.1-linux-x64.tar.xz
curl -fLO https://nodejs.org/dist/v24.14.1/SHASUMS256.txt
rg ' node-v24.14.1-linux-x64.tar.xz$' SHASUMS256.txt | sha256sum --check -
tar -xJf node-v24.14.1-linux-x64.tar.xz -C "$HOME/.local/opt"
export PATH="$HOME/.local/opt/node-v24.14.1-linux-x64/bin:$PATH"
node --version
npm --version
cd /mnt/c/dev/Tatuzin/backend
npm ci
npm run prisma:generate
```

Adicione o mesmo `export PATH=...` a `~/.bashrc` para próximos terminais. O processador Intel usa Linux **x64** no WSL; não copiar binários ARM64 da VM Oracle. Se já usa nvm, basta `nvm install 24.14.1` e `nvm use 24.14.1`. Não executar `npm audit fix`, `npm update` ou `flutter pub upgrade` durante a instalação.

## 6. PostgreSQL e ambiente local

No WSL Ubuntu 24.04:

```bash
sudo apt-get install -y postgresql-16 postgresql-client-16
sudo service postgresql start
pg_lsclusters
```

Use a porta 5432 para desenvolvimento. A instalação Ubuntu limita por padrão o PostgreSQL ao localhost: preserve isso. Não abrir a porta no firewall Windows. Crie usuário/banco próprios, com senha aleatória, sem usar dados de produção:

```bash
TATUZIN_DB_PASSWORD=$(openssl rand -hex 24)
sudo -u postgres psql -v ON_ERROR_STOP=1 -v db_password="$TATUZIN_DB_PASSWORD" <<'SQL'
CREATE ROLE tatuzin_dev LOGIN PASSWORD :'db_password';
CREATE DATABASE tatuzin_dev OWNER tatuzin_dev;
SQL
cd /mnt/c/dev/Tatuzin/backend
# Executar uma vez; preserve um .env local já existente.
cp -n .env.example .env
export TATUZIN_DB_PASSWORD
node <<'JS'
const fs = require('node:fs');
const crypto = require('node:crypto');
const text = fs.readFileSync('.env', 'utf8')
  .replace('REPLACE_LOCAL_DB_PASSWORD', process.env.TATUZIN_DB_PASSWORD)
  .replace('REPLACE_LOCAL_JWT_SECRET', crypto.randomBytes(48).toString('hex'));
fs.writeFileSync('.env', text, {mode: 0o600});
JS
unset TATUZIN_DB_PASSWORD
npm run prisma:deploy
npm run prisma:status
npm run dev
```

Use `migrate deploy` para aplicar o histórico existente. `migrate dev` é para criar uma alteração de schema autorizada, em banco local, com shadow database própria. Não executar reset ou seed na VM. O seed atual tem credencial fixa demonstrativa e não cria administrador da plataforma; prefira o bootstrap abaixo para um banco local vazio.

O backend lê `backend/.env`; o app Flutter lê defines de compilação. Esses mecanismos são independentes. `HOST=0.0.0.0` permite o encaminhamento Windows→WSL no Windows 10, mantendo as portas restritas pelo firewall. Teste do PowerShell:

```powershell
Invoke-RestMethod http://127.0.0.1:4000/api/readiness
```

Se o encaminhamento falhar, confirme WSL2, `localhostForwarding=true`, backend ativo e bloqueios locais. Não altere endpoints para a API oficial para contornar esse erro.

Para criar o primeiro usuário administrador **somente no banco local vazio**, ative temporariamente `ALLOW_INITIAL_BOOTSTRAP=true` no `.env`, reinicie o backend e execute em outro terminal WSL:

```bash
cd /mnt/c/dev/Tatuzin/backend
node <<'JS'
const {randomBytes, randomUUID} = require('node:crypto');
(async () => {
  const password = randomBytes(18).toString('base64url');
  const response = await fetch('http://127.0.0.1:4000/api/auth/register-initial', {
    method: 'POST', headers: {'Content-Type': 'application/json'},
    body: JSON.stringify({companyName:'Empresa Local',companySlug:'empresa-local',
      userName:'Administrador Local',email:'admin@example.invalid',password,
      clientType:'admin_web',clientInstanceId:randomUUID(),platform:'local-development'})
  });
  if (!response.ok) throw new Error(`Bootstrap recusado: HTTP ${response.status}`);
  console.log('Conta local: admin@example.invalid; senha temporária:', password);
})().catch(error => { console.error(error.message); process.exitCode = 1; });
JS
```

Guarde a senha em gerenciador pessoal; não envie a saída ao Git. Volte `ALLOW_INITIAL_BOOTSTRAP=false` e reinicie. Se já existem usuários, não apague o banco para repetir; use a conta local existente. Para habilitar o gestor de permissões na conta local, execute `ADMIN_PERMISSION_BOOTSTRAP_ENABLED=true npm run admin-permissions:bootstrap -- --email=admin@example.invalid --permission=admin-permissions.manage --reason=ambiente-local` somente nesse banco. A flag fica restrita ao comando; isso não substitui plano/permissões da empresa.

## 7. Instalar e executar os três clientes

No PowerShell, uma vez:

```powershell
Set-Location C:\dev\Tatuzin
Copy-Item config\development.example.json config\development.json
flutter pub get --enforce-lockfile
Push-Location owner_web
flutter pub get --enforce-lockfile
Pop-Location
Push-Location admin_web
flutter pub get --enforce-lockfile
Pop-Location
```

Nunca coloque senhas, JWT, tokens Mercado Pago ou chaves em `--dart-define`: tudo compilado no cliente é público. O JSON de desenvolvimento contém só URLs locais e fuso; é ignorado pelo Git para permitir ajustes pessoais.

Ative depuração USB no celular, instale o driver OEM se necessário e autorize o computador na tela do aparelho. Com o backend WSL ativo:

```powershell
Set-Location C:\dev\Tatuzin
adb devices
# Para dois aparelhos, acrescente -s SERIAL a cada comando adb.
adb reverse tcp:4000 tcp:4000
flutter devices
flutter run -d SERIAL_DO_CELULAR --dart-define-from-file=config/development.json
```

O encaminhamento usa o localhost do Windows para chegar ao backend WSL. Reconecte `adb reverse` ao trocar cabo/reiniciar. O debug usa armazenamento/assinatura de desenvolvimento: não desinstale um APK com dados offline nem tente substituir um APK de produção com certificado diferente.

Owner Web, em outro PowerShell:

```powershell
Set-Location C:\dev\Tatuzin\owner_web
flutter run -d chrome --web-port 3000 --dart-define-from-file=../config/development.json
```

Admin Web, fechando o outro cliente quando necessário para poupar RAM:

```powershell
Set-Location C:\dev\Tatuzin\admin_web
flutter run -d chrome --web-port 3001 --dart-define-from-file=../config/development.json
```

Se usar Edge, substitua `-d chrome` por `-d edge`. As URLs locais devem ser explícitas, pois os defaults dos clientes apontam para a API oficial. Contas/produtos fictícios pertencem apenas ao banco local.

## 8. Testes

No PowerShell, sequencialmente:

```powershell
Set-Location C:\dev\Tatuzin
flutter analyze --no-pub
flutter test --no-pub --concurrency=1
Push-Location owner_web
flutter analyze --no-pub
flutter test --no-pub --concurrency=1
Pop-Location
Push-Location admin_web
flutter analyze --no-pub
flutter test --no-pub --concurrency=1
Pop-Location
```

Goldens são comparados no Linux pelo CI; diferenças de renderização/fontes do Windows precisam ser avaliadas, sem regenerar as referências apenas para fazer passar.

Para o backend, crie um cluster de teste separado no WSL. Inicie-o somente ao testar, pare-o ao terminar. As senhas abaixo são **fictícias e exclusivas do banco descartável em loopback**:

```bash
sudo pg_createcluster 16 tatuzin-test --port 55442 --start
sudo -u postgres psql -p 55442 -v ON_ERROR_STOP=1 <<'SQL'
CREATE ROLE tatuzin_test LOGIN PASSWORD 'isolated-local-test-only';
CREATE DATABASE tatuzin_cash_test OWNER tatuzin_test;
CREATE DATABASE tatuzin_integration_test OWNER tatuzin_test;
SQL
cd /mnt/c/dev/Tatuzin/backend
export DATABASE_URL='postgresql://tatuzin_test:isolated-local-test-only@127.0.0.1:55442/tatuzin_cash_test'
export JWT_SECRET='isolated-local-test-secret-only-123456'
export APP_ENV=ci NODE_ENV=test
export RUN_INTEGRATION_TESTS=false
npm run prisma:deploy
npm run build
npm test
# Integrações genéricas usam um segundo banco, diferente de DATABASE_URL.
export RUN_INTEGRATION_TESTS=true
export INTEGRATION_TEST_DATABASE_URL='postgresql://tatuzin_test:isolated-local-test-only@127.0.0.1:55442/tatuzin_integration_test'
npm run prisma:migrate:integration
npm run test:integration
./node_modules/.bin/tsx --test --test-concurrency=1 src/modules/cash/cash-workspace-v3.integration.test.ts src/modules/cash/cash-workspace.http.integration.test.ts
unset DATABASE_URL JWT_SECRET APP_ENV NODE_ENV RUN_INTEGRATION_TESTS INTEGRATION_TEST_DATABASE_URL
sudo pg_ctlcluster 16 tatuzin-test stop
```

Na próxima sessão use `sudo pg_ctlcluster 16 tatuzin-test start`, sem recriar o cluster. Há testes de integração pulados por padrão. O teste optativo cruzado SQLite Flutter/API exige Flutter Linux em executor Linux separado; o CI `Fiado SQLite and API integration` já fornece isso. Não instalar Flutter Linux por cima dos caches do clone Windows.

## 9. APK e builds web

APK debug no PowerShell, sem usar a chave privada:

```powershell
Set-Location C:\dev\Tatuzin
flutter build apk --debug --dart-define-from-file=config/development.json
```

Saída: `build\app\outputs\flutter-apk\app-debug.apk`. Para um candidato **piloto sem assinatura** que será assinado na VM com a chave existente:

```powershell
$env:ORG_GRADLE_PROJECT_tatuzinPilot = 'true'
flutter build apk --release --dart-define=TATUZIN_PILOT=true --dart-define=TATUZIN_API_BASE_URL=http://127.0.0.1:45870
Remove-Item Env:ORG_GRADLE_PROJECT_tatuzinPilot
```

Saída: `build\app\outputs\flutter-apk\app-release.apk`, pacote `br.com.tatuzin.gestao.pilot2`. Esse arquivo não instala até ser assinado no host protegido. O túnel usa a porta **45870**, distinta do debug 4000; para usá-lo com backend local: `adb reverse tcp:45870 tcp:4000`. Preserve o app oficial e dados offline. O piloto oficial exige também `TATUZIN_PILOT_OFFICIAL=true` e URL oficial exata; só usar em publicação/homologação expressamente autorizada.

Um release do pacote oficial `br.com.tatuzin.gestao` exige a chave original correspondente e `android/keystore.properties` privado. Sem ela, o projeto bloqueia o build. Não gerar outra para contornar o bloqueio e não reutilizar a chave piloto como se fosse a oficial.

Builds web locais:

```powershell
Set-Location C:\dev\Tatuzin\owner_web
flutter build web --release --dart-define-from-file=../config/development.json
Set-Location C:\dev\Tatuzin\admin_web
flutter build web --release --dart-define-from-file=../config/development.json
```

Esses builds apontam para localhost e **não devem ser publicados**. Para publicação futura, use os defines oficiais, checksums e release imutável do [runbook](DEPLOYMENT.md). Não incremente a versão ou distribua APK por apenas instalar o ambiente.

## 10. Rotina e segurança

Antes de trabalhar: `git status`, `git fetch origin`, `git pull --ff-only` se a árvore permitir. Ao publicar: revisar diff, testar, adicionar caminhos explícitos, commitar e fazer push normal. Não incluir `.env`, dumps, APKs, caches, bancos SQLite nem chaves. Conferir `git status --ignored --short` e `git check-ignore backend/.env config/development.json`.

O Git não transporta contas, permissões da VM, histórico de conversas do Codex, segredos nem chave Android. A continuidade está nos documentos e commits. A VM permanece funcionando; deploy é uma operação separada. Ao terminar o dia, encerre watchers/Flutter, pare o cluster de testes e, se desejar, `sudo service postgresql stop` no notebook.

Referências oficiais: [Flutter Android](https://docs.flutter.dev/platform-integration/android/setup), [SDK Flutter 3.41.9 e defaults Android](https://github.com/flutter/flutter/blob/3.41.9/packages/flutter_tools/gradle/src/main/kotlin/FlutterExtension.kt), [AGP 8.11](https://developer.android.com/build/releases/past-releases/agp-8-11-0-release-notes), [Node 24.14.1](https://nodejs.org/dist/v24.14.1/), [PostgreSQL Ubuntu](https://www.postgresql.org/download/linux/ubuntu/), [limites WSL](https://learn.microsoft.com/en-us/windows/wsl/wsl-config), [Codex CLI](https://developers.openai.com/codex/cli).
