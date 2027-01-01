#!/usr/bin/env bash
# The saves of the console's own games installed some other way than through
# RommPS (a disc, the store, another installer): "backup_installed_saves",
# against tests/mock_romm.py, with the console's folders stood up under a
# temp folder:
#   - off by default: nothing changes
#   - on, each installed title the console user has a save folder for gets a
#     RomM game: RomM's own of that name (a physical one made by hand, the
#     "™" left out), else a physical game made for it, once
#   - a title that isn't installed, has no name, or was downloaded here
#     (already synced) gets none
#   - its save data goes up as the console keeps it, never while it's open
#   - nothing of RomM's ever comes down for it: not a newer save, not a
#     conflict resolved as "keep RomM's", not a restore
#   - a pairing from before RommPS asked for roms.write and roms.user.write:
#     said once, the rest syncs, and a sync's end still reaches RomM without
#     the play time
#   make host && tests/installed_saves_e2e.sh
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
T="$(mktemp -d)"
MOCK_PORT=8899 WEB_PORT=8786
API="http://127.0.0.1:${WEB_PORT}" MOCK="http://127.0.0.1:${MOCK_PORT}"
trap 'kill $(jobs -p) 2>/dev/null || true; [[ -n "${KEEP_T:-}" ]] || rm -rf "$T"' EXIT

fail() { echo "FAIL: $*"; echo "--- daemon log"; tail -60 "$T/daemon.log"; exit 1; }
post() { curl -sf -X POST "$API$1" -d "${2:-{\}}"; }
count() { curl -sf "$API/api/status" | python3 -c "import json,sys; s=json.load(sys.stdin)['sync']; print(s['sync_count'] if not s['running'] else -1)"; }
wait_sync() { for _ in $(seq 1 60); do [[ "$(count)" -ge "$1" ]] && return 0; sleep 0.5; done; fail "sync #$1 did not finish"; }
syncnow() { local n; n=$(count); post /api/sync >/dev/null; wait_sync $((n + 1)); }
admin() { curl -sf -X POST "$MOCK/_admin/$1" -d "$2" >/dev/null; }
dump() { curl -sf "$MOCK/_admin/dump" | python3 -c "import json,sys; d=json.load(sys.stdin); print(eval(sys.argv[1]))" "$1"; }
rom_named() { curl -sf "$MOCK/api/roms?platform_ids=$1&search_term=$(python3 -c 'import sys,urllib.parse; print(urllib.parse.quote(sys.argv[1]))' "$2")" \
  -H "Authorization: Bearer rmm_$(printf 'a%.0s' $(seq 1 64))" | python3 -c "import json,sys; i=json.load(sys.stdin)['items']; print(i[0]['id'] if i else 0)"; }
units() { # RomM's saves of a game: name, emulator, slot and what's in each zip, oldest first
  curl -sf "$MOCK/_admin/dump" | python3 -c "
import json,sys,io,zipfile,urllib.request
out=[]
for s in sorted(json.load(sys.stdin)['saves'], key=lambda s: s['id']):
    if s['rom_id'] != $1: continue
    z=zipfile.ZipFile(io.BytesIO(urllib.request.urlopen('$MOCK/_admin/save_content?id=%d' % s['id']).read()))
    out.append('%s %s %s %s' % (s['file_name'].split(' [')[0], s['emulator'], s['slot'], ','.join('%s=%s' % (n, z.read(n).decode()) for n in sorted(z.namelist()))))
print('\n'.join(out))"; }
zip_b64() { python3 - "$@" <<'PY'
import base64, io, sys, zipfile
b = io.BytesIO()
with zipfile.ZipFile(b, "w") as z:
    for a in sys.argv[1:]:
        n, v = a.split("=", 1)
        z.writestr(n, v)
print(base64.b64encode(b.getvalue()).decode())
PY
}
theirs() { admin save "{\"rom_id\":$1,\"slot\":\"autosave-ps5-console\",\"file_name\":\"$2.zip\",\"emulator\":\"ps5-console\",\"content_b64\":\"$3\"}"; }
# An installed app: <apps>/<id>, its title in <apps>meta/<id> as the console keeps it.
app() {
  mkdir -p "$T/apps/$1" "$T/appsmeta/$1"
  if [[ "$1" == CUSA* ]]; then python3 "$ROOT/tests/make_disc.py" sfo "$T/appsmeta/$1/param.sfo" "TITLE_ID=$1" "TITLE=$2"
  elif [[ -n "$2" ]]; then printf '{"localizedParameters":{"defaultLanguage":"en-US","en-US":{"titleName":"%s"}}}' "$2" > "$T/appsmeta/$1/param.json"; fi
}

ME="$T/home/10000000"
mkdir -p "$T/data" "$T/homebrew" "$T/mnt" "$ME/savedata" "$ME/savedata_prospero" "$T/games/PS5/Astro/sce_sys"
echo '{"titleId": "PPSA01325"}' > "$T/games/PS5/Astro/sce_sys/param.json"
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
  ROMM_SYNC_CATALOG="$T/catalog.json" "$ROOT/build/host/romm-sync" >"$T/daemon.log" 2>&1 &
for _ in $(seq 1 40); do curl -sf "$API/api/status" >/dev/null && break; sleep 0.25; done
sleep 2   # let the (unpaired, skipped) startup sync pass

admin platform '{"id":73,"slug":"ps4","name":"PlayStation 4"}'
admin platform '{"id":74,"slug":"ps5","name":"PlayStation 5"}'
admin rom '{"id":740,"platform_id":74,"name":"Astro","fs_name":"Astro"}'
# Made by hand in RomM as a physical game, by its IGDB name.
admin rom '{"id":750,"platform_id":74,"name":"007 First Light","fs_name":"007 First Light","is_physical":true}'
admin rom '{"id":751,"platform_id":73,"name":"007 First Light","fs_name":"007 First Light PS4"}'
# Games RomM knows by their title id, under other names: in the file's name, RomM's title_id, a tag.
admin rom '{"id":760,"platform_id":74,"name":"Grand Theft Auto VI","fs_name":"Grand Theft Auto VI PPSA38500 v01.002.001.pkg"}'
admin rom '{"id":761,"platform_id":74,"name":"Some Game","fs_name":"some.ffpkg","title_id":"PPSA77777"}'
admin rom '{"id":762,"platform_id":74,"name":"Tagged Game","fs_name":"tagged.ffpkg","tags":["PPSA88888"]}'

app PPSA01325 "ASTRO BOT"                 # downloaded here: synced as RommPS's own game
app PPSA11386 "007 First Light™"          # RomM has it, by hand
app PPSA22222 "New Game"                  # RomM has nothing of it
app CUSA33333 "Old Game"                  # a PS4 game
app PPSA55555 ""                          # no title to go by
app PPSA38500 "GTA6 Edition"              # by title id, whatever the names say
app PPSA77777 "Totally Other"
app PPSA88888 ""                          # no title, but RomM has its title id
for t in PPSA01325 PPSA11386 PPSA22222 PPSA55555 PPSA44444 PPSA38500 PPSA77777 PPSA88888; do mkdir -p "$ME/savedata_prospero/$t"; printf '%s-1' "$t" > "$ME/savedata_prospero/$t/sdimg_sce_sdmemory"; done
mkdir -p "$ME/savedata/CUSA33333"; printf 'old-1' > "$ME/savedata/CUSA33333/sdimg_SAVEDATA00"
mkdir -p "$ME/savedata_prospero/not-a-title"   # PPSA44444 above: a save, but the game isn't installed

post /api/pair/start "{\"server_url\":\"$MOCK\"}" >/dev/null
for _ in $(seq 1 20); do [[ "$(curl -sf "$API/api/status" | python3 -c "import json,sys; print(json.load(sys.stdin)['paired'])")" == True ]] && break; sleep 0.5; done
post /api/setup/finish '{"conflict_policy":"ask"}' >/dev/null
wait_sync 1

echo "1. off by default: only the games downloaded here sync"
[[ "$(curl -sf "$API/api/config" | python3 -c "import json,sys; print(json.load(sys.stdin)['backup_installed_saves'])")" == False ]] \
  || fail "backup_installed_saves must be off by default"
syncnow
[[ "$(units 740)" == "PPSA01325 ps5-console autosave-ps5-console PPSA01325/sdimg_sce_sdmemory=PPSA01325-1" ]] || fail "the downloaded game's save: $(units 740)"
[[ -z "$(units 750)" && "$(dump 'd["physical_made"]')" == "[]" ]] || fail "with the setting off, nothing else may go up: $(units 750) $(dump 'd["physical_made"]')"

echo "2. on: each installed title gets its RomM game, found by name or made; its save goes up"
post /api/config '{"backup_installed_saves":true}' >/dev/null
syncnow
[[ "$(units 750)" == "PPSA11386 ps5-console autosave-ps5-console PPSA11386/sdimg_sce_sdmemory=PPSA11386-1" ]] \
  || fail "RomM's game of that name (™ left out) must take the save, not a new one: $(units 750)"
[[ "$(dump 'sorted(d["physical_made"])')" == "['New Game', 'Old Game']" ]] || fail "physical games made: $(dump 'd["physical_made"]')"
NEW=$(rom_named 74 "New Game"); OLD=$(rom_named 73 "Old Game")
[[ "$NEW" -gt 0 && "$OLD" -gt 0 ]] || fail "the physical games aren't on their platforms: $NEW $OLD"
[[ "$(units "$NEW")" == "PPSA22222 ps5-console autosave-ps5-console PPSA22222/sdimg_sce_sdmemory=PPSA22222-1" ]] || fail "New Game's save: $(units "$NEW")"
[[ "$(units "$OLD")" == "CUSA33333 ps5-console autosave-ps5-console CUSA33333/sdimg_SAVEDATA00=old-1" ]] || fail "a PS4 game's save: $(units "$OLD")"
[[ "$(units 740 | wc -l)" == 1 ]] || fail "the downloaded game must not sync twice: $(units 740)"
[[ "$(dump '[s["rom_id"] for s in d["saves"] if "PPSA44444" in s["file_name"] or "PPSA55555" in s["file_name"]]')" == "[]" ]] \
  || fail "a game that isn't installed, or has no title, has no RomM game to back up to"
grep -q "PPSA55555: no title in its param.json or param.sfo" "$T/daemon.log" || fail "no word on the title with no name"
for g in 760:PPSA38500 761:PPSA77777 762:PPSA88888; do
  [[ "$(units "${g%%:*}")" == "${g#*:} ps5-console autosave-ps5-console ${g#*:}/sdimg_sce_sdmemory=${g#*:}-1" ]] \
    || fail "RomM's game with the title id ${g#*:} must take its save: $(units "${g%%:*}")"
done

echo "3. the next sync makes nothing again, and sends nothing unchanged"
syncnow
[[ "$(dump 'len(d["physical_made"])')" == 2 && "$(units 750 | wc -l)" == 1 && "$(units "$NEW" | wc -l)" == 1 ]] \
  || fail "a second sync made or sent something again: $(dump 'd["physical_made"]') / $(units 750)"

echo "3b. another title of the same name (another region) never shares that RomM game"
app PPSA99901 "New Game"
mkdir -p "$ME/savedata_prospero/PPSA99901"; printf 'other-region' > "$ME/savedata_prospero/PPSA99901/sdimg_sce_sdmemory"
syncnow
[[ "$(dump '[s["rom_id"] for s in d["saves"] if s["file_name"].startswith("PPSA99901")]')" == "[]" && "$(units "$NEW" | wc -l)" == 1 ]] \
  || fail "a second title of the same name must not share the first one's RomM game: $(units "$NEW")"
grep -q "PPSA99901: RomM's rom $NEW (\"New Game\") is another title's" "$T/daemon.log" || fail "no word on the name taken by another title"

echo "3c. never onto a game downloaded here: not by its name, not by a zip of another title's folder"
app PPSA01399 "Astro"                      # another region of the Astro downloaded here (PPSA01325)
mkdir -p "$ME/savedata_prospero/PPSA01399"; printf 'eu-save' > "$ME/savedata_prospero/PPSA01399/sdimg_sce_sdmemory"
admin rom '{"id":763,"platform_id":74,"name":"Region Game","fs_name":"Region Game PPSA70001.pkg"}'
app PPSA70002 "Region Game"                # RomM's "Region Game" is another title id's (PPSA70001)
mkdir -p "$ME/savedata_prospero/PPSA70002"; printf 'region-2' > "$ME/savedata_prospero/PPSA70002/sdimg_sce_sdmemory"
syncnow
[[ "$(units 740 | wc -l)" == 1 && "$(dump '[s["rom_id"] for s in d["saves"] if s["file_name"].startswith("PPSA01399")]')" == "[]" ]] \
  || fail "another region's save must never go up as the downloaded game's: $(units 740)"
[[ -z "$(units 763)" ]] || fail "a RomM game with another title id in its file name must not take the save: $(units 763)"
REGION=$(dump '[r for r in d["physical_made"]].count("Region Game")')
[[ "$REGION" == 1 ]] || fail "the other title id's game gets a physical game of its own: $(dump 'd["physical_made"]')"
grep -q "PPSA70002: RomM's rom 763 (\"Region Game\") is PPSA70001, another title" "$T/daemon.log" || fail "no word on the other title id"
sleep 1.1
theirs 740 PPSA01325 "$(zip_b64 PPSA01399/sdimg_sce_sdmemory=eu-from-another-console)"
syncnow
[[ "$(cat "$ME/savedata_prospero/PPSA01325/sdimg_sce_sdmemory")" == PPSA01325-1 && ! -e "$ME/savedata_prospero/PPSA01325/PPSA01399" ]] \
  || fail "a zip of another title's save data was put on the downloaded game: $(find "$ME/savedata_prospero/PPSA01325")"

echo "3d. a save with one file's name the start of another's goes up once, not every sync (007 First Light's)"
app PPSA12121 "Prefix Game"
mkdir -p "$ME/savedata_prospero/PPSA12121"
printf 'profile' > "$ME/savedata_prospero/PPSA12121/sdimg_KntProfileSaveFile"
printf 'backup' > "$ME/savedata_prospero/PPSA12121/sdimg_KntProfileSaveFile-BCK-0"
syncnow
PREFIX=$(rom_named 74 "Prefix Game")
[[ "$PREFIX" -gt 0 && "$(units "$PREFIX" | wc -l)" == 1 ]] || fail "its save didn't go up: $PREFIX $(units "$PREFIX")"
up=$(grep -c "uploaded $ME/savedata_prospero/PPSA12121" "$T/daemon.log")
syncnow; syncnow
[[ "$(grep -c "uploaded $ME/savedata_prospero/PPSA12121" "$T/daemon.log")" == "$up" ]] \
  || fail "an unchanged save was sent again: its hash must be RomM's (names sorted, not lines)"

tracked=$(curl -sf "$API/api/tracked" | python3 -c "
import json,sys
for p in json.load(sys.stdin)['platforms']:
    for g in p['games']:
        if g['rom_id'] == $NEW: print(p['platform'], g['name'], g.get('backup_only'), g['files'][0]['status'])")
[[ "$tracked" == "ps5 New Game True synced" ]] || fail "the list of what's synced must show an installed game's save as backed up: $tracked"

echo "4. nothing goes up while the game is open; it does once it's closed"
echo PPSA11386 > "$T/data/alive"
sleep 1.1; printf 'PPSA11386-2' > "$ME/savedata_prospero/PPSA11386/sdimg_sce_sdmemory"
syncnow
[[ "$(units 750 | wc -l)" == 1 ]] || fail "save data went up while its game was open: $(units 750)"
rm "$T/data/alive"
syncnow
[[ "$(units 750 | tail -1)" == *"=PPSA11386-2" ]] || fail "save data didn't go up once the game closed: $(units 750)"

echo "5. RomM's newer save never comes down onto an installed game, nor by a conflict or a restore"
sleep 1.1
theirs 750 PPSA11386 "$(zip_b64 PPSA11386/sdimg_sce_sdmemory=from-romm)"
syncnow
[[ "$(cat "$ME/savedata_prospero/PPSA11386/sdimg_sce_sdmemory")" == PPSA11386-2 ]] || fail "RomM's save was put on an installed game"
grep -q "PPSA11386: RomM's save stays on RomM" "$T/daemon.log" || fail "no word that RomM's save stays there"
[[ "$(grep 'sync done' "$T/daemon.log" | tail -1)" == *" 0 failed"* ]] || fail "a save left on RomM counted as a failure"
rm -rf "$ME/savedata_prospero/PPSA22222"/*   # emptied: RomM's copy would be "missing here"
syncnow
[[ -z "$(ls -A "$ME/savedata_prospero/PPSA22222")" ]] || fail "a missing save was restored onto an installed game"
sleep 1.1; printf 'PPSA11386-3' > "$ME/savedata_prospero/PPSA11386/sdimg_sce_sdmemory"
syncnow   # both sides moved: a conflict, asked about
path=$(curl -sf "$API/api/status" | python3 -c "import json,sys; print(next((x['path'] for x in json.load(sys.stdin)['sync']['conflicts'] if 'PPSA11386' in x['path']), ''))")
[[ -n "$path" ]] || fail "both sides changed: the conflict must be shown"
r=$(curl -s -X POST "$API/api/conflicts/resolve" -d "{\"path\":\"$path\",\"keep\":\"server\"}")
[[ "$r" == *"only backed up"* ]] || fail "keeping RomM's save must be refused for an installed game: $r"
[[ "$(cat "$ME/savedata_prospero/PPSA11386/sdimg_sce_sdmemory")" == PPSA11386-3 ]] || fail "a conflict put RomM's save on an installed game"
sid=$(dump '[s["id"] for s in d["saves"] if s["rom_id"] == 750][-1]')
r=$(curl -s -X POST "$API/api/restore" -d "{\"kind\":\"save\",\"id\":$sid}")
[[ "$r" == *"only backed up"* ]] || fail "a restore onto an installed game must be refused: $r"
[[ "$(cat "$ME/savedata_prospero/PPSA11386/sdimg_sce_sdmemory")" == PPSA11386-3 ]] || fail "a restore put RomM's save on an installed game"

echo "6. a pairing without roms.write and roms.user.write: said once, the rest syncs, the sync still ends"
admin scopes '{"deny":["roms.write","roms.user.write"]}'
app PPSA66666 "Another Game"
mkdir -p "$ME/savedata_prospero/PPSA66666"; printf 'another-1' > "$ME/savedata_prospero/PPSA66666/sdimg_sce_sdmemory"
sleep 1.1; printf 'PPSA22222-2' > "$ME/savedata_prospero/PPSA22222/sdimg_sce_sdmemory"
echo PPSA22222 > "$T/data/foreground"   # played over a minute: play time goes with the sync's end
sleep 62
rm "$T/data/foreground"
for _ in $(seq 1 40); do grep -q "game PPSA22222 closed" "$T/daemon.log" && break; sleep 0.5; done
syncnow
[[ "$(dump 'len(d["physical_made"])')" == 4 ]] || fail "a game was made without roms.write"
[[ "$(grep -c "needs the roms.write scope" "$T/daemon.log")" == 1 ]] || fail "the missing scope must be said once: $(grep -c "needs the roms.write scope" "$T/daemon.log")"
[[ "$(units "$NEW" | tail -1)" == *"=PPSA22222-2" ]] || fail "the other games must still sync: $(units "$NEW")"
grep -q "needs the roms.user.write scope" "$T/daemon.log" || fail "no word on the play time RomM refused"
[[ "$(dump 'sum(1 for s in d["sessions"].values() if s.get("refused") and "complete" in s and "play_sessions" not in s["complete"])')" -ge 1 ]] \
  || fail "the session must still complete without its play time: $(dump 'd["sessions"]')"
syncnow
[[ "$(grep -c "needs the roms.write scope" "$T/daemon.log")" == 1 && "$(dump 'len(d["physical_made"])')" == 4 ]] \
  || fail "a refused create is asked again only after a day"
grep -q "session complete returned HTTP 403" "$T/daemon.log" && fail "a session was left open"

grep -q "PPSA66666 (Another Game): RomM has no game of it; a pairing with roms.write makes \"Another Game\" a physical game" "$T/daemon.log" \
  || fail "without roms.write, the log must name each game a new pairing would make"

echo "7. paired again with roms.write: the game is made at once, not a day later"
admin scopes '{"deny":[]}'
post /api/pair/start "{\"server_url\":\"$MOCK\"}" >/dev/null
for _ in $(seq 1 40); do grep -q "paired again with the same RomM" "$T/daemon.log" && break; sleep 0.5; done
grep -q "paired again with the same RomM" "$T/daemon.log" || fail "the pairing didn't go through"
syncnow
ANOTHER=$(rom_named 74 "Another Game")
[[ "$ANOTHER" -gt 0 && "$(units "$ANOTHER")" == "PPSA66666 ps5-console autosave-ps5-console PPSA66666/sdimg_sce_sdmemory=another-1" ]] \
  || fail "after the new pairing the game must be made and its save sent: $ANOTHER $(dump 'd["physical_made"]')"
[[ "$(units 750 | wc -l)" -ge 1 && "$(units "$NEW" | wc -l)" -ge 1 ]] || fail "the pairing again lost what was synced"

echo "8. an app RomM finds no game of isn't kept; excluded is never sent; included anyway is"
admin no_metadata '{"names":["Some Video App","Handmade App"]}'
# Made by hand in RomM, matched to nothing: RomM's own, never taken off.
admin rom '{"id":770,"platform_id":74,"name":"Handmade App","fs_name":"Handmade App","is_physical":true}'
app PPSA80005 "Handmade App"
mkdir -p "$ME/savedata_prospero/PPSA80005"; printf 'handmade' > "$ME/savedata_prospero/PPSA80005/sdimg_sce_sdmemory"
app PPSA80001 "Some Video App"
app PPSA80002 "Excluded Game"
app PPSA80003 "Video Service"; echo '{"applicationCategoryType":65536,"localizedParameters":{"defaultLanguage":"en-US","en-US":{"titleName":"Video Service"}}}' > "$T/appsmeta/PPSA80003/param.json"
mkdir -p "$T/apps/CUSA80004" "$T/appsmeta/CUSA80004"; python3 "$ROOT/tests/make_disc.py" sfo "$T/appsmeta/CUSA80004/param.sfo" TITLE_ID=CUSA80004 CATEGORY=gde "TITLE=Old Video"
mkdir -p "$ME/savedata/CUSA80004"; printf 'video' > "$ME/savedata/CUSA80004/sdimg_SAVEDATA00"
for t in PPSA80001 PPSA80002 PPSA80003; do mkdir -p "$ME/savedata_prospero/$t"; printf '%s-1' "$t" > "$ME/savedata_prospero/$t/sdimg_sce_sdmemory"; done
post /api/installed-saves '{"title_id":"PPSA80002","rule":"exclude"}' >/dev/null
made=$(dump 'len(d["physical_made"])')
syncnow
[[ "$(dump 'len(d["deleted_roms"])')" == 1 && "$(rom_named 74 "Some Video App")" == 0 ]] \
  || fail "a physical game RomM found no game for must be taken off again: $(dump 'd["deleted_roms"]')"
[[ "$(dump 'd["bad_deletes"]')" == "[]" ]] \
  || fail "only a physical game just made, with no files, may be deleted, and never its files: $(dump 'd["bad_deletes"]')"
[[ "$(dump '[i for i in d["deleted_roms"] if i in (740, 750, 751, 760, 761, 762, 763, 770)]')" == "[]" && "$(units 770)" == "PPSA80005 "* ]] \
  || fail "a game RomM had before is never deleted, metadata or not: $(dump 'd["deleted_roms"]') $(units 770)"
[[ "$(dump 'len(d["physical_made"])')" == $((made + 1)) ]] || fail "an excluded title must not get a RomM game: $(dump 'd["physical_made"]')"
[[ "$(dump '[s["file_name"] for s in d["saves"] if s["file_name"].startswith(("PPSA80001", "PPSA80002", "PPSA80003", "CUSA80004"))]')" == "[]" ]] \
  || fail "neither the apps nor the excluded title may be sent"
[[ "$(dump '[n for n in d["physical_made"] if n in ("Video Service", "Old Video")]')" == "[]" ]] \
  || fail "an app its param says isn't a game must not get a RomM game: $(dump 'd["physical_made"]')"
state() { curl -sf "$API/api/installed-saves" | python3 -c "import json,sys; print(next(('%s %s' % (t['skip'] or '-', t['rule'] or '-')) for t in json.load(sys.stdin) if t['title_id'] == '$1'))"; }
[[ "$(state PPSA80001)" == "no_meta -" && "$(state PPSA80002)" == "excluded exclude" && "$(state PPSA22222)" == "- -" &&
   "$(state PPSA80003)" == "not_a_game -" && "$(state CUSA80004)" == "not_a_game -" ]] \
  || fail "the list must say why: $(state PPSA80001) / $(state PPSA80002) / $(state PPSA22222) / $(state PPSA80003) / $(state CUSA80004)"
syncnow
[[ "$(dump 'len(d["physical_made"])')" == $((made + 1)) ]] || fail "an app found to be no game must not be made again every sync"
post /api/installed-saves '{"title_id":"PPSA80001","rule":"include"}' >/dev/null
syncnow
APP=$(rom_named 74 "Some Video App")
[[ "$APP" -gt 0 && "$(units "$APP")" == "PPSA80001 ps5-console autosave-ps5-console PPSA80001/sdimg_sce_sdmemory=PPSA80001-1" ]] \
  || fail "included anyway, its physical game stays and its save goes up: $APP $(dump 'd["deleted_roms"]')"
[[ "$(state PPSA80001)" == "- include" ]] || fail "included: $(state PPSA80001)"
post /api/installed-saves '{"title_id":"PPSA80002","rule":"auto"}' >/dev/null
syncnow
[[ "$(units "$(rom_named 74 "Excluded Game")")" == "PPSA80002 "* ]] || fail "back to automatic, the title is backed up"
r=$(curl -s -X POST "$API/api/installed-saves" -d '{"title_id":"../etc","rule":"exclude"}')
[[ "$r" == *"not a title id"* ]] || fail "a rule for something that isn't a title id: $r"

[[ "$(dump 'd["bad_deletes"]')" == "[]" ]] || fail "a delete the code may never send: $(dump 'd["bad_deletes"]')"

echo "OK"
