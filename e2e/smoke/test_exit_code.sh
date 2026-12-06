#!/usr/bin/env bash

set -euo pipefail

# Runs a qemu_test directly and checks that a failing guest exit code reaches
# the caller unchanged, so bazel test would report it as a failure.

resolve_runfile() {
  local path="$1"

  if [[ -n "${RUNFILES_DIR:-}" && -e "${RUNFILES_DIR}/${path}" ]]; then
    printf '%s\n' "${RUNFILES_DIR}/${path}"
    return
  fi

  if [[ -n "${RUNFILES_MANIFEST_FILE:-}" ]]; then
    local resolved
    resolved="$(awk -v path="${path}" '$1 == path {print substr($0, length($1) + 2); exit}' "${RUNFILES_MANIFEST_FILE}")"
    if [[ -n "${resolved}" ]]; then
      printf '%s\n' "${resolved}"
      return
    fi
  fi

  if [[ -e "${path}" ]]; then
    printf '%s\n' "${path}"
    return
  fi

  echo "Unable to resolve runfile: ${path}" >&2
  return 1
}

status=0
"$(resolve_runfile "${BINARY}")" || status=$?

if [[ "${status}" != "${EXPECTED_EXIT_CODE}" ]]; then
  echo "Expected exit code ${EXPECTED_EXIT_CODE}, got ${status}" >&2
  exit 1
fi
