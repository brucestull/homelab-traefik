#!/bin/sh
# HTTPS certificate for a host that does not hold the CA. The host makes its own
# private key, and the CA host (HORROR-POPS) signs the request, so neither private
# key ever leaves its machine. Run it as one line from a machine that can reach both
# (also to renew, or to add a name: always give all the names):
#
#   ssh NEW-HOST "sudo -u traefik /srv/traefik/host-cert.sh request toolkit.pit" \
#     | ssh CA-HOST "sudo -u traefik /srv/traefik/host-cert.sh sign" \
#     | ssh NEW-HOST "sudo -u traefik /srv/traefik/host-cert.sh install"
#
#   request NAME...  new private key in certs/, prints the request
#   sign             request in, certificate chain out (on the CA host)
#   install          certificate chain in, checked, then used by Traefik
set -eu
cd "$(dirname "$0")"
umask 077
mkdir -p certs

fail() { echo "STOPPED: $*" >&2; exit 1; }

check_names() {
  [ $# -gt 0 ] || fail "no names given"
  for name in "$@"; do
    case "$name" in
      *[!a-z0-9.-]* | .* | -* | *..*) fail "not a valid name: $name" ;;
      *?.pit) ;;
      *) fail "not a .pit name: $name" ;;
    esac
  done
}

case "${1:-}" in
  request)
    shift
    check_names "$@"
    san=$(printf 'DNS:%s,' "$@")
    openssl req -new -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -sha256 \
      -keyout certs/.request.key -subj "/CN=$1" -addext "subjectAltName=${san%,}"
    ;;

  sign)
    [ -f ca/homelab-pit-ca.key ] || fail "the CA is not on this host"
    work=$(mktemp -d)
    trap 'rm -rf "$work"' EXIT
    cat > "$work/request"
    openssl req -in "$work/request" -noout -verify >/dev/null 2>&1 || fail "that is not a certificate request"
    # Only the names are taken from the request. Everything else is decided here.
    names=$(openssl req -in "$work/request" -noout -text \
      | sed -n '/Subject Alternative Name/{n;p;}' | tr ',' '\n' | sed 's/^ *DNS://; s/ *$//')
    # shellcheck disable=SC2086
    check_names $names
    # shellcheck disable=SC2086
    san=$(printf 'DNS:%s,' $names)
    cat > "$work/ext" <<EXT
basicConstraints=critical,CA:FALSE
keyUsage=critical,digitalSignature
extendedKeyUsage=serverAuth
subjectAltName=${san%,}
authorityKeyIdentifier=keyid
subjectKeyIdentifier=hash
EXT
    # 397 days: the longest that Apple devices accept.
    openssl x509 -req -in "$work/request" -CA ca/homelab-pit-ca.crt -CAkey ca/homelab-pit-ca.key \
      -CAserial ca/serial.txt -CAcreateserial -days 397 -sha256 \
      -extfile "$work/ext" -out "$work/server.crt" 2>/dev/null || fail "signing failed"
    echo "Signed for: $(echo $names)" >&2
    cat "$work/server.crt" ca/homelab-pit-ca.crt
    ;;

  install)
    cat > certs/.request.crt
    [ -f certs/.request.key ] || fail "no request is waiting on this host"
    openssl x509 -in certs/.request.crt -noout 2>/dev/null || fail "no certificate arrived, the old one stays"
    [ "$(openssl x509 -in certs/.request.crt -noout -pubkey)" = "$(openssl pkey -in certs/.request.key -pubout)" ] \
      || fail "the certificate does not belong to this host's key, the old one stays"
    chmod 644 certs/.request.crt
    mv certs/.request.key certs/server.key
    mv certs/.request.crt certs/server.crt
    # The serial number changes every time, so Traefik sees a new file and reloads
    # the certificate without a restart.
    serial=$(openssl x509 -in certs/server.crt -noout -serial | cut -d= -f2)
    cat > dynamic/.certs.tmp <<YML
# Written by ./host-cert.sh (not in git). Certificate serial $serial
tls:
  certificates:
    - certFile: /etc/traefik/certs/server.crt
      keyFile: /etc/traefik/certs/server.key
  stores:
    default:
      defaultCertificate:
        certFile: /etc/traefik/certs/server.crt
        keyFile: /etc/traefik/certs/server.key
YML
    chmod 644 dynamic/.certs.tmp
    mv dynamic/.certs.tmp dynamic/certs.yml
    openssl x509 -in certs/server.crt -noout -subject -enddate -ext subjectAltName
    echo "CERTIFICATE INSTALLED"
    ;;

  *)
    fail "use: host-cert.sh request NAME... | sign | install"
    ;;
esac
