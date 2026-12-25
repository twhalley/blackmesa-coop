#!/usr/bin/env bash
# Runs inside the container as PID 1. Writes the server settings, starts srcds
# for one profile, and stays in front of it so that `podman stop` becomes a
# clean console `quit` (srcds itself has no handler for the stop signal).
#
# The console is driven through a named pipe (/data/run/console.in), not RCON.
# srcds always opens an RCON listener on TCP, but it is given an empty password
# (every login then fails) and the TCP port is never published by the container.
# srcds only reads console input from a terminal, hence the `script` relay,
# which gives it a pseudo-terminal fed from the pipe.
set -euo pipefail
. /opt/bmcoop/lib.sh

# --- network lock -------------------------------------------------------------
# Before anything else: load the rules that stop this container opening
# connections to private addresses (the router, the home network, this PC),
# then give up the one privilege that loading them needed and start again
# without it. From here on nothing in the container holds any capability, and
# no-new-privileges means nothing can get one back.
if [ "${1:-}" != --locked ]; then
  case "${LAN_ISOLATION:-on}" in
    on)
      nft -f /opt/bmcoop/lan-isolation.nft \
        || die "could not load the rules that keep the server away from your home network. If your system cannot do this, set LAN_ISOLATION=off in config.env (see README.md, 'What the server can reach')."
      ;;
    off)
      log "LAN isolation is OFF: this container can reach your router and the other devices on your network"
      ;;
    *) die "LAN_ISOLATION must be on or off" ;;
  esac
  exec setpriv --inh-caps=-all --ambient-caps=-all "$0" --locked "$@"
fi
shift
while read -r key value; do
  case "$key" in
    CapPrm:|CapEff:|CapAmb:) [ -z "${value//0/}" ] || die "still holding privileges after the network lock ($key $value)" ;;
  esac
done < /proc/self/status

PROFILE=${1:?usage: run-server.sh <bm|bshift>}
case "$PROFILE" in
  bm)     GAME_DIR=bms;    PROFILE_ARGS=() ;;
  # The Blue Shift client is not VAC-secured, so a secure server refuses it.
  bshift) GAME_DIR=bshift; PROFILE_ARGS=(-insecure) ;;
  *)      die "unknown profile '$PROFILE'" ;;
esac

: "${PORT:=27015}" "${MAX_PLAYERS:=8}" "${SERVER_NAME:=Black Mesa co-op}"
START_MAP=${START_MAP:?START_MAP is not set}
SERVER_PASSWORD=${SERVER_PASSWORD:-}

# These values end up inside a .cfg file, where a quote or semicolon would be
# read as the start of another console command.
[[ $SERVER_PASSWORD =~ ^[A-Za-z0-9._~+=-]{6,64}$ ]] \
  || die "SERVER_PASSWORD must be 6-64 characters from A-Z a-z 0-9 . _ ~ + = -   (refusing to start an open server)"
[[ $SERVER_NAME =~ ^[A-Za-z0-9\ ._:,\'()!+=-]{1,60}$ ]] \
  || die "SERVER_NAME may only contain letters, digits, spaces and . _ : , ' ( ) ! + = -"
[[ $START_MAP =~ ^[A-Za-z0-9_]{1,64}$ ]] || die "START_MAP '$START_MAP' is not a map name"
[[ $PORT =~ ^[0-9]{4,5}$ && $MAX_PLAYERS =~ ^[0-9]{1,2}$ ]] || die "PORT or MAX_PLAYERS is not a number"

game=$SERVER_ROOT/$GAME_DIR
[ -x "$SERVER_ROOT/srcds_linux" ] || die "the dedicated server is not installed (run: ./bmcoop install)"
[ -f "$game/addons/bmcoop-installed.env" ] || die "profile $PROFILE is not installed (run: ./bmcoop install $PROFILE)"

# --- settings -----------------------------------------------------------------
# Rewritten on every start so config.env stays the single place to edit.
umask 077
cat > "$game/cfg/bmcoop.cfg" <<EOF
// Written by bmcoop on every start. Edit config.env, not this file.
// For settings of your own, add lines to server.cfg below its "exec bmcoop.cfg".
hostname "$SERVER_NAME"
sv_password "$SERVER_PASSWORD"
rcon_password ""            // empty: every RCON login fails
sv_lan 0
sv_allowupload 0            // clients may not upload files to the server
sv_downloadurl ""

// Co-op rules, as SourceCoop expects them.
mp_teamplay 1
mp_friendlyfire 0
mp_forcerespawn 1
mp_fraglimit 0
mp_timelimit 0
mp_mapcycle_empty_timeout_seconds 0   // an empty server stays on its map
sv_alltalk 1
sv_cheats 0
EOF
umask 022

# server.cfg is executed on every map change; make sure ours is applied by it.
touch "$game/cfg/server.cfg"
grep -qxF 'exec bmcoop.cfg' "$game/cfg/server.cfg" || printf 'exec bmcoop.cfg\n' >> "$game/cfg/server.cfg"

# --- in-game admins (optional) --------------------------------------------------
# ADMINS from config.env becomes a managed block in SourceMod's admin list.
admins_file=$game/addons/sourcemod/configs/admins_simple.ini
if [ -f "$admins_file" ]; then
  kept=$(awk '/^\/\/ >>> bmcoop admins/ { skip = 1 } !skip { print } /^\/\/ <<< bmcoop admins/ { skip = 0 }' "$admins_file")
  {
    printf '%s\n' "$kept"
    echo '// >>> bmcoop admins (managed: edit ADMINS in config.env)'
    for id in ${ADMINS:-}; do
      [[ $id =~ ^(STEAM_[0-5]:[01]:[0-9]{1,10}|\[U:1:[0-9]{1,10}\])$ ]] || die "ADMINS entry '$id' is not a Steam ID"
      printf '"%s" "99:z"\n' "$id"
    done
    echo '// <<< bmcoop admins'
  } > "$admins_file.new"
  mv "$admins_file.new" "$admins_file"
fi

# --- resume after a crash -------------------------------------------------------
# The container keeps its hostname when podman restarts it after a crash, so a
# marker left by the previous boot means "carry on from the map last seen".
state=/data/state/$PROFILE.map
mkdir -p /data/run /data/state
boot=/data/run/boot.$(hostname)
if [ -e "$boot" ] && [ -s "$state" ]; then
  START_MAP=$(head -n1 "$state")
  [[ $START_MAP =~ ^[A-Za-z0-9_]{1,64}$ ]] || die "saved map in $state is not a map name"
  log "restarted after a crash: resuming on $START_MAP"
fi
rm -f /data/run/boot.*
: > "$boot"

# --- console pipe -------------------------------------------------------------
fifo=/data/run/console.in
rm -f "$fifo"
mkfifo -m 600 "$fifo"
exec 3<>"$fifo"   # held open read-write so the server never sees end-of-input

# --- launch -------------------------------------------------------------------
# srcds_linux is started directly rather than through srcds_run: podman owns
# restarts, and srcds_run would split arguments that contain spaces.
# SourceCoop adds two helper bots for its kill feed, so two slots are added on
# top of the number of people.
# -nomaster keeps the server out of Steam's public server list and makes it
# ignore server-browser queries, so a scan of the port finds nothing. It still
# logs in to Steam and still answers the join handshake: people join by address.
case "${PUBLIC_LISTING:-off}" in
  off) LISTING_ARGS=(-nomaster) ;;
  on)  LISTING_ARGS=(); log "PUBLIC_LISTING is on: the server is advertised in Steam's server list" ;;
  *)   die "PUBLIC_LISTING must be on or off" ;;
esac
cd "$SERVER_ROOT"
export LD_LIBRARY_PATH="$SERVER_ROOT:$SERVER_ROOT/bin${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
args=(./srcds_linux -game "$GAME_DIR" -console -ip 0.0.0.0 -port "$PORT" -strictportbind -nohltv "${LISTING_ARGS[@]}"
      -maxplayers "$((MAX_PLAYERS + 2))" "${PROFILE_ARGS[@]}" +mp_teamplay 1 +exec bmcoop.cfg +map "$START_MAP")
printf -v cmdline '%q ' "${args[@]}"
log "profile $PROFILE: ${cmdline}"

stopping=0
on_stop() {
  stopping=1
  log "stop requested, asking the server to quit"
  echo quit >&3 || true
}
trap on_stop TERM INT

# Keep a note of the map being played, so the next start (or a restart after a
# crash) picks the campaign up where it was left. SourceMod writes a line to
# its log at every map change; the map the server boots on is not logged, but
# that one is known here.
smlogs=$game/addons/sourcemod/logs
last_map_change() {
  local file line
  while IFS= read -r file; do
    line=$(grep -a -- '-------- Mapchange to ' "$file" | tail -n 1) || true
    if [ -n "$line" ]; then printf '%s\n' "$line"; return 0; fi
  done < <(ls -1t "$smlogs"/L*.log 2>/dev/null | head -n 3)
}
printf '%s\n' "$START_MAP" > "$state"
seen=$(last_map_change)

script -qefc "$cmdline" /dev/null <&3 &
child=$!

(
  while sleep 10; do
    line=$(last_map_change)
    [ "$line" != "$seen" ] || continue
    seen=$line
    map=${line##*Mapchange to }
    map=${map%% *}
    [[ $map =~ ^[A-Za-z0-9_]{1,64}$ ]] || continue
    printf '%s\n' "$map" > "$state"
  done
) 3<&- &
watcher=$!

rc=0
while :; do
  wait "$child" && rc=0 || rc=$?
  kill -0 "$child" 2>/dev/null || break        # really gone
  if [ "$stopping" = 1 ]; then                 # wait was only interrupted by the signal
    for _ in $(seq 1 25); do
      kill -0 "$child" 2>/dev/null || break
      sleep 1
    done
    kill -TERM "$child" 2>/dev/null || true
  fi
done

kill "$watcher" 2>/dev/null || true
rm -f "$fifo"
# A requested stop is a success whatever srcds returned on its way out;
# anything else is a crash and keeps its exit status for the restart policy.
[ "$stopping" = 1 ] && exit 0
exit "$rc"
