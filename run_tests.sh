#!/usr/bin/env bash
set -euo pipefail

IMAGE=${IMAGE:-bitcoinfuzz:descriptor_parse}
RUN_MODE=${RUN_MODE:-docker}
BITCOINFUZZ_BIN=${BITCOINFUZZ_BIN:-./bitcoinfuzz}
DOCKER_BIN=${DOCKER_BIN:-docker}
FAILED_CASES=0

find_windows_docker_bin() {
  local docker_candidate
  for docker_candidate in \
    "/c/Program Files/Docker/Docker/resources/bin/docker.exe" \
    "/mnt/c/Program Files/Docker/Docker/resources/bin/docker.exe"; do
    if [ -x "$docker_candidate" ]; then
      printf '%s' "$docker_candidate"
      return 0
    fi
  done
  return 1
}

docker_bin_is_windows() {
  case "$DOCKER_BIN" in
    *docker.exe)
      return 0
      ;;
    *)
      return 1
      ;;
  esac
}

DOCKER_CMD_PREFIX=()
if [ "$DOCKER_BIN" = "docker" ]; then
  if command -v docker.exe >/dev/null 2>&1; then
    DOCKER_BIN=docker.exe
  else
    win_docker_bin="$(find_windows_docker_bin || true)"
    if [ -n "$win_docker_bin" ]; then
      DOCKER_BIN="$win_docker_bin"
    fi
  fi
fi

if command -v cygpath >/dev/null 2>&1; then
  # Prevent MSYS path rewriting for docker arguments when running from Git Bash.
  DOCKER_CMD_PREFIX=(env MSYS2_ARG_CONV_EXCL='*')
fi

docker_bin_exists() {
  if [[ "$DOCKER_BIN" == */* ]]; then
    [ -x "$DOCKER_BIN" ]
  else
    command -v "$DOCKER_BIN" >/dev/null 2>&1
  fi
}

to_docker_host_path() {
  local host_path="$1"

  if ! docker_bin_is_windows; then
    printf '%s' "$host_path"
    return 0
  fi

  if command -v cygpath >/dev/null 2>&1; then
    cygpath -m "$host_path"
    return 0
  fi

  if command -v wslpath >/dev/null 2>&1; then
    wslpath -m "$host_path"
    return 0
  fi

  printf '%s' "$host_path"
}

run_docker() {
  if [ "${#DOCKER_CMD_PREFIX[@]}" -gt 0 ]; then
    "${DOCKER_CMD_PREFIX[@]}" "$DOCKER_BIN" "$@"
  else
    "$DOCKER_BIN" "$@"
  fi
}

if [ -z "${WORK_ROOT:-}" ]; then
  if [ "$RUN_MODE" = "docker" ]; then
    WORK_ROOT="$PWD/temp_issue_288/descriptor_cases"
  else
    WORK_ROOT=/tmp/descriptor_cases
  fi
fi

mkdir -p "$WORK_ROOT"

case "$RUN_MODE" in
  docker)
    if ! docker_bin_exists; then
      echo "RUN_MODE=docker selected but '$DOCKER_BIN' is not installed"
      exit 1
    fi
    if ! run_docker info >/dev/null 2>&1; then
      echo "RUN_MODE=docker selected but docker daemon is not reachable"
      exit 1
    fi
    if ! run_docker image inspect "$IMAGE" >/dev/null 2>&1 && [ "$DOCKER_BIN" = "docker" ]; then
      win_docker_bin="$(find_windows_docker_bin || true)"
      if [ -n "$win_docker_bin" ]; then
        DOCKER_BIN="$win_docker_bin"
      fi
    fi
    if ! run_docker image inspect "$IMAGE" >/dev/null 2>&1; then
      echo "RUN_MODE=docker selected but image '$IMAGE' is missing"
      echo "Build it first: docker build -t $IMAGE --build-arg FUZZ=descriptor_parse --build-arg \"CXXFLAGS=-DBITCOIN_CORE -DNBITCOIN\" ."
      exit 1
    fi
    if ! run_docker run --rm --entrypoint /bin/sh "$IMAGE" -c 'test -x /app/bitcoinfuzz' >/dev/null 2>&1; then
      echo "RUN_MODE=docker selected but '$IMAGE' failed runtime preflight (/app/bitcoinfuzz not executable)"
      exit 1
    fi
    ;;
  local)
    if [ ! -x "$BITCOINFUZZ_BIN" ]; then
      echo "RUN_MODE=local selected but binary is not executable: $BITCOINFUZZ_BIN"
      exit 1
    fi
    ;;
  *)
    echo "Invalid RUN_MODE '$RUN_MODE' (expected: docker or local)"
    exit 1
    ;;
esac

run_case() {
  local name="$1"
  local value="$2"
  local dir="$WORK_ROOT/$name"

  mkdir -p "$dir"
  dir=$(cd "$dir" && pwd)
  printf '%s' "$value" > "$dir/one"

  local out
  local exit_code
  set +e
  if [ "$RUN_MODE" = "docker" ]; then
    local docker_host_dir
    docker_host_dir=$(to_docker_host_path "$dir")
    out=$(run_docker run --rm \
      --entrypoint /app/bitcoinfuzz \
      -e MODULES=BITCOIN_CORE,NBITCOIN \
      -e LIBFUZZ_DETECT_LEAKS=0 \
      -e ASAN_OPTIONS=detect_leaks=0 \
      -v "$docker_host_dir:/work" \
      "$IMAGE" \
      -runs=1 -detect_leaks=0 /work/one 2>&1)
  else
    out=$(MODULES=BITCOIN_CORE,NBITCOIN \
      LIBFUZZ_DETECT_LEAKS=0 \
      ASAN_OPTIONS=detect_leaks=0 \
      FUZZ=descriptor_parse \
      "$BITCOINFUZZ_BIN" \
      -runs=1 -detect_leaks=0 "$dir/one" 2>&1)
  fi
  exit_code=$?
  set -e

  local mismatch
  mismatch=$(printf '%s\n' "$out" | grep -E 'Descriptor parse failed|Assertion' -c || true)

  printf 'CASE=%s EXIT=%s MISMATCH_LINES=%s\n' "$name" "$exit_code" "$mismatch"

  if [ "$exit_code" -ne 0 ] || [ "$mismatch" -ne 0 ]; then
    FAILED_CASES=$((FAILED_CASES + 1))
  fi
}

run_case raw_bc 'raw(bc)'
run_case raw_long 'raw(77227225555755575555755575)'
run_case wsh_raw 'wsh(raw(deadbeef))'
run_case sh_raw 'sh(raw(deadbeef))'
run_case raw_deadbeef 'raw(deadbeef)'
run_case raw_odd 'raw(abc)'
run_case raw_nonhex 'raw(zz)'
run_case raw_empty 'raw()'
run_case raw_checksum_inside 'raw(deadbeef#abcd)'
run_case sh_raw_checksum_inside 'sh(raw(deadbeef#abcd))'
run_case tr_raw_context 'tr(02c0ded5f5d9d6cd0f2df9f8b7f8f2a0fb36f10f2dd6f0b11a0d5fdac9b5f7f56a,raw(deadbeef))'

if [ "$FAILED_CASES" -ne 0 ]; then
  printf 'FAILED_CASES=%s\n' "$FAILED_CASES"
  if [ "$RUN_MODE" = "docker" ]; then
    echo "Hint: on Windows Git Bash, use DOCKER_BIN=docker.exe and a workspace-local WORK_ROOT path."
  fi
  exit 1
fi

echo 'All descriptor cases passed with zero mismatches.'
