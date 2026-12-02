#!/usr/bin/env bash
set -euo pipefail

CERT_NAME="MikoPet Local Dev"
BUNDLE_ID="com.poco.miko-pet"
ACTION="help"
ASSUME_YES="false"
CLEANUP_TMP_DIR=""

cleanup() {
    if [[ -n "${CLEANUP_TMP_DIR:-}" && -d "${CLEANUP_TMP_DIR}" ]]; then
        rm -rf "${CLEANUP_TMP_DIR}"
    fi
}

trap cleanup EXIT

usage() {
    cat <<EOF
Usage: Scripts/setup_local_signing.sh [--help | --check | --create [--yes]]

Opt-in helper to set up a persistent local self-signed Code Signing certificate
("${CERT_NAME}") for ${BUNDLE_ID}. Using a stable local identity lets macOS
privacy permissions (Accessibility / Input Monitoring in future milestones)
survive rebuilds instead of resetting after each ad-hoc build.

This script NEVER modifies your Keychain unless you explicitly pass --create
and confirm the prompt (or also pass --yes).

Options:
  --help, -h   Show this help message and manual Keychain Access instructions.
  --check      Check whether "${CERT_NAME}" is already available for codesign
               (read-only; does not modify Keychain).
  --create     Generate a self-signed Code Signing certificate and import it
               into your login Keychain (requires confirmation).
  --yes        Skip the interactive confirmation prompt when used with --create.

Manual GUI alternative (recommended if you prefer Keychain Access):
  1. Open "Keychain Access" -> menu "Keychain Access" -> "Certificate Assistant"
     -> "Create a Certificate..."
  2. Name:             ${CERT_NAME}
  3. Identity Type:    Self Signed Root
  4. Certificate Type: Code Signing
  5. After creation, double-click "${CERT_NAME}" in the "login" keychain ->
     "Trust" -> set "Code Signing" to "Always Trust".
  6. Run Scripts/build_app.sh; it auto-detects "${CERT_NAME}" automatically.
EOF
}

check_identity() {
    if security find-identity -v -p codesigning 2>/dev/null | grep -Fq "\"${CERT_NAME}\""; then
        echo "Found valid code signing identity: \"${CERT_NAME}\""
        security find-identity -v -p codesigning | grep -F "\"${CERT_NAME}\""
        return 0
    else
        echo "No valid code signing identity named \"${CERT_NAME}\" was found."
        return 1
    fi
}

pem_stream_has_exact_cn() {
    local expected_cn="$1"
    local pem_block=""
    local in_cert="false"
    local line=""

    while IFS= read -r line || [[ -n "${line}" ]]; do
        if [[ "${line}" == "-----BEGIN CERTIFICATE-----" ]]; then
            pem_block="${line}"$'\n'
            in_cert="true"
            continue
        fi
        if [[ "${in_cert}" == "true" ]]; then
            pem_block+="${line}"$'\n'
            if [[ "${line}" == "-----END CERTIFICATE-----" ]]; then
                in_cert="false"
                local subject_output=""
                subject_output="$(openssl x509 -noout -subject -nameopt sep_multiline,utf8,sname <<< "${pem_block}" 2>/dev/null || true)"
                local subject_line=""
                while IFS= read -r subject_line; do
                    local trimmed="${subject_line#"${subject_line%%[![:space:]]*}"}"
                    if [[ "${trimmed}" == "CN=${expected_cn}" ]]; then
                        return 0
                    fi
                done <<< "${subject_output}"
                pem_block=""
            fi
        fi
    done

    return 1
}

has_existing_cert_or_identity() {
    local keychain="$1"
    local pem_stream=""
    pem_stream="$(security find-certificate -a -c "${CERT_NAME}" -p "${keychain}" 2>/dev/null || true)"
    if [[ -n "${pem_stream}" ]] && pem_stream_has_exact_cn "${CERT_NAME}" <<< "${pem_stream}"; then
        return 0
    fi
    if security find-identity -p codesigning "${keychain}" 2>/dev/null | grep -Fq "\"${CERT_NAME}\""; then
        return 0
    fi
    return 1
}

create_identity() {
    if check_identity >/dev/null 2>&1; then
        echo "Identity \"${CERT_NAME}\" already exists in Keychain; no changes made."
        check_identity
        return 0
    fi

    local login_keychain
    login_keychain="$(security default-keychain -d user | sed -E 's/^[[:space:]]*"?//; s/"?[[:space:]]*$//')"

    if has_existing_cert_or_identity "${login_keychain}"; then
        cat >&2 <<EOF
Error: an untrusted or incomplete certificate/identity named "${CERT_NAME}" already exists in:
  ${login_keychain}
Refusing to create a duplicate entry. To recover, either:
  1. Open "Keychain Access" -> select "login" keychain -> double-click "${CERT_NAME}"
     -> "Trust" -> set "Code Signing" to "Always Trust", OR
  2. Delete the existing "${CERT_NAME}" certificate (and its private key) in Keychain Access,
     then re-run 'Scripts/setup_local_signing.sh --create'.
EOF
        return 1
    fi

    cat <<EOF
This will perform the following Keychain changes:
  - Generate an RSA 2048-bit self-signed Code Signing certificate:
      Common Name: ${CERT_NAME}
      Validity:    3650 days
      Target App:  ${BUNDLE_ID}
  - Import the identity into your user login Keychain:
      ${login_keychain}
  - Mark the certificate as trusted for Code Signing in your user trust settings
    (macOS will prompt for your login password or Touch ID).
EOF

    if [[ "${ASSUME_YES}" != "true" ]]; then
        if [[ ! -t 0 ]]; then
            echo "Error: non-interactive shell requires '--create --yes' to modify Keychain." >&2
            exit 1
        fi
        printf "Type 'yes' to continue: "
        local reply=""
        read -r reply
        if [[ "${reply}" != "yes" ]]; then
            echo "Aborted; Keychain was not modified."
            exit 0
        fi
    fi

    CLEANUP_TMP_DIR="$(mktemp -d)"
    local tmp_dir="${CLEANUP_TMP_DIR}"

    local cfg_path="${tmp_dir}/cert.cnf"
    local key_path="${tmp_dir}/key.pem"
    local crt_path="${tmp_dir}/cert.pem"
    local p12_path="${tmp_dir}/identity.p12"
    local p12_pass
    p12_pass="$(openssl rand -hex 16)"

    cat > "${cfg_path}" <<EOF
[ req ]
default_bits       = 2048
distinguished_name = req_dn
x509_extensions    = v3_codesign
prompt             = no

[ req_dn ]
CN = ${CERT_NAME}

[ v3_codesign ]
basicConstraints = critical, CA:FALSE
keyUsage         = critical, digitalSignature
extendedKeyUsage = codeSigning
subjectKeyIdentifier = hash
EOF

    openssl req -x509 -newkey rsa:2048 -nodes \
        -keyout "${key_path}" \
        -out "${crt_path}" \
        -days 3650 \
        -config "${cfg_path}" >/dev/null 2>&1

    if openssl version 2>/dev/null | grep -q '^OpenSSL 3'; then
        openssl pkcs12 -export -legacy \
            -inkey "${key_path}" \
            -in "${crt_path}" \
            -name "${CERT_NAME}" \
            -out "${p12_path}" \
            -passout "pass:${p12_pass}"
    else
        openssl pkcs12 -export \
            -inkey "${key_path}" \
            -in "${crt_path}" \
            -name "${CERT_NAME}" \
            -out "${p12_path}" \
            -passout "pass:${p12_pass}"
    fi

    security import "${p12_path}" \
        -k "${login_keychain}" \
        -P "${p12_pass}" \
        -T /usr/bin/codesign \
        -T /usr/bin/security

    if ! security add-trusted-cert \
        -r trustRoot \
        -p codeSign \
        -k "${login_keychain}" \
        "${crt_path}"; then
        cat >&2 <<EOF
Error: failed to trust "${CERT_NAME}" for Code Signing (the certificate was already imported into ${login_keychain}).
To recover, either open "Keychain Access" -> "login" -> double-click "${CERT_NAME}" -> "Trust" -> set "Code Signing" to "Always Trust",
or delete the incomplete "${CERT_NAME}" entry before re-running this script.
EOF
        return 1
    fi

    echo ""
    if ! check_identity; then
        cat >&2 <<EOF
Error: "${CERT_NAME}" was imported into ${login_keychain}, but is not yet recognized as a valid code signing identity.
To finish setup, open "Keychain Access" -> "login" -> double-click "${CERT_NAME}" -> "Trust" -> set "Code Signing" to "Always Trust"
(or delete the incomplete entry before retrying).
EOF
        return 1
    fi
    echo "Created and trusted \"${CERT_NAME}\"."
}

if [[ $# -eq 0 ]]; then
    usage
    exit 0
fi

while [[ $# -gt 0 ]]; do
    case "$1" in
        -h|--help)
            ACTION="help"
            shift
            ;;
        --check)
            ACTION="check"
            shift
            ;;
        --create)
            ACTION="create"
            shift
            ;;
        --yes)
            ASSUME_YES="true"
            shift
            ;;
        *)
            echo "Error: unknown argument '$1'" >&2
            usage >&2
            exit 1
            ;;
    esac
done

case "${ACTION}" in
    help)
        usage
        ;;
    check)
        check_identity
        ;;
    create)
        create_identity
        ;;
esac
