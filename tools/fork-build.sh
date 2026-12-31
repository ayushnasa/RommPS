#!/usr/bin/env bash
# Builds the PS5 payload of this fork (github.com/ayushnasa/RommPS), in the
# same Docker SDK image as tools/ps5-build.sh, with two differences that keep
# the official releases from replacing it:
#   - its update check and release notes read this fork's releases, not
#     s0liton/RommPS's (src/update.c, src/notes.c: RELEASES_URL). The fork
#     publishes none, so nothing is ever offered or installed by itself.
#   - its version is a pre-release of the next upstream patch, "1.5.2-an.1":
#     newer than the official 1.5.1, so autostart_repair (src/autostart.c)
#     never copies an official 1.5.1 over it, and older than an official 1.5.2,
#     which the user would have to install by hand.
#   tools/fork-build.sh [VERSION]     -> build/ps5/romm-sync.elf
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VERSION="${1:-${FORK_VERSION:-1.5.2-an.1}}"
REPO="${FORK_REPO:-ayushnasa/RommPS}"
URL="https://api.github.com/repos/${REPO}/releases/latest"
[[ "$VERSION" == *-* ]] || { echo "fork builds are pre-releases (1.5.2-an.1), not $VERSION" >&2; exit 2; }

"$ROOT/tools/ps5-build.sh" VERSION="$VERSION" "EXTRA_CFLAGS=-DRELEASES_URL='\"$URL\"'"

ELF="$ROOT/build/ps5/romm-sync.elf"
grep -aq "ROMM_SYNC_VERSION=$VERSION\$" "$ELF" || { echo "$ELF isn't $VERSION" >&2; exit 1; }
grep -aqF "$URL" "$ELF" || { echo "$ELF doesn't check $URL for updates" >&2; exit 1; }
if grep -aqF "repos/s0liton/RommPS/releases" "$ELF"; then echo "$ELF still checks s0liton/RommPS's releases" >&2; exit 1; fi
echo "$ELF: $VERSION, updates from $REPO"
