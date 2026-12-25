# shellcheck shell=bash
# Shared helpers for the scripts that run inside the container. Sourced, not run.

log() { printf '[bmcoop] %s\n' "$*" >&2; }
die() { printf '[bmcoop] ERROR: %s\n' "$*" >&2; exit 1; }

SERVER_ROOT=/data/server
CACHE_DIR=/data/cache

# fetch_verified <url> <sha256> <dest-file>
# Downloads once into the cache and refuses the file unless its SHA-256 matches
# the pinned value. A cached file that no longer matches is fetched again.
fetch_verified() {
  local url=$1 want=$2 dest=$3 got
  [ -n "$want" ] || die "no pinned SHA-256 for $url"
  mkdir -p "$(dirname "$dest")"
  if [ -f "$dest" ]; then
    got=$(sha256sum "$dest" | cut -d' ' -f1)
    [ "$got" = "$want" ] && return 0
    log "cached $(basename "$dest") does not match its pin, fetching again"
    rm -f "$dest"
  fi
  log "fetching $url"
  curl -fsSL --retry 3 --proto '=https' --tlsv1.2 -o "$dest.part" "$url" || die "download failed: $url"
  got=$(sha256sum "$dest.part" | cut -d' ' -f1)
  if [ "$got" != "$want" ]; then
    rm -f "$dest.part"
    die "checksum mismatch for $url: expected $want, got $got"
  fi
  mv "$dest.part" "$dest"
}

# installed_build: the Steam build id of the dedicated server on disk, or "none".
installed_build() {
  local manifest=$SERVER_ROOT/steamapps/appmanifest_346680.acf
  [ -f "$manifest" ] || { echo none; return; }
  awk -F'"' '$2 == "buildid" { print $4; exit }' "$manifest"
}
