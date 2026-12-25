#!/usr/bin/env bash
# Runs inside the container. Installs or updates SteamCMD and the Black Mesa
# dedicated server (Steam app 346680, anonymous login) under /data.
# Safe to re-run: SteamCMD only fetches what changed.
set -euo pipefail
. /opt/bmcoop/lib.sh

STEAMCMD_URL=https://steamcdn-a.akamaihd.net/client/installer/steamcmd_linux.tar.gz
APP_ID=346680

mkdir -p /data/steamcmd /data/home "$SERVER_ROOT"
cd /data/steamcmd
if [ ! -x steamcmd.sh ]; then
  log "fetching SteamCMD"
  curl -fsSL --retry 3 --proto '=https' --tlsv1.2 "$STEAMCMD_URL" | tar xz
fi

before=$(installed_build)
# "validate" re-checks every file and puts back any that differ, which also
# undoes the map sync. It is for the first install and for repairs only.
validate=''
if [ "$before" = none ] || [ "${STEAMCMD_VALIDATE:-0}" = 1 ]; then validate=validate; fi

ok=0
# SteamCMD can exit non-zero on the run in which it updates itself, so retry.
for attempt in 1 2 3; do
  # shellcheck disable=SC2086
  if ./steamcmd.sh +force_install_dir "$SERVER_ROOT" +login anonymous +app_update "$APP_ID" $validate +quit; then
    ok=1
    break
  fi
  log "SteamCMD attempt $attempt failed"
  sleep 5
done
[ "$ok" = 1 ] || die "SteamCMD could not install app $APP_ID"

# srcds looks for the Steam client library here to log on to Steam.
mkdir -p "$HOME/.steam/sdk32"
ln -sfn /data/steamcmd/linux32/steamclient.so "$HOME/.steam/sdk32/steamclient.so"

after=$(installed_build)
if [ "$before" = "$after" ]; then
  log "dedicated server is at build $after (unchanged)"
else
  log "dedicated server build: $before -> $after"
fi
