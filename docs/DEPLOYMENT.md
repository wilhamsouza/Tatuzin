# Publicação segura na VM Oracle

Este documento descreve **publicações futuras**. A transferência de desenvolvimento de 01/12/2026 publica código/documentação no GitHub; não troca serviços oficiais. O Tatuzin ERP permanece na VM e o Tatuzin OT Crystal 15.30 continua independente.

## 1. Topologia conferida e limites

| Componente ERP | Local atual |
| --- | --- |
| Código preservado | `/home/ubuntu/tatuzinV2` |
| Backend | Container `tatuzin-backend`, loopback `127.0.0.1:4000` |
| PostgreSQL 16 | Container `tatuzin-postgres`, volume persistente, sem porta pública |
| Compose efetivo | Projeto `backend`, `backend/docker-compose.vm.yml` + `backend/docker-compose.experience-test.yml` |
| Proxy HTTPS | Nginx existente; API, Owner e Admin em seus domínios atuais |
| Owner | `/var/www/tatuzin-owner-current` → `/var/www/tatuzin-owner-releases/<release>` |
| Admin | `/var/www/tatuzin-admin-current` → `/var/www/tatuzin-admin-releases/<release>` |
| Assinatura piloto | Diretório privado `.release-backups/android-pilot-signing/` |

Confira novamente os labels Compose e symlinks antes de cada publicação. O overlay chamado `experience-test` estava no container oficial nesta auditoria; ele habilita flags de experiência. Preservar a composição existente até uma decisão específica sobre essas flags. Não aplicar overlays de teste por conveniência.

`docker-compose.prod.yml` com Caddy é uma **topologia alternativa**. Não executar seu `up` na VM atual: as portas 80/443 pertencem ao Nginx. Não executar `docker compose down`, `down -v`, `--remove-orphans`, `docker system prune`, reset/seed ou restauração sobre banco oficial. Não editar serviços, diretórios, banco ou portas do OT. Uma publicação normal não requer reiniciar Nginx/PostgreSQL.

## 2. Preparar no notebook e publicar o código

Concluir revisão, testes dos projetos afetados, homologação necessária e autorização da publicação. Para o conjunto financeiro do PR #3, seguir [homologação](pr3-homologacao-financeira.md) e [runbook do caixa](cash-workspace-release-runbook.md). Backend compatível e migrações aditivas precedem novos clientes. O PR #3 deve continuar aberto até instrução explícita de merge.

No WSL, com árvore revisada:

```bash
cd /mnt/c/dev/Tatuzin
git status --short --branch
git diff --check
git diff
# Adicionar somente os arquivos revisados, por caminho explícito.
git add CAMINHO_REVISADO
git diff --cached
git commit -m 'fix: descreva a correção publicada'
git push origin HEAD:codex/checkpoint-tatuzin-20261121
git fetch origin codex/checkpoint-tatuzin-20261121
test "$(git rev-parse HEAD)" = "$(git rev-parse origin/codex/checkpoint-tatuzin-20261121)"
gh pr checks 3 --repo wilhamsouza/Tatuzin
gh run list --repo wilhamsouza/Tatuzin --branch codex/checkpoint-tatuzin-20261121 --limit 8
```

Falha do CI deve ser investigada no log (`gh run view ID --log-failed`), não ignorada nem escondida. Confira o SHA/commit do run; verificações antigas verdes não validam o novo código. Não usar force push. Nunca colocar token no remoto ou copiar `.env` para o Git. O workflow piloto produz apenas APK sem assinatura e **não faz deploy**.

## 3. Acessar a VM e congelar o candidato

Use a chave SSH pessoal autorizada e o alias `tatu-vm` configurado no notebook com o host correto. Não publicar chaves, senhas ou configuração privada. Abra uma sessão SSH normal; não reutilize um comando destinado ao OT.

Na VM:

```bash
set -euo pipefail
VM_REPO=/home/ubuntu/tatuzinV2
cd "$VM_REPO"
git status --short --branch
git fetch origin codex/checkpoint-tatuzin-20261121
# Substituir pelo SHA completo que foi revisado, testado e autorizado.
RELEASE_SHA=SHA_COMPLETO_APROVADO
git cat-file -e "$RELEASE_SHA^{commit}"
git merge-base --is-ancestor "$RELEASE_SHA" origin/codex/checkpoint-tatuzin-20261121
sudo docker inspect tatuzin-backend --format '{{index .Config.Labels "com.docker.compose.project.config_files"}}'
sudo docker inspect tatuzin-backend --format '{{index .Config.Labels "com.docker.compose.project"}}'
sudo docker ps --filter name=tatuzin --format '{{.Names}}\t{{.Image}}\t{{.Status}}'
curl -fsS http://127.0.0.1:4000/api/readiness
readlink -f /var/www/tatuzin-owner-current
readlink -f /var/www/tatuzin-admin-current
```

Pare se o SHA ainda não foi aprovado, a árvore tiver mudanças não compreendidas ou a topologia divergir. Não executar `git reset --hard` para limpar a VM. É possível construir de uma exportação do commit sem modificar o checkout em uso:

```bash
RELEASE_ID="erp-$(date -u +%Y%m%dT%H%M%SZ)-${RELEASE_SHA:0:12}"
PRIVATE_RELEASE="$HOME/tatuzin-private-releases/$RELEASE_ID"
umask 077
mkdir -p "$PRIVATE_RELEASE/source" "$PRIVATE_RELEASE/backup"
git archive "$RELEASE_SHA" | tar -x -C "$PRIVATE_RELEASE/source"
printf '%s\n' "$RELEASE_SHA" > "$PRIVATE_RELEASE/source-commit.txt"
```

A exportação não leva segredos. Use a configuração privada existente somente por caminho no host; não copiá-la para o contexto Docker ou builds web.

## 4. Backup verificável e rollback preparado

Antes de migrations/troca de serviços:

```bash
sudo docker inspect tatuzin-backend --format '{{.Image}}' > "$PRIVATE_RELEASE/backup/backend-image-id.txt"
PREVIOUS_IMAGE="tatuzin-backend:rollback-$RELEASE_ID"
sudo docker image tag "$(cat "$PRIVATE_RELEASE/backup/backend-image-id.txt")" "$PREVIOUS_IMAGE"
printf '%s\n' "$PREVIOUS_IMAGE" > "$PRIVATE_RELEASE/backup/backend-image-tag.txt"
readlink -f /var/www/tatuzin-owner-current > "$PRIVATE_RELEASE/backup/owner-link.txt"
readlink -f /var/www/tatuzin-admin-current > "$PRIVATE_RELEASE/backup/admin-link.txt"
cp "$VM_REPO/backend/.env.production" "$PRIVATE_RELEASE/backup/backend.env.production"
sudo docker exec tatuzin-postgres sh -c 'exec pg_dump -U "$POSTGRES_USER" -d "$POSTGRES_DB" -Fc' > "$PRIVATE_RELEASE/backup/database.dump"
pg_restore --list "$PRIVATE_RELEASE/backup/database.dump" > "$PRIVATE_RELEASE/backup/database-contents.txt"
sha256sum "$PRIVATE_RELEASE/backup/database.dump" > "$PRIVATE_RELEASE/backup/database.dump.sha256"
df -h "$PRIVATE_RELEASE"
```

O `pg_dump` é executado dentro do PostgreSQL 16 existente, sem divulgar senha. Se o cliente `pg_restore` 16 não estiver instalado na VM, use-o dentro de um container de teste isolado. Preserve também as configurações ERP Nginx/Compose e o backup privado da assinatura. Restrinja o acesso aos backups; nunca guardá-los em `/var/www` ou anexá-los a PR/Actions.

Ler o catálogo do dump não prova recuperação. Antes da troca, restaure-o em PostgreSQL 16 **separado, sem portas públicas**, verifique as migrations, contagens essenciais e amostras de sessões/vendas/auditoria. Exemplo de ensaio sem acesso à rede:

```bash
RESTORE_CONTAINER="tatuzin-restore-$RELEASE_ID"
sudo docker run -d --name "$RESTORE_CONTAINER" --network none \
  -e POSTGRES_HOST_AUTH_METHOD=trust postgres:16-alpine
# Aguarde este container responder pg_isready antes do próximo comando.
sudo docker exec "$RESTORE_CONTAINER" pg_isready -U postgres
sudo docker exec -i "$RESTORE_CONTAINER" pg_restore --exit-on-error --no-owner --no-privileges -U postgres -d postgres < "$PRIVATE_RELEASE/backup/database.dump"
sudo docker exec "$RESTORE_CONTAINER" psql -U postgres -d postgres -c 'SELECT count(*) FROM "_prisma_migrations";'
```

Compare dados e registre o aceite do ensaio em arquivo privado. O modo trust acima é apenas do container descartável sem rede. Ao concluir, remova **somente esse container de ensaio e seu volume anônimo** com `sudo docker rm -fv "$RESTORE_CONTAINER"`; nunca o PostgreSQL oficial. Faça cópia protegida do backup para outro meio conforme a política pessoal de recuperação.

## 5. Backend ARM64, migration e troca restrita

Na VM ARM64, construa pelo Dockerfile versionado. Não envie `node_modules` ou imagem x64 do notebook para a VM.

```bash
NEW_IMAGE="tatuzin-backend:$RELEASE_SHA"
sudo docker build --platform linux/arm64 -t "$NEW_IMAGE" "$PRIVATE_RELEASE/source/backend"
```

Mantenha o ambiente oficial existente. Não substituí-lo pelo `.env.production.example`: é apenas modelo e contém placeholders. `APP_ENV=production` valida configurações obrigatórias de e-mail, billing, CORS e proxy. `RUN_DB_MIGRATIONS=false` mantém migrations explícitas. Nunca mostrar `docker inspect` completo ou `compose config` completo em logs públicos, pois podem conter segredos.

Defina uma função somente para o serviço/projeto ERP já identificado:

```bash
erp_compose() {
  sudo env BACKEND_IMAGE="$1" docker compose --project-name backend \
    --project-directory "$VM_REPO/backend" \
    --env-file "$VM_REPO/backend/.env.production" \
    -f "$VM_REPO/backend/docker-compose.vm.yml" \
    -f "$VM_REPO/backend/docker-compose.experience-test.yml" "${@:2}"
}
erp_compose "$NEW_IMAGE" run --rm --no-deps backend npm run prisma:status
# Apenas após o backup/ensaio e aprovação da migration:
erp_compose "$NEW_IMAGE" run --rm --no-deps backend npm run prisma:deploy
erp_compose "$NEW_IMAGE" up -d --no-deps --no-build backend
```

Essa função reflete a composição observada em 01/12/2026, sem trocar PostgreSQL, proxy ou OT. Caso o deploy precise alterar também o Compose, revisar e fixar os arquivos correspondentes ao SHA antes de executar; não misturar configuração incompatível com a imagem nova. O container temporário de migration pode carregar o ambiente oficial, portanto evitar seu log completo em evidências públicas.

Confirme prontidão local/HTTPS antes de publicar clientes. Se falhar, preserve logs privados e volte a imagem anterior:

```bash
curl -fsS http://127.0.0.1:4000/api/readiness
curl -fsS https://api.tatuzin.com.br/api/readiness
sudo docker ps --filter name=tatuzin-backend --format '{{.Image}}\t{{.Status}}'
# Somente se necessário para rollback de código:
# erp_compose "$PREVIOUS_IMAGE" up -d --no-deps --no-build backend
```

Migrations aditivas permanecem. Não apagar tabelas ou restaurar dump sobre a base ativa durante rollback de aplicação. Uma restauração real pode perder operações posteriores e exige decisão própria e planejamento de indisponibilidade.

## 6. Owner e Admin: build e releases imutáveis

Depois de testes e autorização, faça os builds no **PowerShell** do notebook, com árvore limpa no SHA aprovado e SDK fixado:

```powershell
Set-Location C:\dev\Tatuzin
git status --short
$ReleaseSha = (git rev-parse HEAD).Trim()
Push-Location owner_web
flutter build web --release --dart-define=TATUZIN_OWNER_API_URL=https://api.tatuzin.com.br/api
Pop-Location
Push-Location admin_web
flutter build web --release --dart-define=TATUZIN_ADMIN_API_URL=https://api.tatuzin.com.br/api
Pop-Location
Compress-Archive -Path owner_web\build\web\* -DestinationPath "$env:TEMP\tatuzin-owner-$ReleaseSha.zip"
Compress-Archive -Path admin_web\build\web\* -DestinationPath "$env:TEMP\tatuzin-admin-$ReleaseSha.zip"
Get-FileHash "$env:TEMP\tatuzin-owner-$ReleaseSha.zip" -Algorithm SHA256
Get-FileHash "$env:TEMP\tatuzin-admin-$ReleaseSha.zip" -Algorithm SHA256
# Enviar somente os dois ZIPs para a pasta privada desta release na VM.
# scp CAMINHO_DO_ZIP tatu-vm:CAMINHO_PRIVADO_DA_RELEASE/
```

Confira os hashes após o transporte e extraia cada ZIP em staging privado. Não publicar o código fonte, ambientes, mapas com dados privados, banco ou assinatura. Registre `sourceCommit`, versão, data, hash do pacote e de `main.dart.js` em `release.json` no build público.

As configurações Nginx existentes têm rotas `/_releases/<nome>/` e links `*-current`. Para evitar misturar arquivos em cache entre releases, prepare o bootstrap do build **antes** da troca. Para cada painel, escolha um nome único (`owner-$RELEASE_ID`, `admin-$RELEASE_ID`), mantenha `<base href="/">` e aponte `entrypointBaseUrl`, `assetBase` e `canvasKitBaseUrl` para a release correspondente. O seguinte exemplo deve ser executado para cada diretório extraído, ajustando `STAGED_WEB` e `WEB_RELEASE`:

```bash
export STAGED_WEB="$PRIVATE_RELEASE/owner-web"
export WEB_RELEASE="owner-$RELEASE_ID"
python3 <<'PY'
import json, os, pathlib, re
root = pathlib.Path(os.environ['STAGED_WEB'])
name = os.environ['WEB_RELEASE']
assert re.fullmatch(r'[a-zA-Z0-9_-]+', name)
base = '/_releases/' + name + '/'
bootstrap = root / 'flutter_bootstrap.js'
text = bootstrap.read_text()
assert text.count('_flutter.loader.load({') == 1
text = re.sub(r'serviceWorkerSettings:\s*\{[^}]*\}\s*,?', '', text)
config = {'entrypointBaseUrl': base, 'assetBase': base, 'canvasKitBaseUrl': base+'canvaskit/'}
text = text.replace('_flutter.loader.load({', '_flutter.loader.load({config:'+json.dumps(config)+',', 1)
bootstrap.write_text(text)
index = root / 'index.html'
html = index.read_text()
assert 'src="flutter_bootstrap.js"' in html
html = html.replace('src="flutter_bootstrap.js"', 'src="'+base+'flutter_bootstrap.js"')
html = html.replace('href="favicon.png"', 'href="'+base+'favicon.png"')
# Retirar service workers antigos da origem; conferir atualização no navegador.
html = html.replace('</head>', '<script>if("serviceWorker" in navigator){navigator.serviceWorker.getRegistrations().then(rs=>rs.forEach(r=>r.unregister()));}</script></head>')
index.write_text(html)
PY
```

Valide o HTML/JavaScript resultante e teste carregamento/navegação antes da troca. A transformação só se aplica ao bootstrap padrão deste SDK: as asserts impedem aplicação silenciosa em formato diferente. Faça o mesmo para Admin com seu próprio staging/nome. Se o projeto passar a ter bootstrap customizado, adapte o procedimento à fonte versionada.

Na VM, exemplo Owner (repetir Admin com os caminhos próprios):

```bash
OWNER_RELEASE="owner-$RELEASE_ID"
test ! -e "/var/www/tatuzin-owner-releases/$OWNER_RELEASE"
sudo install -d -m 755 "/var/www/tatuzin-owner-releases/$OWNER_RELEASE"
sudo cp -a "$PRIVATE_RELEASE/owner-web/." "/var/www/tatuzin-owner-releases/$OWNER_RELEASE/"
sudo chmod -R a+rX "/var/www/tatuzin-owner-releases/$OWNER_RELEASE"
sudo ln -s "/var/www/tatuzin-owner-releases/$OWNER_RELEASE" "/var/www/tatuzin-owner-next-$RELEASE_ID"
sudo mv -Tf "/var/www/tatuzin-owner-next-$RELEASE_ID" /var/www/tatuzin-owner-current
```

Não sobrescrever uma release existente nem apagar a anterior. O rename do link é atômico; não é necessário recarregar Nginx. Faça smoke test de login/rota profunda, navegação móvel, CORS e dados de uma conta autorizada. Verifique HTML/entradas `Cache-Control: no-store`, arquivos versionados e igualdade do SHA-256 de `main.dart.js` servido com o build publicado. Compare `release.json` ao SHA aprovado. Não usar credenciais reais em screenshots ou logs de CI.

Rollback web: criar outro link temporário apontando para o caminho salvo em `backup/owner-link.txt` ou `admin-link.txt` e fazer o mesmo `mv -Tf`. Preservar ambas as releases para recuperação e clientes com página aberta.

## 7. APK e chave persistente

O workflow `Experience pilot APK` mantém uma configuração histórica `1.0.5-pilot`: seu artefato não equivale automaticamente ao release 1.0.10 do manifesto. Para distribuir uma versão futura, conferir explicitamente `versionName`, `versionCode`, package, endpoint, SHA de origem e certificado. Não distribuir o APK só porque o CI ficou verde.

O notebook pode gerar o candidato piloto sem assinatura, conforme [setup](SETUP_WINDOWS.md). Transfira somente o APK e checksum para staging privado. Na VM, com `aapt`/`apksigner` existentes e apenas após a revisão:

```bash
export TATUZIN_PILOT_SIGNING_DIR=/home/ubuntu/tatuzinV2/.release-backups/android-pilot-signing
bash "$PRIVATE_RELEASE/source/backend/scripts/sign-pilot-apk.sh" \
  "$PRIVATE_RELEASE/tatuzin-pilot-unsigned.apk" \
  "$PRIVATE_RELEASE/tatuzin-pilot-signed.apk"
apksigner verify --verbose --print-certs "$PRIVATE_RELEASE/tatuzin-pilot-signed.apk"
sha256sum "$PRIVATE_RELEASE/tatuzin-pilot-signed.apk"
```

Alinhe previamente o APK com `zipalign -P 16` se o candidato ainda não estiver alinhado; não alterar o APK depois de assinado. O script existente aceita somente `br.com.tatuzin.gestao.pilot2` e confere o certificado fixado. A chave original continua na VM com permissão restrita. Não regenerar, sobrescrever ou publicar `pilot.p12`, `password` ou `keystore.properties`; backup adicional deve ser privado e protegido. Release do pacote oficial exige sua própria chave original autorizada, distinta do piloto.

Antes de disponibilizar o APK, confira versão crescente, certificado, endpoint e atualização em aparelho de teste, preservando dados offline e a instalação anterior. Publicação em Google Play/distribuição pública requer sua própria autorização e o [checklist existente](google-play-release-checklist.md).

## 8. Encerrar e registrar

Registrar SHA, CI, imagem ARM64, migrations, releases web, checksums de artefatos, saúde antes/depois e rollback em evidência privada sem segredos. Atualizar `PROJECT_STATUS.md` com os componentes efetivamente publicados. Confirmar backend/PostgreSQL saudáveis, Owner/Admin HTTP 200 e preservação da assinatura. Publicar o registro documental com push normal; não fazer merge automático nem usar limpeza global de Docker ou arquivos da VM.
