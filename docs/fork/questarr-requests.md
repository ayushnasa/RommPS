# Request games through QuestarrNG (design note, fork only)

**Parked 1 Jan 2027: needs QuestarrNG changes (a, b), which are not planned.**

Status: design only. Nothing is built. Researched against
github.com/snapetech-org/QuestarrNG `main` on 1 Jan 2027. File references are
to that repository.

## Goal

1. In RommPS (web UI first, then the PS5 app), the user searches for a game.
2. RommPS asks QuestarrNG. The results show box art, summary, platforms and
   rating.
3. "Request download" adds the game to QuestarrNG as *wanted*, for PS5 or
   PS4 explicitly. QuestarrNG searches its indexers and downloads it.
4. The existing chain does the rest: QuestarrNG imports into the RomM library,
   RomM scans, the game shows in RommPS, and the user installs it.
5. RommPS shows the state: wanted → downloading (%) → imported → in RomM.

## What QuestarrNG offers

| Need | API-key route (`X-Api-Key: qsr_…`) | JWT route (`Authorization: Bearer <jwt>`) |
|---|---|---|
| Search (IGDB) | `GET /api/integration/seerrng/v1/catalog/search-page?q=&platformIds=167,48` → `{results:[{igdbId,title,summary,coverUrl,platforms,platformOptions}], nextCursor}` | `GET /api/igdb/search?q=&platform=` |
| Rating, screenshots | `GET /api/integration/seerrng/v1/catalog/games/:igdbId?platformId=167` | same data in the search result |
| Add as wanted, **PS5/PS4 forced** | **not possible**: `POST /api/integration/games/request` takes only `{title,status}` (first IGDB hit, no platform); the SeerrNG request route accepts PC targets only | `POST /api/games {title, igdbId, status:"wanted", targetPlatformId:167, targetPlatformName:"PlayStation 5"}` (PS4: `48`, `"PlayStation 4"`) |
| Start the search now | SeerrNG route only (PC) | none: the hourly auto-search job picks it up (if auto-search is on) |
| Game state | `GET /api/integration/library?status=wanted,downloading,owned` | `GET /api/games/:id` |
| Download % | not available | `GET /api/downloads` (`progress` 0–100), joined to `GET /api/games/:id/downloads` on `downloaderId` + `downloadHash` |
| Pending imports | not available | `GET /api/imports/pending` |

Notes:
- **API keys** work only under `/api/integration/*` (`server/routes.ts:257-270`). Keys are made in the QuestarrNG web UI (`POST /api/api-keys`, needs a login). The default scope is `integration:all`, and a key lasts 90 days at most by default (365 max).
- **JWT**: `POST /api/auth/login` returns `{token}`. The token is valid for 7 days. A Bearer JWT is exempt from CSRF.
- **Rate limits**: 600 requests/min per IP, 300/min per API key, 30/min for most write routes.
- **No push events**: webhooks exist only for `download.completed/failed`, `import.failed` and `game.released/delayed`. There is no progress event, so RommPS has to poll.

## The two blockers (QuestarrNG side)

1. **No PS5/PS4 request through an API key.** Only the JWT route
   `POST /api/games` stores `targetPlatformId`. RommPS would have to keep a
   QuestarrNG user name and password (or a JWT it renews every 7 days).
2. **PS4/PS5 imports land under `PC`.** `ImportManager.resolvePlatformFolderName`
   (`server/services/ImportManager.ts:436-447`) and `getRommPlatformSlug`
   (`:371-380`) ignore `targetPlatformId`. Their tables have no ps4/ps5
   (`:62-112`), so the fallback is `"PC"`. That explains the PS5 game found
   under `PC` tonight. `resolveLibraryPlatformLocation` (`:250-291`) does read
   `targetPlatformId` and knows the RomM slugs `ps4`/`ps5`, but the import
   path does not call it.

Both should be fixed in QuestarrNG, not worked around in RommPS:
- **(a)** Accept `targetPlatformId` (and `igdbId`) in `POST /api/integration/games/request`, and allow an optional "search now".
- **(b)** Make import routing prefer `targetPlatformId`, and add ps4/ps5 to the platform tables.
- **(c)** Optionally, add download progress to the integration library route.

These are small server changes, made in Ayush's own deployment or as a PR to QuestarrNG.

## Proposed RommPS design (after (a) and (b) exist)

- **Config**, kept like the RomM server settings:
  - `questarr_url` (for example `http://10.10.30.115:5000`)
  - `questarr_key` (the `qsr_…` key, stored like the RomM token, never logged, never returned by `/api/config` without secrets)
  - Web UI: *Settings → QuestarrNG*: address, key and a "Test" button. Entered by Ayush; never pasted into chat.
- **New module** `src/questarr.c`, with three functions that use the existing `http_request`:
  - `questarr_search(q, platform)` → `/api/integration/seerrng/v1/catalog/search-page` with `platformIds=167` (PS5) or `48` (PS4).
  - `questarr_request(igdbId, title, platform)` → the extended integration request route with `targetPlatformId`.
  - `questarr_status()` → `/api/integration/library?status=wanted,downloading,owned`, polled every 30 s only while the Requests page is open, or at most every 10 min in the background. Under the rate limits either way.
- **Web endpoints**: `GET /api/requests/search?q=&platform=ps5`, `POST /api/requests {igdb_id, title, platform}`, `GET /api/requests`. These proxy QuestarrNG, so the browser never sees the key.
- **Status in RommPS**: wanted / searching / downloading (% when available) / imported, then *in RomM*. RommPS matches its RomM games by IGDB id (RomM keeps `igdb_id`) or by title ID. Once the game is in RomM, the card shows the normal Download/Install buttons. RomM scans after about 1 min, so no RomM call is needed.
- **PS5 app**: a "Request" tab reuses the web endpoints. The cost is a new C++ screen (list + search field + button) in `platform/ps5/app`, about the size of the existing library page. Do the web UI first and ship the app page later.
- **Fork only.** Upstream RommPS is a RomM client, and a downloader integration is out of its scope. Keep it in the fork, behind a setting that is off by default.

## Without the QuestarrNG fixes (fallback)

RommPS could log in with a user name and password (`POST /api/auth/login`),
keep the 7-day JWT, and call `POST /api/games` with `targetPlatformId`.
This is worse:
- RommPS would store a password.
- Each JWT is a full session for that user.
- Imports would still land under `PC` until (b) is fixed.

Not recommended.

## Decisions (1 Jan 2027)

1. **QuestarrNG is fixed first:** (a) platform and "search now" on the
   integration request, (b) import routing by `targetPlatformId`, and (c) if
   small, progress on the integration library route. This is done in a
   separate QuestarrNG fork, not here. There is no password/JWT fallback.
   The RommPS side stays design-only until (a) exists.
2. **Auto-search is on** in Ayush's QuestarrNG (`autoSearchEnabled: true`,
   every 6 h). "Search now" in (a) is still wanted, so a request does not
   wait up to 6 h.
3. **Account:** Ayush's own account, with one API key only for RommPS and a
   365-day expiry. A separate account would have its own library and
   settings, because QuestarrNG keeps settings per user. RommPS warns about
   14 days before the key expires, if the expiry can be read (QuestarrNG
   stores `expiresAt` per key; to check: is it readable with the key itself?).
4. **Web UI first.** The PS5 app page comes later.
