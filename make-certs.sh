#!/bin/sh
# HTTPS for the .pit names on this host, signed by our own private CA.
#
#   ./make-certs.sh
#
# Run it only on the host that holds the CA (HORROR-POPS). Other hosts get their
# certificate from that CA with ./host-cert.sh.
#
# ./make-certs.sh --new-ca creates the CA in ca/ (kept here, never in git, never
# mounted into Traefik). Needed once: every device would have to install and trust
# a new one. Every run: issues a fresh server certificate for the names in
# cert-names.txt into certs/, which Traefik picks up by itself.
#
# The CA can only sign .pit names and 192.168.1.x addresses (name constraints),
# so even if its key leaked it could not be used for any real website.
# Install ca/homelab-pit-ca.crt once on each device that opens these pages.
set -eu
cd "$(dirname "$0")"
umask 077
mkdir -p ca certs

CA_KEY=ca/homelab-pit-ca.key
CA_CRT=ca/homelab-pit-ca.crt

if [ ! -f "$CA_KEY" ] && [ "${1:-}" != "--new-ca" ]; then
  echo "STOPPED: there is no CA in $PWD/ca, and your devices would not trust a new one." >&2
  echo "Restore ca/ from a backup, or use ./host-cert.sh if the CA is on another host." >&2
  echo "Only for a brand-new CA: ./make-certs.sh --new-ca" >&2
  exit 1
fi
if [ ! -f "$CA_KEY" ]; then
  echo "Creating the private CA (one time)..."
  openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes \
    -keyout "$CA_KEY" -out "$CA_CRT" -days 3650 -sha256 \
    -subj "/O=Homelab/CN=Homelab .pit CA" \
    -addext "basicConstraints=critical,CA:TRUE,pathlen:0" \
    -addext "keyUsage=critical,keyCertSign,cRLSign" \
    -addext "subjectKeyIdentifier=hash" \
    -addext "nameConstraints=critical,permitted;DNS:pit,permitted;IP:192.168.1.0/255.255.255.0"
  chmod 644 "$CA_CRT"
fi

names=$(grep -v '^[[:space:]]*#' cert-names.txt | tr -d ' \r' | grep . || true)
[ -n "$names" ] || { echo "cert-names.txt has no names" >&2; exit 1; }
for name in $names; do
  case "$name" in
    *.pit) ;;
    *) echo "Not a .pit name: $name" >&2; exit 1 ;;
  esac
done
san=$(printf 'DNS:%s,' $names)
san=${san%,}
first=$(echo "$names" | head -n 1)

echo "Issuing the server certificate for: $(echo $names)"
openssl req -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes \
  -keyout certs/.server.key.tmp -out certs/.server.csr -subj "/CN=$first"
# 397 days: the longest that Apple devices accept.
openssl x509 -req -in certs/.server.csr -CA "$CA_CRT" -CAkey "$CA_KEY" \
  -CAserial ca/serial.txt -CAcreateserial -days 397 -sha256 -out certs/.server.crt.tmp \
  -extfile /dev/stdin <<EOF
basicConstraints=critical,CA:FALSE
keyUsage=critical,digitalSignature
extendedKeyUsage=serverAuth
subjectAltName=$san
authorityKeyIdentifier=keyid
subjectKeyIdentifier=hash
EOF
rm -f certs/.server.csr
# Full chain (server + CA), so every client can build the path.
cat certs/.server.crt.tmp "$CA_CRT" > certs/.server.chain.tmp
rm -f certs/.server.crt.tmp
# Traefik's container runs as root and reads these through a read-only mount.
chmod 644 certs/.server.chain.tmp
mv certs/.server.key.tmp certs/server.key
mv certs/.server.chain.tmp certs/server.crt

# Point Traefik at the files. The serial number in the comment changes on every
# run, so Traefik sees a new file and reloads the certificate without a restart.
serial=$(openssl x509 -in certs/server.crt -noout -serial | cut -d= -f2)
cat > dynamic/.certs.tmp <<EOF
# Written by ./make-certs.sh (not in git). Certificate serial $serial
tls:
  certificates:
    - certFile: /etc/traefik/certs/server.crt
      keyFile: /etc/traefik/certs/server.key
  stores:
    default:
      defaultCertificate:
        certFile: /etc/traefik/certs/server.crt
        keyFile: /etc/traefik/certs/server.key
EOF
chmod 644 dynamic/.certs.tmp
mv dynamic/.certs.tmp dynamic/certs.yml

# A readable copy of the CA certificate (public, not secret) for copying to devices.
mkdir -p public
chmod 755 public
cp "$CA_CRT" public/homelab-pit-ca.crt
chmod 644 public/homelab-pit-ca.crt

echo
openssl x509 -in certs/server.crt -noout -subject -enddate
echo "CA certificate to install on your devices: $PWD/public/homelab-pit-ca.crt"
openssl x509 -in "$CA_CRT" -noout -fingerprint -sha256
