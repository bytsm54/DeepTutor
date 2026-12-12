#!/usr/bin/env bash
# Sourced by deploy.sh. Limit the BuildKit RUN processes and their client
# together, leaving dockerd and the services on this host in their own groups.
build_unit=""
build_pid=""

check_build_memory() {
  LC_ALL=C awk -v phase="$1" '
    $1 == "MemAvailable:" { available = int($2 / 1024) }
    $1 == "SwapTotal:" { total = int($2 / 1024) }
    $1 == "SwapFree:" { free = int($2 / 1024) }
    $1 == "some" && $2 ~ /^avg10=/ { some = substr($2, 7) }
    $1 == "full" && $2 ~ /^avg10=/ { full = substr($2, 7) }
    END {
      if (available == "" || total == "" || free == "" || some == "" || full == "") {
        print "Missing host memory or PSI counters. Refusing to build." > "/dev/stderr"
        exit 1
      }
      min_ram = phase == "start" ? 2432 : 512
      min_swap = phase == "start" ? 512 : 256
      if (available < min_ram || (total && free < min_swap) || some + 0 >= 15 || full + 0 >= 10) {
        printf "Build memory guard (%s): %d MiB available, %d/%d MiB swap free, PSI avg10 some=%s%% full=%s%%.\n",
          phase, available, free, total, some, full > "/dev/stderr"
        exit 1
      }
    }
  ' /proc/meminfo /proc/pressure/memory
}

stop_build() {
  if [ -n "$build_unit" ]; then
    sudo -n systemctl stop "$build_unit" || true
    if [ -n "$build_pid" ]; then
      wait "$build_pid" 2>/dev/null || true
    fi
    build_unit=""
    build_pid=""
  fi
}

guarded_build() {
  local build_budget="$1" result=0 parent
  shift
  check_space "$build_budget" / "$home_dir" "${docker_paths[@]}" || return 1
  check_build_memory start || return 1
  # BuildKit includes the parent path in its cache key. The deploy lock
  # serializes builds, and a stale or externally owned unit must block reuse.
  if [ "$(systemctl show --value -p LoadState deeptutor-build.service)" != not-found ]; then
    echo "deeptutor-build.service already exists. Refusing to start a second build." >&2
    return 1
  fi
  build_unit=deeptutor-build.service
  parent="/system.slice/$build_unit"
  # The delegate subgroup leaves the parent empty for BuildKit to create
  # sibling cgroups. Check the kernel limits before submitting any build.
  sudo -n systemd-run --quiet --collect --wait --pipe --unit="$build_unit" \
    -p Delegate=yes -p DelegateSubgroup=client -p TimeoutStopSec=10s \
    -p MemoryHigh=1920M -p MemoryMax=2048M -p MemorySwapMax=384M \
    -p CPUWeight=20 -p IOWeight=20 \
    /bin/bash -ec '
      parent=$1
      shift
      group=/sys/fs/cgroup$parent
      if [[ $(<"$group/memory.max") != $((2048 * 1024 * 1024)) ||
            $(<"$group/memory.swap.max") != $((384 * 1024 * 1024)) ]]; then
        echo "Build cgroup limits unavailable. Refusing to build." >&2
        exit 1
      fi
      exec docker buildx build --builder default --cgroup-parent="$parent" --load "$@"
    ' build "$parent" "$@" < /dev/null &
  build_pid=$!
  while [ -d "/proc/$build_pid" ]; do
    if ! check_build_memory running ||
       ! check_space "$((512 * 1024 * 1024))" / "$home_dir" "${docker_paths[@]}"; then
      echo "Stopping $build_unit to protect the shared host." >&2
      stop_build
      return 1
    fi
    sleep 1
  done
  wait "$build_pid" || result=$?
  build_pid=""
  build_unit=""
  return "$result"
}
