#!/usr/bin/env bash
# Direct install of the console's own games (a PS5 package handed to the
# console's installer as RomM's web address), against tests/mock_romm.py,
# with the free space stood in for (ROMM_SYNC_FREE_BYTES, 100 GB):
#   - the space check says what a package needs the usual way (twice its
#     size) and directly (once), and whether there's room
#   - a direct install hands over RomM's address only when RomM serves the
#     file without a sign-in, and never a game too big for the drive, a game
#     already here, or one RomM keeps as a folder
#   - an empty file of the package's name is the game's record: Install
#     doesn't hand it over, its saves sync, and once the console's copy is
#     whole and left alone it's an installed game like any other
#   make host && tests/direct_install_e2e.sh
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
T="$(mktemp -d)"
MOCK_PORT=8901 WEB_PORT=8788
API="http://127.0.0.1:${WEB_PORT}" MOCK="http://127.0.0.1:${MOCK_PORT}"
trap 'kill $(jobs -p) 2>/dev/null || true; [[ -n "${KEEP_T:-}" ]] || rm -rf "$T"' EXIT

fail() { echo "FAIL: $*"; echo "--- daemon log"; tail -40 "$T/daemon.log"; exit 1; }
post() { curl -sf -X POST "$API$1" -d "${2:-{\}}"; }
try() { curl -s -X POST "$API$1" -d "$2"; }   # the answer, error or not
count() { curl -sf "$API/api/status" | python3 -c "import json,sys; s=json.load(sys.stdin)['sync']; print(s['sync_count'] if not s['running'] else -1)"; }
wait_sync() { for _ in $(seq 1 60); do [[ "$(count)" -ge "$1" ]] && return 0; sleep 0.5; done; fail "sync #$1 did not finish"; }
syncnow() { local n; n=$(count); post /api/sync >/dev/null; wait_sync $((n + 1)); }
admin() { curl -sf -X POST "$MOCK/_admin/$1" -d "$2" >/dev/null; }
dump() { curl -sf "$MOCK/_admin/dump" | python3 -c "import json,sys; d=json.load(sys.stdin); print(eval(sys.argv[1]))" "$1"; }
check() { curl -s "$API/api/install/check?rom_id=$1" | python3 -c "import json,sys; c=json.load(sys.stdin); print(c.get('error') or '%(size)d %(free)d %(need)d %(need_direct)d %(enough)s' % c)"; }
item() { curl -sf "$API/api/roms?platform_id=74&limit=$2" | python3 -c "
import json,sys; g=[i for i in json.load(sys.stdin)['items'] if i['id'] == $1][0]; print(g.get('installed'), g.get('package'), g.get('app_installed'))"; }
GB=1000000000

ME="$T/home/10000000"
mkdir -p "$T/data" "$T/homebrew" "$T/mnt" "$T/apps" "$ME/savedata_prospero"
python3 - "$ROOT/platform/ps5/emulators.json" "$T" "$WEB_PORT" <<'PY'
import json, sys
src, root, port = sys.argv[1:4]
e = [e for e in json.load(open(src))["emulators"] if e["id"] == "ps-games"][0]
p = e["profile"]
p.update(root=root, ps_users=root + "/home", image_mounts=root + "/mnt", manual_list=root + "/shadowmount/manual.lst")
json.dump([dict(e, detect=[root + "/home"])], open(root + "/catalog.json", "w"))
json.dump({"web_port": int(port), "sync_interval_min": 0, "exit_delay_sec": 1, "profiles_custom": True,
           "profiles": [dict(p, id="ps-games", name="PS4 and PS5 games", enabled=True)]}, open(root + "/data/config.json", "w"))
PY
python3 "$ROOT/tests/mock_romm.py" $MOCK_PORT 2>"$T/mock.log" &
for _ in $(seq 1 40); do curl -sf "$MOCK/api/heartbeat" >/dev/null && break; sleep 0.25; done
ROMM_SYNC_DATA="$T/data" ROMM_SYNC_HOMEBREW="$T/homebrew" ROMM_SYNC_APP_DIRS="$T/apps" ROMM_SYNC_FS_ROOTS="$T" \
  ROMM_SYNC_FREE_BYTES=$((100 * GB)) ROMM_SYNC_CATALOG="$T/catalog.json" "$ROOT/build/host/romm-sync" >"$T/daemon.log" 2>&1 &
for _ in $(seq 1 40); do curl -sf "$API/api/status" >/dev/null && break; sleep 0.25; done
sleep 2

admin platform '{"id":74,"slug":"ps5","name":"PlayStation 5"}'
admin rom "{\"id\":801,\"platform_id\":74,\"name\":\"Small Game\",\"fs_name\":\"Small Game PPSA60001.pkg\",\"size\":$((30 * GB))}"
admin rom "{\"id\":802,\"platform_id\":74,\"name\":\"Big Game\",\"fs_name\":\"Big Game PPSA60002.pkg\",\"size\":$((80 * GB))}"
admin rom "{\"id\":803,\"platform_id\":74,\"name\":\"Huge Game\",\"fs_name\":\"Huge Game PPSA60003.pkg\",\"size\":$((150 * GB))}"
admin rom "$(python3 -c "import json; print(json.dumps({'id':804,'platform_id':74,'name':'Folder Game','fs_name':'Folder Game [PPSA60004]','files':[
  {'id':8041,'file_name':'UP0001-PPSA60004_00-GAME000000000000-A0100-V0100.pkg','sub':'','content':'game'},
  {'id':8042,'file_name':'UP0001-PPSA60004_00-GAME000000000000-A0101-V0105.pkg','sub':'','content':'patch'}]}))")"
post /api/pair/start "{\"server_url\":\"$MOCK\"}" >/dev/null
for _ in $(seq 1 20); do [[ "$(curl -sf "$API/api/status" | python3 -c "import json,sys; print(json.load(sys.stdin)['paired'])")" == True ]] && break; sleep 0.5; done
post /api/setup/finish '{"conflict_policy":"ask"}' >/dev/null
wait_sync 1

echo "1. the space check: twice the size the usual way, once directly, and whether there's room"
[[ "$(check 801)" == "$((30 * GB)) $((100 * GB)) $((60 * GB)) $((30 * GB)) True" ]] || fail "a game with room for both: $(check 801)"
[[ "$(check 802)" == "$((80 * GB)) $((100 * GB)) $((160 * GB)) $((80 * GB)) False" ]] || fail "a game with room only directly: $(check 802)"
[[ "$(check 804)" == *"one .pkg file"* ]] || fail "a folder of packages doesn't install directly: $(check 804)"
[[ "$(item 802 61)" == "False True None" ]] || fail "a package game not here yet: $(item 802 61)"

echo "2. only when RomM hands out the file without a sign-in"
r=$(try /api/install/direct '{"rom_id":802}')
[[ "$r" == *"wants a sign-in"* && ! -s "$T/data/installs" && ! -e "$T/games/PS5/Big Game PPSA60002.pkg" ]] \
  || fail "a RomM that wants a sign-in for downloads can't serve the console's installer: $r"

echo "3. never too big for the drive, never a folder of packages"
admin open_downloads '{"on":true}'
r=$(try /api/install/direct '{"rom_id":803}')
[[ "$r" == *"needs 150.0 GB, and 100.0 GB is free"* ]] || fail "a game bigger than the free space: $r"
r=$(try /api/install/direct '{"rom_id":804}')
[[ "$r" == *"one .pkg file"* ]] || fail "a folder of packages: $r"
[[ ! -s "$T/data/installs" ]] || fail "nothing may reach the installer: $(cat "$T/data/installs")"

echo "4. RomM's address goes to the installer; an empty file of its name is the game's record"
post /api/install/direct '{"rom_id":802}' >/dev/null || fail "the direct install was turned down: $(try /api/install/direct '{"rom_id":802}')"
[[ "$(cat "$T/data/installs")" == "$MOCK/api/roms/802/content/Big%20Game%20PPSA60002.pkg" ]] || fail "the installer must get RomM's address: $(cat "$T/data/installs")"
[[ -f "$T/games/PS5/Big Game PPSA60002.pkg" && ! -s "$T/games/PS5/Big Game PPSA60002.pkg" ]] || fail "no empty record file: $(ls -la "$T/games/PS5" 2>&1)"
[[ "$(dump 'd["open_fetches"]')" -ge 1 ]] || fail "RomM wasn't asked whether it hands the file out"
[[ "$(item 802 62)" == "True True False" ]] || fail "a game being installed directly is here, its app not yet: $(item 802 62)"
r=$(try /api/install '{"rom_id":802}')
[[ "$r" == *"installing it from RomM"* && "$(wc -l < "$T/data/installs")" == 1 ]] || fail "Install must not hand over the empty record: $r"
r=$(try /api/install/direct '{"rom_id":802}')
[[ "$r" == *"already"* && "$(wc -l < "$T/data/installs")" == 1 ]] || fail "a second direct install of the same game: $r"
grep -q "handed to the console's installer from RomM (direct install, 80.0 GB)" "$T/daemon.log" || fail "no word in the log"

echo "5. its saves sync like any of the console's games"
mkdir -p "$ME/savedata_prospero/PPSA60002"; printf 'big-1' > "$ME/savedata_prospero/PPSA60002/sdimg_sce_sdmemory"
syncnow
[[ "$(dump '[s["file_name"].split(" [")[0] for s in d["saves"] if s["rom_id"] == 802]')" == "['PPSA60002.zip']" ]] || fail "its save didn't go up: $(dump 'd["saves"]')"

echo "6. once the console's copy is whole and left alone, it's an installed game like any other"
mkdir -p "$T/apps/PPSA60002"; truncate -s $((40 * GB)) "$T/apps/PPSA60002/app.pkg"; touch -d '1 hour ago' "$T/apps/PPSA60002/app.pkg"
[[ "$(item 802 63)" == "True True True" ]] && r=$(try /api/install '{"rom_id":802}') && [[ "$r" == *"installing it from RomM"* ]] \
  || fail "a copy short of the package's size is still installing: $(item 802 63) $r"
truncate -s $((80 * GB)) "$T/apps/PPSA60002/app.pkg"; touch "$T/apps/PPSA60002/app.pkg"
item 802 64 >/dev/null; r=$(try /api/install '{"rom_id":802}')
[[ "$r" == *"installing it from RomM"* ]] || fail "a copy written just now is still installing: $r"
touch -d '1 hour ago' "$T/apps/PPSA60002/app.pkg"
item 802 65 >/dev/null; r=$(try /api/install '{"rom_id":802}')
[[ "$r" == *"installed already"* ]] || fail "a whole copy left alone is installed: $r"
grep -q "Big Game PPSA60002.pkg is installed (PPSA60002), straight from RomM" "$T/daemon.log" || fail "no word that it's installed"
rm -rf "$T/apps/PPSA60002"
[[ "$(item 802 66)" == "False True None" && ! -e "$T/games/PS5/Big Game PPSA60002.pkg" ]] || fail "uninstalled on the console, its record goes: $(item 802 66)"

echo "OK"
