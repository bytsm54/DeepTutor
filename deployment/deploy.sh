#!/usr/bin/env bash
set -euo pipefail
umask 077

repo=$(git -C "$(dirname "$0")/.." rev-parse --show-toplevel)
home_dir=${DEEPTUTOR_DEPLOY_DIR:-/home/ubuntu/deeptutor}
base_revision=4c1e000d8563c5ac3b231baaaf149dc4dc4d2406
version=1.7.3
case "${1:-}" in
  ""|--prepare) ;;
  *) printf 'Usage: %s [--prepare]\n' "$0" >&2; exit 2 ;;
esac

cd "$repo"
test "$(git branch --show-current)" = custom || { echo "Switch to custom before deployment." >&2; exit 1; }
test -z "$(git status --porcelain)" || { echo "The server checkout has uncommitted changes." >&2; exit 1; }

# Re-execute after the fast-forward so that this run uses the fetched script.
if [ "${DEEPTUTOR_DEPLOY_FETCHED:-}" != 1 ]; then
  git fetch origin custom
  git merge --ff-only origin/custom
  export DEEPTUTOR_DEPLOY_FETCHED=1
  exec bash "$repo/deployment/deploy.sh" "$@"
fi

revision=$(git rev-parse HEAD)
test "$revision" = "$(git rev-parse origin/custom)"
git merge-base --is-ancestor "$base_revision" "$revision"

# The base image contains the pinned upstream backend and dependencies.
if ! git diff --quiet "$base_revision" "$revision" -- deeptutor deeptutor_cli deeptutor_web scripts requirements requirements.txt pyproject.toml build_metadata.py Dockerfile; then
  echo "Backend, dependencies, or runtime changed since v$version. Update the base image and deployment patches before deploying." >&2
  exit 1
fi

cd "$home_dir"
exec 9>.deploy.lock
flock -n 9 || { echo "A DeepTutor deployment is already running." >&2; exit 1; }
container=$(sudo -n docker compose ps -q deeptutor)
test -n "$container"
test "$(sudo -n docker inspect --format '{{.State.Health.Status}}' "$container")" = healthy
running_revision=$(sudo -n docker inspect --format '{{index .Config.Labels "org.opencontainers.image.revision"}}' "$container")
base_files=(Dockerfile.base patch-server.mjs patch-sol-picker.mjs patch-openai-defaults.mjs verify-openai-defaults.py deeptutor-chromium)
for i in "${!base_files[@]}"; do base_files[i]="deployment/${base_files[i]}"; done
build_files=("${base_files[@]}" deployment/Dockerfile.web)
if [ "${1:-}" != --prepare ] &&
   git -C "$repo" cat-file -e "${running_revision}^{commit}" 2>/dev/null &&
   git -C "$repo" diff --quiet "$running_revision" "$revision" -- web deeptutor/__version__.py "${build_files[@]}"; then
  printf 'Already deployed: application source is identical to %s. Checkout: %s.\n' "$running_revision" "$revision"
  exit 0
fi

stage=$(mktemp -d "$home_dir/.git-deploy.XXXXXX")
candidate=""
stopped=0
cleanup() {
  status=$?
  trap - EXIT
  if [ "$status" -ne 0 ] && [ "$stopped" = 1 ]; then
    if ! cp -p "$backup/compose.yaml" "$candidate" ||
       ! mv -f "$candidate" "$home_dir/compose.yaml" ||
       ! sudo -n docker compose up -d --no-build --wait --wait-timeout 120 deeptutor; then
      echo "Automatic rollback failed; check the server immediately." >&2
    fi
  fi
  [ -z "$candidate" ] || rm -f "$candidate"
  rm -rf "$stage"
  exit "$status"
}
trap cleanup EXIT

base_key=$(git -C "$repo" ls-tree "$revision" -- "${base_files[@]}" | git hash-object --stdin)
base="deeptutor-local:base-$version-${base_key:0:12}"
image="deeptutor-local:git-${revision:0:12}"
if ! sudo -n docker image inspect "$base" >/dev/null 2>&1; then
  mkdir "$stage/base"
  git -C "$repo" archive "$revision" "${base_files[@]}" | tar -xf - -C "$stage/base"
  sudo -n docker build -f "$stage/base/deployment/Dockerfile.base" -t "$base" "$stage/base"
fi
if ! sudo -n docker image inspect "$image" >/dev/null 2>&1; then
  mkdir "$stage/web"
  git -C "$repo" archive --prefix=src/ "$revision" web deeptutor/__version__.py | tar -xf - -C "$stage/web"
  git -C "$repo" show "$revision:deployment/Dockerfile.web" > "$stage/web/Dockerfile.web"
  sudo -n docker build --build-arg "BASE=$base" --label "org.opencontainers.image.revision=$revision" \
    -f "$stage/web/Dockerfile.web" -t "$image" "$stage/web"
fi
test "$(sudo -n docker image inspect --format '{{index .Config.Labels "org.opencontainers.image.revision"}}' "$image")" = "$revision"
if [ "${1:-}" = --prepare ]; then
  printf 'Prepared %s from %s\n' "$image" "$revision"
  exit 0
fi

backup=$(mktemp -d "$home_dir/backups/git-deploy-${revision:0:12}-$(date +%Y%m%d-%H%M%S).XXXXXX")
cp -p compose.yaml .env "$backup/"
if [ -f model-picker/settings.py ]; then
  mkdir "$backup/model-picker"
  cp -p model-picker/settings.py "$backup/model-picker/"
fi
candidate=$(mktemp "$home_dir/.compose-git-deploy.XXXXXX")
volume=$(sudo -n docker inspect --format '{{range .Mounts}}{{if eq .Destination "/app/data"}}{{.Name}}{{end}}{{end}}' "$container")
sudo -n docker compose config --format json > "$stage/before.json"
test -n "$volume"
test "$volume" = "$(jq -er '.volumes["deeptutor-data"].name' "$stage/before.json")"
new_volume="$volume"
legacy_mount=./model-picker/settings.py:/app/deeptutor/api/routers/settings.py:ro
if grep -Fxq "      - $legacy_mount" compose.yaml; then
  # Preserve the pre-upgrade volume intact in case the new backend migrates it.
  new_volume="deeptutor_deeptutor-data-$version-${revision:0:12}"
  if sudo -n docker volume inspect "$new_volume" >/dev/null 2>&1; then
    new_volume="$new_volume-$(date +%s)"
    ! sudo -n docker volume inspect "$new_volume" >/dev/null 2>&1
  fi
fi
awk -v image="$image" -v old="$volume" -v new="$new_volume" -v mount="$legacy_mount" '
  /^    image: / {print "    image: " image; images++; next}
  new != old && $0 == "      - " mount {mounts++; next}
  new != old && /^  deeptutor-data:[[:space:]]*$/ {print "  deeptutor-data:\n    name: " new; volumes++; next}
  {print}
  END {if (images != 1 || (new != old && (mounts != 1 || volumes != 1))) exit 1}
' compose.yaml > "$candidate"
chmod --reference=compose.yaml "$candidate"
test "$(sudo -n docker compose -f "$candidate" config --images)" = "$image"
jq -S --arg volume "$new_volume" --arg old "$volume" --arg image "$image" '
  .services.deeptutor.image = $image |
  .volumes["deeptutor-data"].name = $volume |
  if $volume != $old then
    .services.deeptutor.volumes |= map(select(.target != "/app/deeptutor/api/routers/settings.py"))
  else . end
' "$stage/before.json" > "$stage/expected.json"
sudo -n docker compose -f "$candidate" config --format json | jq -S . > "$stage/after.json"
cmp -s "$stage/expected.json" "$stage/after.json"
cmp -s compose.yaml "$backup/compose.yaml"

stopped=1
sudo -n docker compose stop -t 20 deeptutor
sudo -n docker run --rm --network none --user 0 --entrypoint tar --mount "type=volume,source=$volume,target=/app/data,readonly" "$base" -C /app/data -czf - . > "$backup/runtime-data.tgz"
tar -tzf "$backup/runtime-data.tgz" > /dev/null
sudo -n docker run --rm --network none --user 0 --entrypoint /bin/sh --tmpfs /app/data:rw,nosuid,nodev,size=256m --mount "type=bind,source=$backup,target=/backup" --mount "type=bind,source=$repo/deployment/snapshot-databases.py,target=/snapshot.py,readonly" "$base" -ec 'tar -xzf /backup/runtime-data.tgz -C /app/data; /opt/deeptutor-venv/bin/python /snapshot.py'
if [ "$volume" != "$new_volume" ]; then
  sudo -n docker volume create --label com.docker.compose.project=deeptutor \
    --label com.docker.compose.volume=deeptutor-data "$new_volume"
  sudo -n docker run --rm -i --network none --user 0 --entrypoint tar \
    --mount "type=volume,source=$new_volume,target=/app/data" "$base" \
    -C /app/data -xzf - < "$backup/runtime-data.tgz"
fi
mv -f "$candidate" compose.yaml
sudo -n docker compose up -d --no-build --wait --wait-timeout 120 deeptutor
container=$(sudo -n docker compose ps -q deeptutor)
test "$(sudo -n docker inspect --format '{{.Config.Image}}' "$container")" = "$image"
test "$(sudo -n docker inspect --format '{{range .Mounts}}{{if eq .Destination "/app/data"}}{{.Name}}{{end}}{{end}}' "$container")" = "$new_volume"
curl -fsS --max-time 10 http://127.0.0.1:3782/login > /dev/null
sudo -n docker cp "$backup/database-baseline.json" "$container:/tmp/database-baseline.json"
verified=0
sudo -n docker exec -i --user 0 "$container" /opt/deeptutor-venv/bin/python - < "$repo/deployment/verify-databases.py" || verified=$?
sudo -n docker exec --user 0 "$container" rm -f /tmp/database-baseline.json
test "$verified" -eq 0
stopped=0
printf 'Deployed %s. Backup: %s\n' "$revision" "$backup"
