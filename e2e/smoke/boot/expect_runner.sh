#!/usr/bin/env bash

# Runs a qemu_system_test's runner directly and checks how it ends: its exit
# code, the message it prints, and the serial.log it writes. With
# STOP_AFTER_SERIAL set, sends SIGTERM once that text is on the console and
# checks that QEMU is gone.
#
# EXPECTED_ACCEL checks the accelerator QEMU ended up with. "tcg" means QEMU
# never tried KVM. "kvm_or_tcg" means KVM when /dev/kvm is usable and the
# guest's GUEST_ARCH is the host's, and a fallback to TCG otherwise.

set -euo pipefail

runner="${RUNFILES_DIR}/_main/${RUNNER}"
outputs="${TEST_TMPDIR}/outputs"
stderr="${TEST_TMPDIR}/stderr"
serial="${outputs}/serial.log"

fail() {
  echo "FAIL: $*" >&2
  echo "--- runner stderr" >&2
  cat "${stderr}" >&2 || true
  exit 1
}

rc=0
if [[ -n "${STOP_AFTER_SERIAL:-}" ]]; then
  TEST_UNDECLARED_OUTPUTS_DIR="${outputs}" "${runner}" 2>"${stderr}" &
  runner_pid=$!
  for _ in $(seq 300); do
    grep -q "${STOP_AFTER_SERIAL}" "${serial}" 2>/dev/null && break
    sleep 0.1
  done
  grep -q "${STOP_AFTER_SERIAL}" "${serial}" || fail "'${STOP_AFTER_SERIAL}' never reached serial.log"
  qemu_pids="$(pgrep -P "${runner_pid}" -f qemu-system || true)"
  [[ -n "${qemu_pids}" ]] || fail "no QEMU process under the runner"
  kill -TERM "${runner_pid}"
  wait "${runner_pid}" || rc=$?
  for pid in ${qemu_pids}; do
    if kill -0 "${pid}" 2>/dev/null; then
      fail "QEMU ${pid} is still running after SIGTERM"
    fi
  done
else
  TEST_UNDECLARED_OUTPUTS_DIR="${outputs}" "${runner}" 2>"${stderr}" || rc=$?
fi

[[ "${rc}" == "${EXPECTED_RC}" ]] || fail "runner exited ${rc}, expected ${EXPECTED_RC}"
if [[ -n "${EXPECTED_STDERR:-}" ]]; then
  grep -qF "${EXPECTED_STDERR}" "${stderr}" || fail "stderr lacks '${EXPECTED_STDERR}'"
fi
case "${EXPECTED_ACCEL:-}" in
  "") ;;
  tcg)
    if grep -qi kvm "${stderr}"; then fail "QEMU tried KVM, expected TCG only"; fi
    ;;
  kvm_or_tcg)
    if [[ "$(uname -m)" == "${GUEST_ARCH}" && -r /dev/kvm && -w /dev/kvm ]]; then
      if grep -qF "falling back to tcg" "${stderr}"; then fail "QEMU fell back to TCG with a usable /dev/kvm"; fi
      echo "accelerator: kvm"
    else
      grep -qF "falling back to tcg" "${stderr}" || fail "QEMU did not fall back to TCG without usable KVM"
      echo "accelerator: tcg (fallback)"
    fi
    ;;
  *) fail "unknown EXPECTED_ACCEL ${EXPECTED_ACCEL}" ;;
esac
if [[ -n "${EXPECTED_SERIAL:-}" ]]; then
  grep -qF "${EXPECTED_SERIAL}" "${serial}" || fail "serial.log lacks '${EXPECTED_SERIAL}'"
fi
