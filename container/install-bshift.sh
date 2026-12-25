#!/usr/bin/env bash
# Runs inside the container, with the Blue Shift mod's "bshift" folder (from
# the Steam workshop) mounted read-only at /mnt/bshift.
#
# Builds the server's own copy of the mod and puts co-op on top of it:
#   1. copy the mod into <server>/bshift (the workshop copy is never touched)
#   2. Metamod:Source, SourceMod and SourceCoop, the same pinned builds as bms
#   3. the Blue Shift co-op layer at its pinned commit: map configs, plus three
#      helper plugins compiled here from their source
#   4. fixes for what changed after the layer was written (see below)
set -euo pipefail
. /opt/bmcoop/lib.sh

src=/mnt/bshift
dst=$SERVER_ROOT/bshift
[ -f "$src/gameinfo.txt" ] || die "the mounted folder is not the Blue Shift mod (no gameinfo.txt)"
[ -x "$SERVER_ROOT/srcds_linux" ] || die "install the Black Mesa server first"

# --- 1. the mod -----------------------------------------------------------------
log "bshift: copying the mod into the server (about 16 GB the first time, only changes after that)"
mkdir -p "$dst"
rsync -a --delete \
  --exclude=/addons/ --exclude=/logs/ --exclude=/downloadlists/ \
  --exclude=/cfg/server.cfg --exclude=/cfg/bmcoop.cfg --exclude=/cfg/sourcemod/ \
  --exclude=/materials/sourcecoop/ --exclude=/models/props_xen/ --exclude=/cfg/mapcycle.txt \
  "$src"/ "$dst"/

# The mod's autoexec.cfg unbinds a key, which makes a dedicated server crash
# at start-up (it has no keyboard). Only the server's copy is changed.
if [ -f "$dst/cfg/autoexec.cfg" ]; then
  sed -i -E '/^[[:space:]]*unbind(all)?([[:space:]]|$)/Id' "$dst/cfg/autoexec.cfg"
fi

# --- 2. Metamod:Source, SourceMod, SourceCoop -----------------------------------
/opt/bmcoop/install-addons.sh bshift

# --- 3. the co-op layer ---------------------------------------------------------
layer=$CACHE_DIR/bshift-layer-$BSHIFT_LAYER_COMMIT.tar.gz
if [ ! -s "$layer" ]; then
  log "fetching the Blue Shift co-op layer at commit ${BSHIFT_LAYER_COMMIT:0:7}"
  mkdir -p "$CACHE_DIR"
  curl -fsSL --retry 3 --proto '=https' --tlsv1.2 -o "$layer.part" "$BSHIFT_LAYER_URL" || die "download failed: $BSHIFT_LAYER_URL"
  mv "$layer.part" "$layer"
fi
work=$(mktemp -d /tmp/layer.XXXXXX)
trap 'rm -rf "$work"' EXIT
tar -xzf "$layer" -C "$work" --strip-components=1 --no-same-owner
# Every file we take is checked against the reviewed manifest. The prebuilt
# .smx plugins in the archive are not in the manifest and are never copied.
if ! (cd "$work" && sha256sum --quiet -c /opt/bmcoop/pins/bshift-layer.sha256); then
  rm -f "$layer"
  die "the Blue Shift co-op layer does not match its pinned checksums"
fi
while read -r _ path; do
  case "$path" in
    addons/*) install -D -m 644 "$work/$path" "$dst/$path" ;;
  esac
done < /opt/bmcoop/pins/bshift-layer.sha256

# Compile the three helper plugins with the compiler that ships in SourceMod.
scripting=$dst/addons/sourcemod/scripting
for plugin in gameui_coop respawn_on_teammate teammate_markers; do
  if ! (cd "$scripting" && ./spcomp64 "$plugin.sp" -i include -o "../plugins/$plugin.smx") > "$work/spcomp.log" 2>&1; then
    cat "$work/spcomp.log" >&2
    die "could not compile $plugin.sp"
  fi
  [ -s "$dst/addons/sourcemod/plugins/$plugin.smx" ] || die "compiling $plugin.sp produced nothing"
done
log "bshift: compiled gameui_coop, respawn_on_teammate and teammate_markers from source"

# --- 4. fixes ---------------------------------------------------------------------
# (a) The mod was rebuilt on 16 Nov 2026, after the layer was written. Five
# checkpoints in two map configs point at entities that no longer exist, and
# SourceCoop stops reading a map's checkpoints at the first missing one.
edt=$dst/addons/sourcemod/data/srccoop
patch -s -p1 -d "$edt" --no-backup-if-mismatch < /opt/bmcoop/patches/bshift-stale-checkpoints.patch \
  || die "the stale-checkpoint fix did not apply"
(cd "$edt" && sha256sum --quiet -c /opt/bmcoop/pins/bshift-stale-checkpoints.after.sha256) \
  || die "the stale-checkpoint fix produced unexpected files"

# (b) SourceMod chooses game data by folder name, so under "-game bshift" none
# of the Black Mesa entries would load and the server would crash at start-up.
# The layer's script (checksum-pinned, read in full) makes every "bms" entry
# apply to "bshift" as well. Blue Shift runs Black Mesa's own server binary,
# so the entries are correct for it.
patched=$(python3 -I "$work/tools/setup/gamedata_patch.py" "$dst/addons/sourcemod/gamedata")
printf '%s\n' "$patched" >&2
n=$(printf '%s\n' "$patched" | grep -c '^ *patched ' || true)
[ "$n" = 5 ] || die "the gamedata patch changed $n files, expected 5 (has SourceMod or SourceCoop changed its gamedata layout?)"

cat >> "$dst/addons/bmcoop-installed.env" <<EOF
bshift_layer=${BSHIFT_LAYER_COMMIT:0:12}
mod_maps_sha256=$(sha256sum "$dst/bshift_maps_dir.vpk" | cut -c1-16)
EOF

cat > "$dst/cfg/mapcycle.txt" <<'EOF'
bs_c0m0a
bs_c1m0a
bs_c2m0a
bs_c3m0a
bs_c3m1a
bs_c3m2a
bs_c4m0a
bs_c4m1a
bs_c4m2a
bs_c4m3a
EOF
log "bshift: ready"
