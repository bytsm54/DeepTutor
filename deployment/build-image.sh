#!/usr/bin/env bash
set -euo pipefail
umask 077

if [ "$#" -ne 1 ]; then
  printf 'Usage: %s BUILD_HOST_OUTPUT_DIRECTORY\n' "$0" >&2
  exit 2
fi
output=$(cd "$1" && pwd)
repo=$(git -C "$(dirname "$0")/.." rev-parse --show-toplevel)
cd "$repo"
source "$repo/deployment/image-source.sh"

# Build only committed source and keep all build data on the build machine.
revision=$(git rev-parse HEAD)
check_base_source "$revision"
base_key=$(git ls-tree "$revision" -- "${base_files[@]}" | git hash-object --stdin)
base="deeptutor-build:base-$version-${base_key:0:12}"
image="deeptutor-local:git-${revision:0:12}"
archive="$output/deeptutor-$revision.tar"
metadata="$archive.json"
platform=linux/amd64

stage=$(mktemp -d)
partial=""
partial_metadata=""
cleanup() { rm -rf "$stage"; rm -f "${partial:-}" "${partial_metadata:-}"; }
trap cleanup EXIT
if ! docker image inspect "$base" >/dev/null 2>&1; then
  mkdir "$stage/base"
  git archive "$revision" "${base_files[@]}" | tar -xf - -C "$stage/base"
  docker build --platform "$platform" -f "$stage/base/deployment/Dockerfile.base" -t "$base" "$stage/base"
fi
test "$(docker image inspect --format '{{.Os}}/{{.Architecture}}' "$base")" = "$platform"
mkdir "$stage/web"
git archive --prefix=src/ "$revision" web deeptutor/__version__.py | tar -xf - -C "$stage/web"
git show "$revision:deployment/Dockerfile.web" > "$stage/web/Dockerfile.web"
docker build --platform "$platform" --build-arg "BASE=$base" --label "org.opencontainers.image.revision=$revision" \
  -f "$stage/web/Dockerfile.web" -t "$image" "$stage/web"
test "$(docker image inspect --format '{{.Os}}/{{.Architecture}}' "$image")" = "$platform"
test "$(docker image inspect --format '{{index .Config.Labels "org.opencontainers.image.revision"}}' "$image")" = "$revision"

partial=$(mktemp "$archive.XXXXXX")
partial_metadata=$(mktemp "$metadata.XXXXXX")
docker image save "$image" > "$partial"
python3 -m venv "$stage/venv"
"$stage/venv/bin/python" "$repo/deployment/image-archive-size.py" "$partial" "$image" > "$partial_metadata"
mv -f "$partial" "$archive"
mv -f "$partial_metadata" "$metadata"
printf 'Built %s. Archive: %s\n' "$image" "$archive"
printf 'Disk-usage metadata: %s\n' "$metadata"
