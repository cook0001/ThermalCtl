#!/usr/bin/env bash
set -euo pipefail

TARGET_DIR="${1:-dist}"
if [[ ! -f "${TARGET_DIR}/SHA256SUMS.txt" ]]; then
  echo "SHA256SUMS.txt not found in ${TARGET_DIR}" >&2
  exit 1
fi

RAW_KEY="${GPG_PRIVATE_KEY:-}"
PASSPHRASE="${GPG_PASSPHRASE:-}"
TEMP_DIR=""

cleanup() {
  if [[ -n "${TEMP_DIR}" && -d "${TEMP_DIR}" ]]; then
    rm -rf "${TEMP_DIR}"
  fi
}
trap cleanup EXIT

PASS_ARGS=()
if [[ -n "${PASSPHRASE}" ]]; then
  TEMP_DIR="$(umask 077 && mktemp -d)"
  PASS_FILE="${TEMP_DIR}/pass.txt"
  printf '%s' "${PASSPHRASE}" > "${PASS_FILE}"
  chmod 0600 "${PASS_FILE}"
  PASS_ARGS=(--pinentry-mode loopback --passphrase-file "${PASS_FILE}")
fi

if [[ -n "${RAW_KEY}" ]]; then
  if [[ -z "${TEMP_DIR}" ]]; then
    TEMP_DIR="$(umask 077 && mktemp -d)"
  fi
  export GNUPGHOME="${TEMP_DIR}/gnupg"
  mkdir -m 0700 -p "${GNUPGHOME}"
  printf 'allow-loopback-pinentry\n' > "${GNUPGHOME}/gpg-agent.conf"
  printf 'batch\npinentry-mode loopback\n' > "${GNUPGHOME}/gpg.conf"

  KEY_FILE="${TEMP_DIR}/signing.key"
  if printf '%s' "${RAW_KEY}" | grep -q 'BEGIN PGP'; then
    printf '%s\n' "${RAW_KEY}" > "${KEY_FILE}"
  else
    printf '%s' "${RAW_KEY}" | base64 -d > "${KEY_FILE}"
  fi
  chmod 0600 "${KEY_FILE}"

  gpg --batch ${PASS_ARGS[@]+"${PASS_ARGS[@]}"} --import "${KEY_FILE}"
  rm -f "${KEY_FILE}"
fi

KEY_FPR="${GPG_KEY_FPR:-$(gpg --list-secret-keys --with-colons 2>/dev/null | awk -F: '$1 == "fpr" {print $10; exit}')}"
if [[ -z "${KEY_FPR}" ]]; then
  echo "No GPG secret signing key available." >&2
  exit 1
fi

gpg --batch --yes --armor --export "${KEY_FPR}" > "${TARGET_DIR}/KEYS.asc"
gpg --batch --yes --armor --digest-algo SHA256 --local-user "${KEY_FPR}" \
  ${PASS_ARGS[@]+"${PASS_ARGS[@]}"} --detach-sign --output "${TARGET_DIR}/SHA256SUMS.txt.asc" "${TARGET_DIR}/SHA256SUMS.txt"
gpg --batch --verify "${TARGET_DIR}/SHA256SUMS.txt.asc" "${TARGET_DIR}/SHA256SUMS.txt"
echo "Signed SHA256SUMS.txt with GPG key ${KEY_FPR}."
