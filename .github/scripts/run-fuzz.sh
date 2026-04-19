#!/usr/bin/env bash
set -euo pipefail

if [ "$#" -ne 5 ]; then
  echo "Usage: $0 <corpus-dir> <target> <cxxflags> <asan-options> <cxx>"
  exit 2
fi

CORPUS_DIR="$1"
TARGET="$2"
CXXFLAGS="$3"
ASAN_OPTIONS="${4:-}"
CXX="${5}"

if [ -d "./corpora/${CORPUS_DIR}" ]; then
  echo "Using corpora for ${TARGET}"
  export CXXFLAGS="${CXXFLAGS}"
  export CXX="${CXX}"
  [[ -n "${ASAN_OPTIONS}" ]] && export ASAN_OPTIONS="${ASAN_OPTIONS}"
  make
  FUZZ="${TARGET}" ./bitcoinfuzz -runs=1 "./corpora/${CORPUS_DIR}"
else
  echo "Corpus ./corpora/${CORPUS_DIR} does not exist. Failing."
  exit 1
fi
