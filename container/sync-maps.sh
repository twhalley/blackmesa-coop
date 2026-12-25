#!/usr/bin/env bash
# Runs inside the container, with the local game client's "bms" folder mounted
# read-only at /mnt/client-bms.
#
# Why: the dedicated-server download can lag behind the game. After the Nov
# 2026 update the client received patched maps that the server download never
# got, and a client is refused with "your map differs from the server's" when
# the two disagree. Everyone's game client carries the same map archives, so
# the server takes its maps from the client installed on this PC.
#
# Only archives that differ are copied, and only when client and server are
# the same game build, since maps from another build would not match the
# server's code.
set -euo pipefail
. /opt/bmcoop/lib.sh

client=/mnt/client-bms
server=$SERVER_ROOT/bms
[ -f "$client/steam.inf" ] || die "no game client found at the mounted folder"

if ! cmp -s "$client/bin/server_srv.so" "$server/bin/server_srv.so"; then
  log "maps NOT synced: the game client on this PC is a different build from the server."
  log "After a game update, see 'After a game update' in README.md."
  exit 3
fi

copied=0
for src in "$client"/bms_maps_*.vpk "$client"/bms_maps.vpk.sound.cache; do
  [ -f "$src" ] || continue
  name=$(basename "$src")
  if ! cmp -s "$src" "$server/$name"; then
    cp --preserve=timestamps "$src" "$server/$name.bmcoop-tmp"
    mv -f "$server/$name.bmcoop-tmp" "$server/$name"
    copied=$((copied + 1))
    log "map archive updated from the game client: $name"
  fi
done

if [ "$copied" = 0 ]; then
  log "server maps already match the game client"
else
  log "$copied map archive(s) synced from the game client"
fi
