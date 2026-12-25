#!/usr/bin/env bash
# Runs inside the container. Installs the pinned Metamod:Source, SourceMod and
# SourceCoop into one game folder of the server (bms or bshift).
#
# Re-runnable and deterministic: the add-on trees are removed and extracted
# afresh each time, so nothing from an older version lingers. Saved equipment
# and SourceMod's logs are carried over.
set -euo pipefail
. /opt/bmcoop/lib.sh

GAME_DIR=${1:?usage: install-addons.sh <bms|bshift>}
case "$GAME_DIR" in bms|bshift) ;; *) die "unknown game folder '$GAME_DIR'" ;; esac
game=$SERVER_ROOT/$GAME_DIR
[ -f "$game/gameinfo.txt" ] || die "$game is not a game folder (no gameinfo.txt)"

mm=$CACHE_DIR/$(basename "$METAMOD_URL")
sm=$CACHE_DIR/$(basename "$SOURCEMOD_URL")
sc=$CACHE_DIR/$(basename "$SOURCECOOP_URL")
fetch_verified "$METAMOD_URL" "$METAMOD_SHA256" "$mm"
fetch_verified "$SOURCEMOD_URL" "$SOURCEMOD_SHA256" "$sm"
fetch_verified "$SOURCECOOP_URL" "$SOURCECOOP_SHA256" "$sc"

log "$GAME_DIR: installing Metamod:Source $METAMOD_VERSION, SourceMod $SOURCEMOD_VERSION, SourceCoop $SOURCECOOP_VERSION"

# Carry saved equipment and logs across the reinstall.
keep=$(mktemp -d /tmp/keep.XXXXXX)
smdir=$game/addons/sourcemod
[ -d "$smdir/data/srccoop/savedata" ] && cp -a "$smdir/data/srccoop/savedata" "$keep/savedata"
[ -d "$smdir/logs" ] && cp -a "$smdir/logs" "$keep/logs"

rm -rf "$game/addons/metamod" "$game/addons/metamod.vdf" "$game/addons/metamod_x64.vdf" "$smdir" \
       "$game/addons/bmcoop-installed.env" "$game/cfg/sourcemod"
mkdir -p "$game/addons"
tar -xzf "$mm" -C "$game" --no-same-owner
tar -xzf "$sm" -C "$game" --no-same-owner
unzip -q -o "$sc" -d "$game"

mkdir -p "$smdir/data/srccoop/savedata"
[ -d "$keep/savedata" ] && cp -a "$keep/savedata/." "$smdir/data/srccoop/savedata/"
[ -d "$keep/logs" ] && cp -a "$keep/logs/." "$smdir/logs/"
rm -rf "$keep"

[ -f "$game/addons/metamod.vdf" ] || die "Metamod:Source did not unpack as expected (no addons/metamod.vdf)"
[ -f "$smdir/plugins/srccoop.smx" ] || die "SourceCoop did not unpack as expected (no plugins/srccoop.smx)"

# SourceMod would otherwise fetch gamedata updates over plain HTTP and change
# a pinned install behind our back (and undo the Blue Shift gamedata patch).
core=$smdir/configs/core.cfg
sed -i -E 's/^([[:space:]]*"DisableAutoUpdate"[[:space:]]+)"no"/\1"yes"/' "$core"
grep -qE '^[[:space:]]*"DisableAutoUpdate"[[:space:]]+"yes"' "$core" || die "could not switch off SourceMod's auto-update in core.cfg"

# --- Black Mesa campaign only ---------------------------------------------------
xen_fix=not-applicable
if [ "$GAME_DIR" = bms ]; then
  # SourceCoop 1.7-beta1 refers to checkpoint entities that the Nov 2026 maps
  # no longer contain in four Xen map configs, which breaks those maps
  # (issues #378, #381). The patch is upstream pull request #382, reviewed:
  # it only changes entity ids and comments out two checkpoints. It is applied
  # only to exactly the files it was written for, so a later SourceCoop
  # release that ships its own fix is left alone.
  edt=$smdir/data/srccoop
  if (cd "$edt" && sha256sum --quiet -c /opt/bmcoop/pins/sourcecoop-xen-fix.before.sha256 >/dev/null 2>&1); then
    patch -s -p3 -d "$edt" --no-backup-if-mismatch < /opt/bmcoop/patches/sourcecoop-pr382-xen-checkpoints.patch \
      || die "the Xen checkpoint fix did not apply"
    (cd "$edt" && sha256sum --quiet -c /opt/bmcoop/pins/sourcecoop-xen-fix.after.sha256) \
      || die "the Xen checkpoint fix produced unexpected files"
    xen_fix=applied
    log "bms: applied the Xen checkpoint fix (SourceCoop PR #382) to four map configs"
  else
    xen_fix=skipped-files-differ
    log "bms: Xen map configs are not the known-broken versions, leaving them as shipped"
  fi

  # Chapter openers. This replaces the stock list of deathmatch maps, which
  # the server would otherwise move to when the campaign ends.
  cat > "$game/cfg/mapcycle.txt" <<'EOF'
bm_c0a0a
bm_c1a0a
bm_c1a1a
bm_c1a2a
bm_c1a3a
bm_c1a4a
bm_c2a1a
bm_c2a2a
bm_c2a3a
bm_c2a4a
bm_c2a4e
bm_c2a5a
bm_c3a1a
bm_c3a2a
bm_c4a1a
bm_c4a2a
bm_c4a3a
EOF
fi

cat > "$game/addons/bmcoop-installed.env" <<EOF
# Written by bmcoop's installer.
metamod=$METAMOD_VERSION
sourcemod=$SOURCEMOD_VERSION
sourcecoop=$SOURCECOOP_VERSION
xen_fix=$xen_fix
EOF
log "$GAME_DIR: add-ons installed"
