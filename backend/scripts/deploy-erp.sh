#!/usr/bin/env bash
# Invoked ONLY by an explicitly authorized PowerShell publication or rollback.
set -Eeuo pipefail
umask 077
[[ $# == 5 ]] || { echo 'Usage: deploy-erp.sh apply|rollback RELEASE_DIR APPROVED_SHA backend,owner,admin yes|no' >&2; exit 2; }
action=$1 root=$2 sha=$3 selection=$4 migrations=$5
[[ $action == apply || $action == rollback ]]
[[ $sha =~ ^[a-f0-9]{40}$ ]]
[[ $root =~ ^/home/ubuntu/tatuzin-private-releases/erp-[0-9]{8}T[0-9]{6}Z-[a-f0-9]{12}$ ]]
[[ $selection =~ ^(backend|owner|admin)(,(backend|owner|admin))*$ ]]
[[ $migrations == yes || $migrations == no ]]
repo=/home/ubuntu/tatuzinV2
id=${root##*/}
exec 9>/home/ubuntu/tatuzin-private-releases/.erp-deploy.lock
flock -n 9 || { echo 'Another ERP publication is running.' >&2; exit 1; }
cd "$repo"
sudo -n true
[[ $(uname -m) == aarch64 ]]
project=$(sudo -n docker inspect tatuzin-backend --format '{{index .Config.Labels "com.docker.compose.project"}}')
files=$(sudo -n docker inspect tatuzin-backend --format '{{index .Config.Labels "com.docker.compose.project.config_files"}}')
[[ $project == backend ]]
[[ $files == "$repo/backend/docker-compose.vm.yml,$repo/backend/docker-compose.experience-test.yml" ]]
[[ $(sudo -n docker exec tatuzin-postgres postgres --version) == *' 16.'* ]]
compose() {
  sudo -n env BACKEND_IMAGE="$1" docker compose --project-name backend \
    --project-directory "$repo/backend" --env-file "$repo/backend/.env.production" \
    -f "$repo/backend/docker-compose.vm.yml" -f "$repo/backend/docker-compose.experience-test.yml" "${@:2}"
}
health_api() {
  for attempt in {1..30}; do
    if curl -fsS --max-time 5 http://127.0.0.1:4000/api/readiness > "$root/readiness.json" &&
      python3 -c 'import json,sys; assert json.load(open(sys.argv[1]))["ready"] is True' "$root/readiness.json"; then
      curl -fsS --max-time 20 https://api.tatuzin.com.br/api/readiness >/dev/null
      return
    fi
    sleep 2
  done
  return 1
}
rollback_component() {
  local component=$1 backup="$root/backup/$1"
  [[ -f "$backup/ready" ]]
  if [[ $component == backend ]]; then
    local previous
    previous=$(cat "$backup/backend-image-tag.txt")
    [[ $previous =~ ^tatuzin-backend:rollback-erp- ]]
    compose "$previous" up -d --no-deps --no-build backend >"$root/rollback-backend.log" 2>&1
    health_api
  else
    local target current next
    target=$(cat "$backup/web-link.txt")
    [[ $target == /var/www/tatuzin-"$component"-releases/* && -d $target ]]
    current="/var/www/tatuzin-$component-current"
    next="/var/www/tatuzin-$component-rollback-$id-$$"
    sudo -n ln -s "$target" "$next"
    sudo -n mv -Tf "$next" "$current"
    local domain=painel
    [[ $component == owner ]] || domain=admin
    curl -fsS --max-time 20 "https://$domain.tatuzin.com.br/" >/dev/null
  fi
}
IFS=, read -ra components <<< "$selection"
if [[ $action == rollback ]]; then
  [[ $(cat "$root/source-commit.txt") == "$sha" ]]
  for component in "${components[@]}"; do rollback_component "$component"; done
  echo 'ERP application rollback completed. Database was preserved.'
  exit
fi
[[ -z $(git status --porcelain) ]] || { echo 'VM checkout has local changes; stop and review.' >&2; exit 1; }
git fetch origin codex/checkpoint-tatuzin-20261121
git merge-base --is-ancestor "$sha" origin/codex/checkpoint-tatuzin-20261121
git merge-base --is-ancestor HEAD "$sha" || { echo 'Candidate would rewind the deploy checkout.' >&2; exit 1; }
cmp "$root/incoming/deploy-erp.sh" <(git show "$sha:backend/scripts/deploy-erp.sh")
cmp "$root/incoming/stage-web-release.py" <(git show "$sha:backend/scripts/stage-web-release.py")
python3 - "$root/incoming/release.json" "$sha" "$id" "$selection" "$migrations" <<'PY'
import hashlib,json,pathlib,re,subprocess,sys
path,sha,name,selection,allow=sys.argv[1:]
m=json.load(open(path)); assert m['schemaVersion']==1 and m['sourceCommit']==sha and m['releaseId']==name
base=m['baseCommit']; assert re.fullmatch('[a-f0-9]{40}',base)
subprocess.run(['git','merge-base','--is-ancestor',base,sha],check=True)
files=subprocess.check_output(['git','diff','--name-only',base,sha],text=True).splitlines()
patterns={'backend':r'^backend/(src/|prisma/|package(-lock)?\.json$|tsconfig\.json$|Dockerfile$|docker-entrypoint\.sh$)', 'owner':r'^(owner_web|packages/tatuzin_design_system)/(lib/|web/|assets/|pubspec\.(yaml|lock)$)', 'admin':r'^(admin_web|packages/tatuzin_design_system)/(lib/|web/|assets/|pubspec\.(yaml|lock)$)'}
for c in selection.split(','):
    assert c in m['components'] and any(re.search(patterns[c],f) and not f.endswith('.test.ts') for f in files), 'Unchanged component requested'
    if c=='backend':
        changes=any(f.startswith('backend/prisma/migrations/') for f in files)
        assert not changes or allow=='yes', 'Migration approval required'
    else:
        artifacts=[a for a in m['artifacts'] if a['name']==c+'.tar.gz']; assert len(artifacts)==1
        assert hashlib.sha256((pathlib.Path(path).parent/artifacts[0]['name']).read_bytes()).hexdigest()==artifacts[0]['sha256']
assert not any(re.search(r'^backend/.*compose.*\.ya?ml$|^\.flutter-version$|^\.node-version$|^config/',f) for f in files), 'Runtime/config change requires separate review'
PY
if [[ ! -d $root/source ]]; then
  mkdir "$root/source"
  git archive "$sha" | tar -x -C "$root/source"
  printf '%s\n' "$sha" > "$root/source-commit.txt"
fi
[[ $(cat "$root/source-commit.txt") == "$sha" ]]
mkdir -p "$root/backup"
active_component='' restore_container=''
on_error() {
  local code=$?
  trap - ERR
  if [[ -n $restore_container ]]; then sudo -n docker rm -fv "$restore_container" > /dev/null 2>&1 || true; fi
  if [[ -n $active_component ]]; then
    echo "Publication failed; attempting application rollback for $active_component." >&2
    rollback_component "$active_component" || echo "Rollback failed: follow docs/DEPLOYMENT.md using $root/backup." >&2
  fi
  echo "Stopped. Private evidence: $root (no automatic database restore)." >&2
  exit "$code"
}
trap on_error ERR
for component in "${components[@]}"; do
  backup="$root/backup/$component"
  [[ ! -e $backup ]] || { echo 'Publication already attempted; inspect evidence and prepare a new release.' >&2; exit 1; }
  mkdir "$backup"
  cp "$repo/backend/.env.production" "$backup/backend.env.production"
  cp "$repo/backend/docker-compose.vm.yml" "$repo/backend/docker-compose.experience-test.yml" "$backup/"
  sudo -n tar -czf "$backup/nginx.tar.gz" -C /etc/nginx sites-available sites-enabled
  sudo -n chown "$(id -u):$(id -g)" "$backup/nginx.tar.gz"
  sudo -n docker exec tatuzin-postgres sh -c 'exec pg_dump -U "$POSTGRES_USER" -d "$POSTGRES_DB" -Fc' > "$backup/database.dump"
  sha256sum "$backup/database.dump" > "$backup/database.dump.sha256"
  sudo -n docker exec -i tatuzin-postgres pg_restore --list < "$backup/database.dump" > "$backup/database-contents.txt"
  # Prove recovery using a separate container with no network; official database is never restored.
  restore_container="tatuzin-erp-restore-${sha:0:12}-$component-$$"
  sudo -n docker run -d --name "$restore_container" --network none --memory 512m \
    -e POSTGRES_HOST_AUTH_METHOD=trust postgres:16-alpine > "$backup/restore-container.txt"
  ready=false
  for attempt in {1..30}; do
    if sudo -n docker exec "$restore_container" pg_isready -U postgres >/dev/null 2>&1; then ready=true; break; fi
    sleep 1
  done
  [[ $ready == true ]]
  sudo -n docker exec -i "$restore_container" pg_restore --exit-on-error --no-owner --no-privileges -U postgres -d postgres \
    < "$backup/database.dump" > "$backup/restore.log" 2>&1
  sudo -n docker exec "$restore_container" psql -U postgres -d postgres -v ON_ERROR_STOP=1 -Atc \
    'SELECT count(*) FROM "_prisma_migrations"; SELECT count(*) FROM "Company"; SELECT count(*) FROM "Sale"; SELECT count(*) FROM "CashSession"; SELECT count(*) FROM "AdminAuditLog";' > "$backup/restored-counts.txt"
  sudo -n docker rm -fv "$restore_container" >/dev/null
  restore_container=''
  if [[ $component == backend ]]; then
    previous="tatuzin-backend:rollback-$id"
    sudo -n docker inspect tatuzin-backend --format '{{.Image}}' > "$backup/backend-image-id.txt"
    sudo -n docker image tag "$(cat "$backup/backend-image-id.txt")" "$previous"
    printf '%s\n' "$previous" > "$backup/backend-image-tag.txt"
    image="tatuzin-backend:$sha"
    sudo -n docker build --platform linux/arm64 -t "$image" "$root/source/backend" > "$root/build-backend.log" 2>&1
    touch "$backup/ready"
    # Inspect in memory; never print effective env/credentials. Stop on implicit migrations.
    compose "$image" config --format json | python3 -c 'import json,sys; c=json.load(sys.stdin); assert c["services"]["backend"]["image"]==sys.argv[1]; assert str(c["services"]["backend"].get("environment",{}).get("RUN_DB_MIGRATIONS","false")).lower()=="false"' "$image"
    if ! compose "$image" run --rm --no-deps -e RUN_DB_MIGRATIONS=false backend npm run prisma:status > "$root/migration-status.log" 2>&1; then
      [[ $migrations == yes ]] || { echo 'Pending/failed migration status; stop and review private log.' >&2; exit 1; }
    fi
    # migrate deploy is safe for an already current schema; always requires explicit approval
    # when the candidate contains migration changes.
    if [[ $migrations == yes ]]; then
      compose "$image" run --rm --no-deps -e RUN_DB_MIGRATIONS=false backend npm run prisma:deploy > "$root/migrations.log" 2>&1
    fi
    active_component=backend
    compose "$image" up -d --no-deps --no-build backend > "$root/switch-backend.log" 2>&1
    health_api
  else
    current="/var/www/tatuzin-$component-current"
    readlink -f "$current" > "$backup/web-link.txt"
    target=$(cat "$backup/web-link.txt")
    [[ $target == /var/www/tatuzin-"$component"-releases/* && -d $target ]]
    web_name="$component-$id"
    stage="$root/$component-web"
    python3 "$root/source/backend/scripts/stage-web-release.py" "$root/incoming/$component.tar.gz" "$stage" "$web_name" "$sha"
    public="/var/www/tatuzin-$component-releases/$web_name"
    [[ ! -e $public ]]
    sudo -n install -d -m 755 "$public"
    sudo -n cp -a "$stage/." "$public/"
    sudo -n chmod -R a+rX "$public"
    touch "$backup/ready"
    active_component=$component
    next="/var/www/tatuzin-$component-next-$id-$$"
    sudo -n ln -s "$public" "$next"
    sudo -n mv -Tf "$next" "$current"
    domain=painel
    [[ $component == owner ]] || domain=admin
    curl -fsS --max-time 20 "https://$domain.tatuzin.com.br/" > "$root/$component-served.html"
    curl -fsS --max-time 20 "https://$domain.tatuzin.com.br/_releases/$web_name/main.dart.js" | sha256sum > "$root/$component-served-js.sha256"
    [[ $(cut -d' ' -f1 "$root/$component-served-js.sha256") == $(sha256sum "$stage/main.dart.js" | cut -d' ' -f1) ]]
    curl -fsS --max-time 20 "https://$domain.tatuzin.com.br/release.json" | python3 -c 'import json,sys; assert json.load(sys.stdin)["sourceCommit"]==sys.argv[1]' "$sha"
  fi
  active_component=''
  touch "$backup/completed"
done
# Fast-forward the deploy checkout only after successful checks. Never reset or clean it.
git merge --ff-only "$sha"
echo "Authorized ERP publication completed: $sha ($selection). Private backup: $root/backup"
