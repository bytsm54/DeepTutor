#!/usr/bin/env bash
set -euo pipefail
umask 077

repo=$(git -C "$(dirname "$0")/.." rev-parse --show-toplevel)
home_dir=${DEEPTUTOR_DEPLOY_DIR:-/home/ubuntu/deeptutor}
mode=${1:-}
case "$mode:$#" in
  :0|--prepare:1) ;;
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
source "$repo/deployment/image-source.sh"
check_base_source "$revision"

cd "$home_dir"
exec 9>.deploy.lock
flock -n 9 || { echo "A DeepTutor deployment is already running." >&2; exit 1; }
container=$(sudo -n docker compose ps -q deeptutor)
test -n "$container"
test "$(sudo -n docker inspect --format '{{.State.Health.Status}}' "$container")" = healthy
running_revision=$(sudo -n docker inspect --format '{{index .Config.Labels "org.opencontainers.image.revision"}}' "$container")
if git -C "$repo" cat-file -e "${running_revision}^{commit}" 2>/dev/null &&
   git -C "$repo" diff --quiet "$running_revision" "$revision" -- web deeptutor/__version__.py "${build_files[@]}"; then
  printf 'Already deployed: application source is identical to %s. Checkout: %s.\n' "$running_revision" "$revision"
  exit 0
fi

image="deeptutor-local:git-${revision:0:12}"
base_key=$(git -C "$repo" ls-tree "$revision" -- "${base_files[@]}" | git hash-object --stdin)
base="deeptutor-local:base-$version-${base_key:0:12}"
reserve_bytes=$((3 * 1024 * 1024 * 1024))
docker_root=$(sudo -n docker info --format '{{.DockerRootDir}}')
# The containerd image store can write outside DockerRootDir.
docker_paths=("$docker_root")
if [[ $(sudo -n docker info --format '{{json .DriverStatus}}') == *io.containerd.snapshotter.v1* ]] &&
   sudo -n test -d /var/lib/containerd; then
  docker_paths+=(/var/lib/containerd)
fi

check_space() {
  local required=$((reserve_bytes + $1)) path available
  shift
  for path in "$@"; do
    available=$(sudo -n df -B1 --output=avail -- "$path" | awk 'NR == 2 { print $1 }')
    if [[ ! "$available" =~ ^[0-9]+$ ]] || [ "$available" -lt "$required" ]; then
      printf 'Insufficient free space at %s: available %s bytes, need %s bytes including the 3 GiB service reserve.\n' \
        "$path" "${available:-unknown}" "$required" >&2
      return 1
    fi
  done
}

verify_image() {
  test "$(sudo -n docker image inspect --format '{{index .Config.Labels "org.opencontainers.image.revision"}}' "$image")" = "$revision"
  test "$(sudo -n docker image inspect --format '{{.Os}}/{{.Architecture}}' "$image")" = "$(sudo -n docker version --format '{{.Server.Os}}/{{.Server.Arch}}')"
}

prune_retired_images() {
  local current previous previous_config config retired
  current=$(sudo -n docker inspect --format '{{.Config.Image}}' "$container")
  previous_config=$(find "$home_dir/backups" -mindepth 2 -maxdepth 2 -type f \
    -path "*/git-deploy-${running_revision:0:12}-*/compose.yaml" | sort | tail -1)
  if [ -n "$previous_config" ]; then
    previous=$(awk '/^    image: / {print $2; exit}' "$previous_config")
    if [ -n "$previous" ]; then
      for config in "$home_dir"/backups/git-deploy-*/compose.yaml; do
        [ -f "$config" ] || continue
        retired=$(awk '/^    image: / {print $2; exit}' "$config")
        if [[ "$retired" =~ ^deeptutor-local:git-[0-9a-f]{12}$ &&
              "$retired" != "$current" && "$retired" != "$previous" && "$retired" != "$image" ]] &&
           sudo -n docker image inspect "$retired" >/dev/null 2>&1; then
          sudo -n docker image rm "$retired" || echo "Could not remove retired image $retired." >&2
        fi
      done
    fi
  fi
  while IFS= read -r retired; do
    if [[ "$retired" =~ ^deeptutor-local:base-[0-9]+\.[0-9]+\.[0-9]+-[0-9a-f]{12}$ &&
          "$retired" != "$base" && "$retired" != "$current" ]]; then
      sudo -n docker image rm "$retired" || echo "Could not remove retired base $retired." >&2
    fi
  done < <(sudo -n docker image ls deeptutor-local --format '{{.Repository}}:{{.Tag}}')
}

guarded_build() {
  local build_budget="$1" result=0
  shift
  check_space "$build_budget" / "$home_dir" "${docker_paths[@]}" || return 1
  sudo -n docker build "$@" &
  build_pid=$!
  while kill -0 "$build_pid" 2>/dev/null; do
    # Cancel above the service reserve so Docker has room to unwind the build.
    if ! check_space "$((512 * 1024 * 1024))" / "$home_dir" "${docker_paths[@]}"; then
      echo "Cancelling DeepTutor build to protect the shared disk." >&2
      return 1
    fi
    sleep 1
  done
  wait "$build_pid" || result=$?
  build_pid=""
  return "$result"
}

stage=$(mktemp -d "$home_dir/.git-deploy.XXXXXX")
candidate=""
stopped=0
build_pid=""
cleanup() {
  status=$?
  trap - EXIT
  if [ -n "$build_pid" ]; then
    sudo -n kill -TERM "$build_pid" 2>/dev/null || true
    wait "$build_pid" 2>/dev/null || true
  fi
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
trap 'exit 130' INT
trap 'exit 143' TERM HUP

if ! sudo -n docker image inspect "$image" >/dev/null 2>&1; then
  prune_retired_images
  if ! sudo -n docker image inspect "$base" >/dev/null 2>&1; then
    mkdir "$stage/base"
    git -C "$repo" archive "$revision" "${base_files[@]}" | tar -xf - -C "$stage/base"
    guarded_build "$((8 * 1024 * 1024 * 1024))" \
      -f "$stage/base/deployment/Dockerfile.base" -t "$base" "$stage/base"
  fi
  check_space "$((3 * 1024 * 1024 * 1024))" / "$home_dir" "${docker_paths[@]}"
  mkdir "$stage/web"
  git -C "$repo" archive --prefix=src/ "$revision" web deeptutor/__version__.py | tar -xf - -C "$stage/web"
  git -C "$repo" show "$revision:deployment/Dockerfile.web" > "$stage/web/Dockerfile.web"
  guarded_build "$((3 * 1024 * 1024 * 1024))" \
    --build-arg "BASE=$base" --label "org.opencontainers.image.revision=$revision" \
    -f "$stage/web/Dockerfile.web" -t "$image" "$stage/web"
fi
verify_image
if [ "$mode" = --prepare ]; then
  printf 'Prepared %s from %s\n' "$image" "$revision"
  exit 0
fi

volume=$(sudo -n docker inspect --format '{{range .Mounts}}{{if eq .Destination "/app/data"}}{{.Name}}{{end}}{{end}}' "$container")
test -n "$volume"
volume_path=$(sudo -n docker volume inspect --format '{{.Mountpoint}}' "$volume")
volume_bytes=$(sudo -n du --apparent-size -s -B1 -- "$volume_path" | cut -f1)
allocated_bytes=$(sudo -n du -s -B1 -- "$volume_path" | cut -f1)
[[ "$volume_bytes" =~ ^[0-9]+$ && "$allocated_bytes" =~ ^[0-9]+$ ]]
if [ "$allocated_bytes" -gt "$volume_bytes" ]; then
  volume_bytes=$allocated_bytes
fi
# Cover the archive and a second copy of the data for version upgrades.
check_space "$((2 * volume_bytes + 128 * 1024 * 1024))" / "$home_dir/backups" "${docker_paths[@]}"

backup=$(mktemp -d "$home_dir/backups/git-deploy-${revision:0:12}-$(date +%Y%m%d-%H%M%S).XXXXXX")
cp -p compose.yaml .env "$backup/"
if [ -f model-picker/settings.py ]; then
  mkdir "$backup/model-picker"
  cp -p model-picker/settings.py "$backup/model-picker/"
fi
candidate=$(mktemp "$home_dir/.compose-git-deploy.XXXXXX")
sudo -n docker compose config --format json > "$stage/before.json"
test "$volume" = "$(jq -er '.volumes["deeptutor-data"].name' "$stage/before.json")"
new_volume="$volume"
legacy_mount=./model-picker/settings.py:/app/deeptutor/api/routers/settings.py:ro
legacy=0
if grep -Fxq "      - $legacy_mount" compose.yaml; then
  legacy=1
fi
running_version=$(sudo -n docker exec --user 1000:1000 "$container" /opt/deeptutor-venv/bin/python -c 'from deeptutor.__version__ import __version__; print(__version__)')
if [ "$running_version" != "$version" ] || [ "$legacy" = 1 ]; then
  # Preserve the pre-upgrade volume intact in case the new backend migrates it.
  new_volume="deeptutor_deeptutor-data-$version-${revision:0:12}"
  if sudo -n docker volume inspect "$new_volume" >/dev/null 2>&1; then
    new_volume="$new_volume-$(date +%s)"
    ! sudo -n docker volume inspect "$new_volume" >/dev/null 2>&1
  fi
fi
awk -v image="$image" -v old="$volume" -v new="$new_volume" -v mount="$legacy_mount" -v legacy="$legacy" '
  /^    image: / {print "    image: " image; images++; next}
  legacy && $0 == "      - " mount {mounts++; next}
  /^  [^ ]/ {in_data_volume=0}
  new != old && /^  deeptutor-data:[[:space:]]*$/ {
    print "  deeptutor-data:\n    name: " new; volumes++; in_data_volume=1; next
  }
  in_data_volume && /^    name: / {next}
  {print}
  END {if (images != 1 || mounts != legacy || (new != old && volumes != 1)) exit 1}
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
sudo -n docker run --rm --network none --user 0 --entrypoint tar --mount "type=volume,source=$volume,target=/app/data,readonly" "$image" -C /app/data -czf - . > "$backup/runtime-data.tgz"
tar -tzf "$backup/runtime-data.tgz" > /dev/null
sudo -n docker run --rm --network none --user 0 --entrypoint /bin/sh --tmpfs /app/data:rw,nosuid,nodev,size=256m --mount "type=bind,source=$backup,target=/backup" --mount "type=bind,source=$repo/deployment/snapshot-databases.py,target=/snapshot.py,readonly" "$image" -ec 'tar -xzf /backup/runtime-data.tgz -C /app/data; /opt/deeptutor-venv/bin/python /snapshot.py'
if [ "$volume" != "$new_volume" ]; then
  sudo -n docker volume create --label com.docker.compose.project=deeptutor \
    --label com.docker.compose.volume=deeptutor-data "$new_volume"
  sudo -n docker run --rm -i --network none --user 0 --entrypoint tar \
    --mount "type=volume,source=$new_volume,target=/app/data" "$image" \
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
