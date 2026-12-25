# Runtime for the Black Mesa co-op server: Debian 12 with the few 32-bit
# libraries srcds_linux needs, plus the tools the install scripts use.
# Nothing from Steam is baked in. SteamCMD, the game files and all server
# state live in the bind-mounted /data folder; the scripts are mounted
# read-only from ./container.
#
# Debian 12 on purpose: srcds looks for libtinfo.so.5, which Debian 13 dropped.
# The base image is pinned by digest. To refresh it:
#   podman pull docker.io/library/debian:12-slim
#   podman image inspect docker.io/library/debian:12-slim --format '{{.Digest}}'
FROM docker.io/library/debian:12-slim@sha256:63a496b5d3b99214b39f5ed70eb71a61e590a77979c79cbee4faf991f8c0783e

# lib32gcc-s1, lib32stdc++6: SteamCMD, srcds and the SourceMod extensions.
# lib32z1: SourceMod's database extensions. libtinfo5:i386: console line editing.
# nftables: the rules that keep the running server away from the home network.
RUN dpkg --add-architecture i386 \
 && apt-get update \
 && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
      ca-certificates curl unzip patch rsync python3 nftables \
      lib32gcc-s1 lib32stdc++6 lib32z1 libtinfo5:i386 \
 && rm -rf /var/lib/apt/lists/*

ENV HOME=/data/home LANG=C.UTF-8
WORKDIR /data
