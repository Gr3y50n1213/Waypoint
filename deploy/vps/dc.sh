#!/usr/bin/env bash
# docker compose for a node on a rented server: the main file plus the VPS file (own HTTPS), and
# the NCMEC login file when deploy/secrets/ncmec-password exists.
# Use it exactly like "docker compose", for example:  deploy/vps/dc.sh ps
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
files=(-f "$here/../docker-compose.yml" -f "$here/../docker-compose.vps.yml")
if [ -f "$here/../secrets/ncmec-password" ]; then
  files+=(-f "$here/../docker-compose.ncmec.yml")
fi
exec docker compose "${files[@]}" "$@"
