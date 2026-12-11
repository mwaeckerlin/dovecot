#!/usr/bin/env bash
# PROXY protocol: with PROXY_PROTOCOL=yes every client port gets a second
# port, the port + 10000, that takes the client address from a PROXY
# header v1 or v2 sent from PROXY_TRUSTED_NETWORKS. The client ports stay
# as they are, without PROXY_PROTOCOL no PROXY port is open, and a value
# start.sh cannot pass on safely refuses the start.
#
# The containers run on the default bridge network and the test connects to
# the address of the container, so a port nobody listens on refuses the
# connection instead of the accept and close of a published port. The test
# reaches the container from the gateway of the bridge, which lies in the
# default trusted networks. A self-signed certificate copied in before the
# start lets dovecot open the TLS ports; nothing is mounted.
#
# Usage: tests/proxy-protocol.sh IMAGE

set -uo pipefail

IMAGE="${1:-mwaeckerlin/dovecot}"
CLIENT="$(dirname "$0")/proxy-client.py"
WORK="$(mktemp -d)"

PASS=0
FAIL=0
declare -a FAILED_NAMES
declare -a CONTAINERS

_pass() { PASS=$((PASS + 1)); echo "  PASS  $1"; }
_fail() { FAIL=$((FAIL + 1)); FAILED_NAMES+=("$1"); echo "  FAIL  $1: $2"; }

# Only a container that this invocation created is carried on, by its id: a
# docker command that creates a container prints its 64-hex id as the last
# line, anything else is a failure and removes nothing.
_created_id() {
    local last="${1##*$'\n'}"
    [[ "${last}" =~ ^[0-9a-f]{64}$ ]] && CID="${last}" || CID=""
    [[ -n "${CID}" ]]
}

# a container that cannot be removed fails the run: it would stay behind
_cleanup() {
    local status=$? output
    trap - EXIT
    if [[ ${#CONTAINERS[@]} -gt 0 ]] && ! output=$(docker rm -f "${CONTAINERS[@]}" 2>&1); then
        echo "FAIL  the containers ${CONTAINERS[*]} could not be removed: ${output}" >&2
        [[ ${status} -eq 0 ]] && status=1
    fi
    rm -rf "${WORK}"
    exit "${status}"
}
trap _cleanup EXIT

# one line of the text $1 matches the pattern $2
_has_line() {
    local line
    while IFS= read -r line; do
        [[ "${line}" =~ $2 ]] && return 0
    done <<< "$1"
    return 1
}

_client() {
    python3 "${CLIENT}" "${ADDRESS}" "$@" 2>&1
}

# Starts the image with the given docker arguments and the test certificate;
# sets CID and ADDRESS once the IMAP port greets, fails after 60 tries.
_start() {
    local name="$1" output
    shift
    ADDRESS=""
    if ! output=$(docker create --pull=never \
              --label "claude.machine-run=${PACTA_LOCK_HOLDER_MACHINE:-}" \
              -e DOMAIN=mail.example.com \
              -e DB_HOST=postfixadmin-db -e DB_NAME=postfixadmin \
              -e DB_USER=postfixadmin -e DB_PASSWORD=test-only \
              "$@" "${IMAGE}" 2>&1) || ! _created_id "${output}"; then
        _fail "${name}_started" "the container could not be created: ${output}"
        return 1
    fi
    CONTAINERS+=("${CID}")
    if ! output=$(docker cp "${WORK}/letsencrypt/." "${CID}:/etc/letsencrypt" 2>&1) \
            || ! output=$(docker start "${CID}" 2>&1); then
        _fail "${name}_started" "the container could not be started: ${output}"
        return 1
    fi
    ADDRESS=$(docker inspect --format '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' "${CID}")
    for _ in $(seq 1 60); do
        if _has_line "$(_client 143 none --until '^\* OK' --send $'a LOGOUT\r\n' --timeout 2)" '^\* OK'; then
            return 0
        fi
        sleep 1
    done
    _fail "${name}_started" "port 143 never greeted: $(docker logs --tail 30 "${CID}" 2>&1)"
    return 1
}

# The container log holds the text; dovecot writes the line of a session
# when the session ends, so the check repeats for up to ten seconds.
_logged() {
    for _ in $(seq 1 20); do
        [[ "$(docker logs "${CID}" 2>&1)" == *"$1"* ]] && return 0
        sleep 0.5
    done
    return 1
}

_expect_setting() {
    local name="$1" key="$2" want="$3" got
    got=$(docker exec "${CID}" /usr/bin/doveconf -h "${key}" 2>&1)
    if [[ "${got}" == "${want}" ]]; then
        _pass "${name}"
    else
        _fail "${name}" "${key} = '${got}', expected '${want}'"
    fi
}

# A port greets a client that sent no header.
_expect_greeting() {
    local name="$1" port="$2" until="$3" send="$4" answer
    shift 4
    answer=$(_client "${port}" none --until "${until}" --send "${send}" "$@")
    if _has_line "${answer}" "${until}"; then
        _pass "${name}"
    else
        _fail "${name}" "port ${port} answered: ${answer}"
    fi
}

# A PROXY port greets a client whose header carries the address $5, and the
# login process logs that address as the remote IP of the session.
_expect_proxied() {
    local name="$1" port="$2" header="$3" until="$4" client="$5" send="$6" answer
    shift 6
    answer=$(_client "${port}" "${header}" --client "${client}" --until "${until}" --send "${send}" "$@")
    if ! _has_line "${answer}" "${until}"; then
        _fail "${name}" "port ${port} with a ${header} header answered: ${answer}"
    elif _logged "rip=${client},"; then
        _pass "${name}"
    else
        _fail "${name}" "no session line with rip=${client}: $(docker logs --tail 20 "${CID}" 2>&1)"
    fi
}

# A client port greets a client that sent a header; whether dovecot took the
# address of the header is measured with _expect_not_logged once later
# sessions have been logged.
_expect_proxied_not() {
    local name="$1" port="$2" header="$3" until="$4" client="$5" send="$6" answer
    answer=$(_client "${port}" "${header}" --client "${client}" --until "${until}" --send "${send}")
    if _has_line "${answer}" "${until}"; then
        _pass "${name}"
    else
        _fail "${name}" "port ${port} with a ${header} header answered: ${answer}"
    fi
}

# The port accepts the connection and closes it without a line.
_expect_closed() {
    local name="$1" port="$2" answer
    shift 2
    answer=$(_client "${port}" "$@")
    if [[ "${answer}" == "CLOSED" ]]; then
        _pass "${name}"
    else
        _fail "${name}" "port ${port} answered: ${answer}"
    fi
}

_expect_refused() {
    local name="$1" port="$2" answer
    answer=$(_client "${port}" none --timeout 5)
    if [[ "${answer}" == "REFUSED" ]]; then
        _pass "${name}"
    else
        _fail "${name}" "port ${port} answered: ${answer}"
    fi
}

_expect_not_logged() {
    local name="$1" text="$2" log
    log=$(docker logs "${CID}" 2>&1)
    if [[ "${log}" == *"${text}"* ]]; then
        _fail "${name}" "the log holds ${text}"
    else
        _pass "${name}"
    fi
}

# start.sh refuses a value that would reach the configuration unchecked: the
# container ends with the reason before dovecot starts. A container that
# starts anyway is stopped after 60 seconds and removed with the others.
_expect_refuses_to_start() {
    local name="$1" reason="$2" output
    shift 2
    if ! output=$(docker create --pull=never --network none \
              --label "claude.machine-run=${PACTA_LOCK_HOLDER_MACHINE:-}" \
              -e DB_HOST=postfixadmin-db -e DB_NAME=postfixadmin \
              -e DB_USER=postfixadmin -e DB_PASSWORD=test-only \
              "$@" "${IMAGE}" 2>&1) || ! _created_id "${output}"; then
        _fail "${name}" "the container could not be created: ${output}"
        return
    fi
    CONTAINERS+=("${CID}")
    output=$(timeout 60 docker start --attach "${CID}" 2>&1)
    if [[ "${output}" == *"${reason}"* ]]; then
        _pass "${name}"
    else
        _fail "${name}" "started or gave another reason: ${output}"
    fi
}

echo "==> PROXY protocol: ${IMAGE}"

if ! docker image inspect "${IMAGE}" > /dev/null 2>&1; then
    _fail "image_exists" "image not built — run 'npm run build' first"
    echo "==> PROXY protocol results: ${PASS} passed, ${FAIL} failed"
    exit 1
fi

mkdir -p "${WORK}/letsencrypt/live/mail.example.com"
if ! output=$(openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj "/CN=mail.example.com" \
        -keyout "${WORK}/letsencrypt/live/mail.example.com/privkey.pem" \
        -out "${WORK}/letsencrypt/live/mail.example.com/fullchain.pem" 2>&1); then
    _fail "certificate" "${output}"
fi

IMAP_LOGOUT=$'a LOGOUT\r\n'
POP3_QUIT=$'QUIT\r\n'
SIEVE_LOGOUT=$'LOGOUT\r\n'

# Default: PROXY_PROTOCOL=no opens no PROXY port.
if _start default; then
    _expect_setting default_no_trusted_networks haproxy_trusted_networks ""
    _expect_greeting default_imap 143 '^\* OK' "${IMAP_LOGOUT}"
    for port in 10110 10143 10993 10995 14190; do
        _expect_refused "default_${port}_closed" "${port}"
    done
fi

# PROXY_PROTOCOL=yes with the default trusted networks.
if _start proxy -e PROXY_PROTOCOL=yes; then
    _expect_setting proxy_default_trusted_networks haproxy_trusted_networks \
        "10.0.0.0/8 172.16.0.0/12 192.168.0.0/16"

    # the client ports work as before, and a header sent there is no header
    _expect_greeting plain_imap 143 '^\* OK' "${IMAP_LOGOUT}"
    _expect_proxied_not plain_imap_with_header 143 v1 '^\* OK' 203.0.113.66 "${IMAP_LOGOUT}"
    _expect_greeting plain_imaps 993 '^\* OK' "${IMAP_LOGOUT}" --tls
    _expect_greeting plain_pop3 110 '^\+OK' "${POP3_QUIT}"
    _expect_greeting plain_pop3s 995 '^\+OK' "${POP3_QUIT}" --tls
    _expect_greeting plain_sieve 4190 '^OK' "${SIEVE_LOGOUT}"

    # a header v1 and v2 on every PROXY port
    _expect_proxied imap_v1  10143 v1 '^\* OK' 203.0.113.7  "${IMAP_LOGOUT}"
    _expect_proxied imap_v2  10143 v2 '^\* OK' 203.0.113.8  "${IMAP_LOGOUT}"
    _expect_proxied imaps_v1 10993 v1 '^\* OK' 203.0.113.9  "${IMAP_LOGOUT}" --tls
    _expect_proxied imaps_v2 10993 v2 '^\* OK' 203.0.113.10 "${IMAP_LOGOUT}" --tls
    _expect_proxied pop3_v1  10110 v1 '^\+OK'  203.0.113.11 "${POP3_QUIT}"
    _expect_proxied pop3_v2  10110 v2 '^\+OK'  203.0.113.12 "${POP3_QUIT}"
    _expect_proxied pop3s_v1 10995 v1 '^\+OK'  203.0.113.13 "${POP3_QUIT}" --tls
    _expect_proxied pop3s_v2 10995 v2 '^\+OK'  203.0.113.14 "${POP3_QUIT}" --tls
    _expect_proxied sieve_v1 14190 v1 '^OK'    203.0.113.15 "${SIEVE_LOGOUT}"
    _expect_proxied sieve_v2 14190 v2 '^OK'    203.0.113.16 "${SIEVE_LOGOUT}"

    # a connection without header is closed without a greeting
    for port in 10110 10143 10993 10995 14190; do
        _expect_closed "proxy_${port}_without_header" "${port}" none
    done

    _expect_not_logged plain_imap_header_not_taken "rip=203.0.113.66,"
fi

# A header from outside PROXY_TRUSTED_NETWORKS is refused.
if _start untrusted -e PROXY_PROTOCOL=yes -e PROXY_TRUSTED_NETWORKS="192.0.2.0/24, 2001:db8::/32"; then
    _expect_setting untrusted_trusted_networks haproxy_trusted_networks "192.0.2.0/24 2001:db8::/32"
    _expect_closed untrusted_v1 10143 v1 --client 203.0.113.77
    _expect_closed untrusted_v2 10143 v2 --client 203.0.113.78
    _expect_greeting untrusted_plain_imap 143 '^\* OK' "${IMAP_LOGOUT}"
    _expect_not_logged untrusted_v1_not_taken "rip=203.0.113.77,"
    _expect_not_logged untrusted_v2_not_taken "rip=203.0.113.78,"
fi

_expect_refuses_to_start reject_proxy_protocol_bad "invalid PROXY_PROTOCOL" \
    -e PROXY_PROTOCOL=on
_expect_refuses_to_start reject_proxy_networks_injection "invalid PROXY_TRUSTED_NETWORKS" \
    -e $'PROXY_TRUSTED_NETWORKS=10.0.0.0/8\nssl = no'
_expect_refuses_to_start reject_proxy_networks_name "invalid PROXY_TRUSTED_NETWORKS" \
    -e PROXY_TRUSTED_NETWORKS=haproxy.example.com

echo ""
echo "==> PROXY protocol results: ${PASS} passed, ${FAIL} failed"
if [[ ${FAIL} -gt 0 ]]; then
    echo "==> Failed checks: ${FAILED_NAMES[*]}"
    exit 1
fi
