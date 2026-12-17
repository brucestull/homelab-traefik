#!/bin/sh
# Create (or replace) the Traefik dashboard login.
# Writes only the password's hash to dynamic/users.yml (gitignored) and prints the
# password once. Traefik picks the file up by itself; no restart needed.
set -eu
cd "$(dirname "$0")"
umask 077

user=admin
password=$(openssl rand -hex 16)
hash=$(printf '%s\n' "$password" | openssl passwd -apr1 -stdin)

# Write next to the target, then rename, so Traefik never reads half a file.
cat > dynamic/.users.tmp <<EOF
http:
  middlewares:
    dashboard-auth:
      basicAuth:
        realm: "Traefik dashboard"
        users:
          - '$user:$hash'
EOF
mv dynamic/.users.tmp dynamic/users.yml

echo "Dashboard login (shown only once, save it in your password manager):"
echo "  user:     $user"
echo "  password: $password"
