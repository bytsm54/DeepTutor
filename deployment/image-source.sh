base_revision=a3bbcc70b34bd19d603fd1c702cc40c5936105a7
version=1.7.5
base_files=(
  deployment/Dockerfile.base
  deployment/patch-server.mjs
  deployment/patch-sol-picker.mjs
  deployment/patch-openai-defaults.mjs
  deployment/verify-openai-defaults.py
  deployment/deeptutor-chromium
)
build_files=("${base_files[@]}" deployment/Dockerfile.web)

check_base_source() {
  git merge-base --is-ancestor "$base_revision" "$1"
  if ! git diff --quiet "$base_revision" "$1" -- deeptutor deeptutor_cli deeptutor_web scripts requirements requirements.txt pyproject.toml build_metadata.py Dockerfile; then
    echo "Backend, dependencies, or runtime changed since v$version. Update the pinned base and deployment patches." >&2
    return 1
  fi
}
