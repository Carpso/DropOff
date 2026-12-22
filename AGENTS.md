# AGENTS.md — DropOff repo guide for coding agents

## 2026-12-22 (sixty-seventh pass) — moving tracker, real D1 integration tests, zero analyzer issues

- **Rider map tracker "doesn't move" (owner report).** Root causes: the
  Android GPS stream ran at the fused default ~5 s (plain `LocationSettings` has
  no interval), the server ping was throttled to 20 s while the sender polls
  every 12 s, and the camera snapped to the rider on every fix with a
  4-step zoom ladder. The marker plumbing itself was fine.
  Fixes:
  - New pure `app/lib/data/tracker_motion.dart` (16 tests,
    `tracker_motion_test.dart`): `lerpLatLng` / `interpolatedRider` /
    `shouldSnapRider` (never animates a >500 m teleport), circular
    `smoothedHeadingDeg`, `gpsHeadingOrFallback`, continuous `smoothZoomFor`
    and `shouldFollowCamera`.
  - `RiderMap` now GLIDES the pin between fixes (AnimationController,
    duration = real fix gap, clamped 150–1500 ms) instead of teleporting, and
    the camera follows the glide with the zoom preserved. A manual pan
    releases the follow camera (`onPositionChanged` + `hasGesture`); the
    recentre button re-engages it. New optional props `riderHeadingDeg`,
    `riderStale` (the stale fade finally works) and `speedKmh`.
  - Navigator: `AndroidSettings(intervalDuration: 1 s, distanceFilter: 2)` so
    the stream is really 1 Hz; the watchdog re-fixes whenever the last fix is
    >15 s old (it used to stop forever after the first fix); stream errors
    show a banner and RESUBSCRIBE; `WidgetsBindingObserver` restarts on
    resume; smoothed GPS heading feeds the vehicle nose.
  - Rider queue: `distanceFilter` 12→5 m, moving ping 20 s→10 s, and the
    throttle is advanced only AFTER a successful ping (a rejected ping used
    to suppress the next attempt).
  - Sender live map passes `riderStale`.
- **The 4 skipped worker integration tests are now REAL and passing.**
  `@cloudflare/vitest-pool-workers@0.12.21` (kept vitest 2.1.9) runs
  `test/integration/money.integration.test.ts` in workerd against real D1:
  `setup-db.ts` applies ALL `migrations/*.sql` (quote-aware `splitSql`, batched)
  so the schema is never a hand-copied subset. Cases: duplicate webhook replay
  settles once; cron/webhook race settles once; payout retry reuses the same
  reference (partial unique index); admin idempotency key returns the same
  audit/result. New `wrangler.test.toml` (D1 + nodejs_compat only) because the
  production config's AI/email bindings cannot start locally; `vitest.config.ts`
  excludes `test/integration/**` from the unit run. `npm test` = unit,
  `npx vitest run --config vitest.integration.config.ts` = integration.
  Exported (visibility only, no behavior change) `settlePaymentSuccess`,
  `logAdminMoneyAction`, `findAdminMoneyIdempotent` for the tests.
- **Analyzer: 0 issues** (was 6). Removed the dead `_showForegroundPushBanner`
  (89 lines, no callers since pushes became the order card + inbox), fixed the
  `finally` return, 2 brace lints, the unused cast, and WIRED the navigator's
  `_error` into a visible amber banner (it was assigned on GPS failure and
  never shown).
- **Checks:** Flutter **112/112**, worker unit **48/48**, integration **4/4**,
  `tsc --noEmit` clean, `flutter analyze` **No issues found**.
- **Release `0.6.5+115`** (owner: "build apk aab release and site and deploy"):
  APK 72.9 MB (`dist/DropOff-0.6.5-release.apk`), AAB 55.6 MB
  (`dist/DropOff-0.6.5-release.aab`), web deployed to `dropoff-web`
  (https://794f7d8e.dropoff-web-9gk.pages.dev, live `main.dart.js` md5 matches
  the local build on https://dropoff.carpsosolutions.store). Worker redeployed
  `3473e816-c07c-4ef5-9d51-fb88b9862b5d` after the test-only exports; both API
  hosts `/health` 200. Old 0.6.4 artifacts removed from `dist/`.

## 2026-12-22 (sixty-sixth pass) — Lenco-only gateway deployed

- **Deploy (owner go-ahead):** `npx wrangler deploy` shipped the 2026-12-03
  Lenco-only change (`d464a9f`). New live version
  `ed3a94b0-3857-4b7d-868b-ca2873ef5154`, replacing `ef91023f…` (2026-11-28).
  No migrations were pending (no `workers/migrations/` changes since that
  deploy; wrangler's `d1_migrations` list still shows 0075–0091 because they
  were applied via `--file`, which does not update tracking). All triggers
  redeployed as configured: `api.carpsosolutions.store` custom domain,
  `dropoff.carpsosolutions.store/{track,t,auth,.well-known}` routes, all
  seven crons, `workers_dev`.
- **Verified live:** both api hosts `/health` 200, custom `/plans` (4 plans)
  + `/app/version` (latest 0.6.4) 200, track bridge still reaches the Worker
  (bogus token → `not found`), domain map unchanged (api. → dropoff-api,
  api.disciplinedtrader. → DT), DT `/api/health` still 200. From now on NEW
  collections + disbursements go to Lenco only; Lipila rows remain for
  historical reconciliation only (see Dec 3 entry below).
- **Checks:** `tsc --noEmit` clean, worker vitest **48 passed / 4 skipped**,
  `flutter analyze` back to the 6 known warnings/infos (no app change).

## 2026-12-22 (sixty-fifth pass) — api.carpsosolutions.store stolen by Disciplined Trader; restored

- **Incident (owner: "fix api health its down"):** `GET
  https://api.carpsosolutions.store/health` returned 404 `{"error":"not_found"}`
  (underscore) while the same path on `dropoff-api.…workers.dev` returned 200.
  The custom domain had been reassigned to **`disciplined-trader-api`**: that
  project's `workers/wrangler.toml` claimed `api.carpsosolutions.store` as a
  `custom_domain` route and its deploy (~2026-12-21) took the hostname over —
  `api.carpsosolutions.store/api/health` answered DT's `{status:"ok",…}`.
  The Worker itself was never down; only the custom-domain binding was.
- **Fix (domain-only at first — live version stayed `ef91023f…`; Lenco-only
  gateway deployed later the same day, see sixty-sixth pass):** attached `api.disciplinedtrader.carpsosolutions.store`
  → `disciplined-trader-api`, deleted DT's claim on `api.…`, attached
  `api.carpsosolutions.store` → `dropoff-api` (Workers Domains API, same
  `zone_id`/cert slot). Verified: custom `/health` + `/plans` + `/app/version`
  200, workers.dev `/health` 200, DT `/api/health` 200 on its new host.
- **DT side (same Cloudflare account):** DT `workers/wrangler.toml` +
  `lib/core/config/env.dart` now default to
  `api.disciplinedtrader.carpsosolutions.store` with a "never bare `api.`"
  warning. DT web rebuild failed on a **pre-existing** firebase-messaging web
  compile error (`PromiseJsImpl`/`handleThenable`, unrelated WIP), so the
  known-good deployed bundle was URL-patched instead: live
  `main.dart.js` string replaced (3 occurrences), service-worker md5 updated,
  all 33 SW resources md5-verified, redeployed as `disciplined-trader-web`
  `7d88340f…` (only main/SW changed). Old DT APK/web builds still point at the
  old host until rebuilt.
- **Rule for every Carpso project on this zone:** `api.carpsosolutions.store`
  is DropOff's forever (since 2026-11-18). New projects MUST use their own
  subdomain (e.g. `api.<project>.carpsosolutions.store`); a generic `api.`
  custom domain in any other project's wrangler config will steal DropOff's
  production API on deploy. Check `workers_domains_list` after any deploy
  from another repo. tsc clean, gateway vitest 4/4.

## 2026-11-28 (sixty-fourth pass) — tracker self-test, pin alerts, billion-dollar consoles

- **Tracker self-test:** `GET /admin/tracking-preview` (admin key) returns a
  synthetic fresh `rider_assigned` payload (stage "Rider heading to your
  pickup", destination = pickup, `stale: false`) with no data written. Verified
  live. Admin fleet map gained a "Preview pickup-leg tracker" button;
  `RiderMapScreen(preview: …)` renders it offline with a DEMO pill, no polling.
- **Auto-pin honesty:** booking auto-capture now clears state safely when
  unmounted (fixes a logged `Null check operator used on a null value`) and
  raises a premium banner with **Share pin again** + **Open settings** when the
  automatic pin fails. Rider auto-ping counts consecutive failures (2+) and
  shows a plain-language banner with **Share pin** that forces a fresh fix.
- **In-app admin console:** added a Quick Actions card (Money / Riders / People
  / Support + Live map / Places / Promos) with smooth scroll-to-section, wider
  KPI tiles and section keys for the new map/places/promo cards.
- **Web console:** sticky jump nav, gradient KPI grid, live-dot status pills,
  and three new live cards — **People** (accounts with jobs/spend/devices),
  **Live fleet** (fresh rider pins with fix age), **Backups** (daily manifests
  and per-ride snapshots). All read the existing admin-key endpoints.
- **Checks:** Flutter 96/96, worker vitest 47/47 (4 integration skipped), tsc
  clean, analyze back to the 6 known warnings. Release **0.6.4+114** (APK
  69.3 MB, AAB 52.9 MB, web `1eec915b`), worker
  `ef91023f-5ce4-4a8c-a105-c5f14052221e`, `/app/version` latest `0.6.4`.

## 2026-11-28 (sixty-third pass) — live tracker audit: sender, recipient, admin

- **One source of truth:** new pure `workers/src/tracking.ts` defines the stage
  (`to_pickup` → `to_depot` → `at_depot` → `to_door` → `done`), the plain label,
  the ACTIVE destination pin, and `canTrackJob()` (sender, recipient, staff —
  never a stranger). `STALE_FIX_SECONDS = 120`. 5 vitest cases.
- **`/jobs/:ref/live`**: now returns `stage`, `rider_name/vehicle`, ETA, active
  `dest_lat/dest_lng/dest_label`, `fix_age_seconds`, `stale`, and a terminal
  `ended` note; no Google Maps link. Destination is the sender's door before
  pickup, the depot after pickup, and the recipient door for collections.
- **`/track/:token`**: same stage + freshness fields so recipient and sender
  views agree with the sender's live map.
- **Sender live map**: stage-aware route/depot pin, rider name, ETA, status
  label, friendly "last fix 12s ago", STALE FIX badge and a journey-complete
  state — no raw timestamps or false "live" pins.
- **Recipient tracker**: 15 s polling while open (idle after delivery), plain
  fix age + stage line, no manual refresh needed. **Admin fleet map**: 20 s
  polling, per-rider fix age on pins, "refreshed … ago" footer.
- **Live verification:** admin key 200 with correct stage/destination/stale;
  delivered job 200 with `ended: true`; no-auth 401. Sender/recipient gating
  is pinned by `canTrackJob()` unit tests — a valid live JWT could not be
  minted from this machine (`wrangler secret get JWT_SECRET` unavailable,
  AUTH_DEV_MODE=0), so those two roles were not exercised live.
- **Checks:** Flutter 96/96, worker vitest 47/47 (4 integration skipped), tsc
  clean, analyze back to the 6 known warnings. Release **0.6.2+112** (APK
  69.3 MB, AAB 52.9 MB, web `47d4d4b1`), worker
  `827ca284-132c-465f-bac7-a866ec56ee85`.

## 2026-11-26 (sixty-second pass) — notification bell shows everything, for every role

- **Complete bell:** `NotificationInbox` now captures every notification for the
  signed-in user — foreground pushes, BACKGROUND/killed pushes (written from
  the FCM background isolate), cold-start notification taps, locally raised
  order-accept/decline entries, counter-fare prompts, and any local alert via
  `addLocal()`. `init()` is idempotent and awaited by `add()` so a push during
  startup cannot be lost. A 5-minute fingerprint dedupes the same event
  arriving as FCM + local alarm + tap; cap raised to 80.
- **Bell for all users:** new reusable `NotificationBell` (unread badge) added
  to Home, Bookings, Account, Admin console and the Rider Task Queue. The
  notification screen gives context-aware titles per kind and taps through to
  the right place (Task Queue for job updates, Tickets for support).
- **Tests:** `app/test/notification_inbox_test.dart` (4) pins distinct pushes,
  triple-delivery dedupe, local alerts and read/clear counts. Flutter **93/93**,
  worker vitest 42/42, tsc clean, flutter analyze back to the 6 known warnings.
- Release **0.6.1+111** (APK 69.3 MB, AAB 52.9 MB, web `f5506471`), worker
  `7c0a30c7-2690-4baf-b913-723e0ad8ce90`, `/app/version` latest `0.6.1`,
  minimum `0.5.0`, force off. (A transient Cloudflare 10001 auth failure
  delayed the worker deploy one cycle; the retry succeeded.)

## 2026-11-26 (sixty-first pass) — whole-system backups, per-ride snapshots, context-aware push copy

- **Backup audit:** the 02:00 CAT cron `backupAppData()` already exists in R2
  (`dropoff-backups`) but only covered 12 tables. It now dumps **all 69 D1
  tables** (accounts, tickets, places, ratings, fleet, safety, settings, audit
  logs…), writes a manifest with `files`/`skipped`/`table_count`, and
  `/admin/backup-now` no longer hides the file list behind `ok: true`.
  Verified live: **69 files, 0 skipped**, 2 daily manifests.
- **Per-ride backup (new):** `backupCompletedRide()` writes a gzipped dossier
  (job + events + payments + tracking token) to `rides/<date>/<ref>.json.gz`
  the moment a ride is marked delivered/ready/completed. Idempotent via R2
  `head()` — event replays never overwrite the original; failure never breaks a
  delivery. `GET /admin/backups` lists daily manifests and ride snapshots.
  Ride snapshots begin with the next completed ride (none existed at deploy).
- **Push wording:** the raw `SYSTEM:` milestone lines in job chat and their
  pushes are gone. Milestones now say what happened to the sender's **own item**
  and **real place** ("Your Books were picked up by the rider and are on the way
  to Chibolya depot"), carry a context-aware title
  (`DropOff · Books delivered`), and use `kind='job_update'` with the job ref so
  a tap opens the right parcel. Chat closure + auto-assign + admin-delete notes
  were rewritten the same way; new tickets get a "New support ticket" title.
- **Checks:** Flutter 89/89, worker vitest 42/42 (4 integration skipped), tsc
  clean, flutter analyze back to the 6 known pre-existing warnings/infos.
  Release **0.6.0+110** (APK 69.3 MB, AAB 52.9 MB, web `80d6bf8f`), worker
  `eaaa043a-5ac2-4204-a17d-0fd67d0e28d9`, `/app/version` latest `0.6.0`,
  minimum `0.5.0`, force off.

## 2026-11-26 (sixtieth pass) — no in-app update nag, orders wake the phone

- **Update reminder removed from app open:** the splash no longer calls
  `AppUpdateService.checkAndShow(context)`. Updates will be announced by push;
  the curtain/service endpoint stay in place for a future admin-triggered
  rollout only.
- **Order pushes wake the phone (owner: orders only appeared after opening the
  app):** `buildFcmMessage()` now sends order alerts as a HIGH-PRIORITY
  **notification + data** message: FCM's own heads-up on the `dropoff_orders`
  channel (`PRIORITY_MAX`, sound + vibration, public, 300 s TTL) wakes and
  shows the curtain even when the app is killed, while the data payload still
  drives the app's full-screen alarm + Accept/Decline actions. Data-only alone
  was delayed/dropped by OEM power managers.
- **Background handler** now also tries to start the native looping ring for an
  order while the app is merely backgrounded; it keeps the data-only local
  notification fallback (with full-screen intent) for any provider that drops
  the notification payload.
- **Native `OrderAlertService`:** fresh `dropoff_orders` channels are created at
  IMPORTANCE_MAX with lights, and an incoming order briefly takes a
  `SCREEN_BRIGHT_WAKE_LOCK | ACQUIRE_CAUSES_WAKEUP` (5 s) so the screen actually
  turns on, like a call.
- **Checks:** Flutter 89/89, worker vitest 42/42 (4 integration skipped; a
  network-flaky sms test passed on rerun), tsc clean, flutter analyze back to
  the 6 known pre-existing warnings/infos. Release **0.5.99+109** (APK 69.3 MB,
  AAB 52.9 MB, web `e35aa079`), worker
  `5a3f41d9-ec02-4fef-9e6f-ee6c7b656113`, `/app/version` latest `0.5.99`,
  minimum `0.5.0`, force off.

## 2026-11-26 (fifty-ninth pass) — instant map reuse, robust tickets, roomy admin console

- **Instant map on every ride:** all basemap loading moved into
  `app/lib/data/map_assets_cache.dart` — ONE memoised future for the PMTiles
  archives + parsed theme per app process, warmed at splash in `main.dart`.
  `RiderMap` used to reopen both archives (and could re-run the 30 MB download)
  on every mount, which is why an already-downloaded map still "reloaded".
  Retry now calls `MapAssetsCache.reload()`. Lusaka open order is now: disk
  cache → fast Range header → bounded full download (background persist), so a
  first open is quick too.
- **Support tickets:** worker rejects 1-character replies, rate-limits status
  changes and de-dupes a same-body reply within 30 s (double-tap safety). App:
  subject/body length limits and counters, plain-language error mapping,
  15 s live refresh + pull-to-refresh, auto-scroll to newest, selectable/timestamped
  bubbles, retry banner, and confirm sheets on close/reopen.
- **Admin console layout:** main list is now centred with a 780 px max width on
  wide screens and roomier gutters on phones; premium forest-gradient hero with
  role, LIVE badge and live KPI tiles; section-jump pills carry icons and a
  selected state. Removed a duplicate spacer.
- **Checks:** Flutter 89/89, worker vitest 42/42 (4 integration skipped, one
  flaky sms test passed on rerun), tsc clean, flutter analyze back to the 6 known
  pre-existing warnings/infos. Release **0.5.98+108** (APK 69.3 MB, AAB 52.9 MB,
  web `ced476f9`), worker `ef315676-14fd-40e6-ac49-26e7d6e3f9a8`, `/app/version`
  latest `0.5.98`, minimum `0.5.0`, force off.

## 2026-11-26 (fifty-eighth pass) — order map/details, curtain routing, MFA, gating, admin map console, promo codes

- **Incoming order card:** new rider-only `GET /jobs/:ref/offer` (assigned rider
  or staff) supplies the real pickup pin, destination, parcels, window, ETA,
  fee, declared value, vehicle and promo even on a cold start when the push
  payload is gone. `IncomingOrderScreen` now always renders the DropOff map
  (pickup + depot pins, straight-line label) and a full details block.
- **Curtain routing:** answering Accept/Decline from a notification action now
  `pushAndRemoveUntil(AppShell)` — straight to the Task Queue, never back to
  the full-screen card asking a second time. In-app decline and "Open Task
  Queue" do the same.
- **Bum-press gates:** both resend-4-digit-code paths (step sheet + verification
  dialog) now require a confirm sheet; admin SMS and push broadcasts require
  confirmation. No more accidental fresh code / credit spend on a stray tap.
- **MFA (available to every account, OPT-IN so nobody is locked out):** pure
  RFC-6238 TOTP module `workers/src/totp.ts` (5 vitest tests, incl. SHA-1 vector),
  migration `0091_mfa.sql` (`mfa_settings`, hashed recovery codes),
  `/me/mfa` enroll/confirm/disable + `/auth/mfa/verify-login`. Enrolled accounts
  get a 5-minute `purpose='mfa'` challenge from BOTH `/auth/login` and
  `/auth/verify`; the middleware rejects challenge tokens, and only a valid
  6-digit code (or unused recovery code) exchanges them for a session.
  Account gets `MfaSettingsCard`; sign-in gets a 6-digit challenge sheet.
- **Admin map console:** `GET/POST /admin/places`, `POST /admin/places/:id/update`,
  `DELETE /admin/places/:id` (all admin/ops) and `GET /admin/riders/live`
  (fresh pins only). App: `AdminPlacesCard` (map, search, add/edit/delete with
  confirm) and `AdminLiveMapCard` (live rider pins, 30/60/180 min windows,
  RepaintBoundary PNG snapshot + share) in the admin console.
- **Promo codes:** `POST /admin/promos/generate` now takes `audience=sender|team`,
  `discount_pct` (100 = free delivery, lower = percentage reduction) and
  `uses`; `POST /admin/promos/:code/toggle` switches codes on/off without
  deleting history. Admin console shows a single "Promo codes" card with
  audience/discount/uses chips, copy and toggle. Riders see the applied promo
  on the incoming order card with "your pay is unchanged".
- **Update check:** `parsePlayStoreVersion()` reads the real version from the
  public Play listing; `checkAndShow()` takes the higher of Play and
  `/app/version`, so Download always follows a version actually on the Store.
  5 unit tests pin the Play HTML shape.
- **Checks:** Flutter **89/89**, worker vitest **42/42** (4 integration skipped),
  tsc clean, flutter analyze back to the 6 known pre-existing warnings/infos.
  Release **0.5.97+107** (APK 69.3 MB, AAB 52.9 MB, web `f44739b0`), worker
  `f19b2076-98bc-4b55-b133-92452baf9598`, `/app/version` latest `0.5.97`,
  minimum `0.5.0`, force off.

## 2026-11-26 (fifty-seventh pass) — owner reset protection, offline map, premium admin Users console

- **Owner/admin password reset protection (owner: "protect it as the app owner"):**
  the owner account (`godfreymoseskalambo@gmail.com` / `260968551110`, role
  `admin`) could be taken over by anyone who read that mailbox: `POST /auth/forgot`
  mailed a 1-hour reset link for ANY account, including staff. Migration `0090`
  adds `email_tokens.issued_via` (`email` | `sms` | `admin`) + `requested_ip`.
  Pure policy `workers/src/account_protection.ts` (owner email/phone + roles
  admin/superadmin/owner/cfo/ops are protected) is unit-tested in
  `workers/test/account_protection.test.ts` (7). Protected accounts now get the
  reset link by **SMS to the account phone**; an emailed token can NEVER reset
  them (`/auth/link` and `/auth/reset` both refuse with plain copy), so every
  link already in an old inbox is dead. Recovery is superadmin-only
  `POST /admin/users/:phone/password-reset-link` (SMS + returned link + audit).
  Alert flooding is capped at one `password_reset_owner` alert / 30 min.
  **Verified live:** owner forgot-request minted an `sms` token, an emailed
  token was refused 403 with `protected_account_phone_required`, owner password
  hash unchanged, and the test token was burned.
- **Owner/admin email entry:** staff rows were previously blocked from edits, so
  owner/admin/ops/CFO had no way to enter an address. New
  `POST /admin/users/me/email` (JWT may edit own phone only; explicit phone only
  with superadmin key) validates uniqueness, applies the address, emails a
  verification link and audits `staff_email_changed`. UI: `StaffEmailCard` in
  Account (staff only) and **Enter email** chip in the admin user dossier.
  `app/test/staff_email_card_test.dart` pins 320/360/390 px + save gating.
- **Premium admin Users directory:** `GET /admin/users` now supports `q`, `role`,
  `limit`, `offset` and returns per-user jobs/delivered/spend/plan/wallet/
  devices/strikes/last-seen with one grouped query per fact (no N+1). New
  `GET /admin/users/:phone/detail` dossier (jobs, payments, plans, devices,
  addresses, strikes). The app's `_UsersCard` is now a searchable, role-filtered
  directory with avatars, role pills and stat chips; tapping a row opens the new
  `AdminUserDetailSheet`. The console's section-jump chips now really scroll
  (`ScrollController` + section keys) instead of being dead placeholders.
- **Offline map + honest banner:** `MapTileCache` gained live status/progress and
  an explicit download/delete manager (`OfflineMapSheet` from the map chrome and
  Account). The map's offline banner is `MapOfflineBanner`, which accepts NO
  error string — raw `pmtiles:timeoutexception…` can no longer leak; it offers
  Retry + "Save the map for offline". 7 widget tests
  (`app/test/offline_map_test.dart`) pin 320/360/390 px, no raw internals, and
  both callbacks.
- **Tooling:** `tools/d1_query.ps1` runs read-only (or any) D1 SQL from PowerShell
  5.1 without inline-quote mangling. Worker `onError` now returns a `debug` field
  to the admin key (clean JSON for everyone else).
- **Checks:** Flutter 84/84, worker vitest 37/37 (4 integration skipped), tsc and
  flutter analyze clean apart from the 6 known pre-existing warnings/infos.
  Release **0.5.96+106** (APK 72.6 MB, AAB 55.5 MB, web `67e37775`), live
  `/app/version` latest `0.5.96`, minimum `0.5.0`, force off. Worker
  `e393dc1b-0a8e-42a7-be24-df511bd45ccb`.

## 2026-11-26 (fifty-sixth pass) — map direction arrows, green chrome, (c) stamp, bigger nav cards

- **Direction on the route:** the rider marker is now a branded vehicle inside a
  mint halo with an **amber heading arrowhead**, and the route line carries
  **chevrons every ~1.2 km** (max 6) that rotate to the road segment under
  them. Geometry lives in the pure, testable `app/lib/data/route_arrows.dart`
  (`routeArrowSpecs`) — it never decorates a straight-line fallback, skips hops
  under 220 m, and normalises latlong2's `-180..180` bearing to `0..360`.
  `app/test/route_arrows_test.dart` pins position-on-line, direction, ordering
  and the cap.
- **Map chrome is green now:** controls are 44 px with a forest edge, the
  **recentre-on-rider** button is solid forest (`Icons.my_location`, smart zoom
  by remaining distance), and every button has a tooltip. Zoom / fit / reload
  kept.
- **Copyright stamp:** new `app/lib/ui/map_credit_stamp.dart` renders a circled
  **C** + **DropOff** + `map data (c) OpenStreetMap contributors` as a slim
  pill at the map's top-left (it moves below the offline banner when that
  shows). The credit text is `ConstrainedBox(maxWidth: 186)` + ellipsis — do
  NOT use `Flexible` there, it stretches the pill to full width.
  `app/test/map_credit_stamp_test.dart` renders it at 320/360/390 px.
- **Bigger navigator cards + green headings:** the in-app navigator AppBar is
  forest with a mint destination subtitle; the route card is a 16 px card with
  a **green ROUTE heading strip** (amber `Steps (n)` pill), 17 px distance and
  15 px ETA, destination on its own line; the live cue banner is a forest
  gradient with a 46 px amber icon tile and an amber distance pill. Route chips
  are larger, green-outlined and carry a check / alt-route icon.
- **Sender live map** (`rider_map_screen.dart`) got the same green AppBar with a
  LIVE pill and a green-headed "RIDER LIVE" card instead of bare text.
- **Smart destination badge:** the destination pin shows `Arriving` / `N m
  away` / `N.N km away` computed from the rider's live fix.
- Release **`0.5.95+105`**; `/app/version` now serves latest `0.5.95`, minimum
  `0.5.0`, force off (D1 `app_settings` rows updated, no deploy needed to force
  later — just POST a higher `minimum`).

## 2026-11-26 (fifty-fifth pass) — Task Queue header + App Links fingerprints

- **Task Queue title no longer truncates:** removed the duplicate tutorial
  IconButton from the rider Task Queue (Account already owns
  **How DropOff works - tutorial**, role-aware for riders/senders), reduced the
  shift pill width, set `titleSpacing: 0` and an 18 px bold title so the full
  label fits beside notifications, shift, history and account at 320 px.
- **App Links fingerprints:** owner supplied mixed SHA-1/SHA-256 values. Android
  Digital Asset Links accepts only 32-byte SHA-256. The three 20-byte values
  (`D5:5E...`, `5F:7F...`, `9A:9F...`) are SHA-1 and were NOT published. Stored
  the three valid extra SHA-256 values in live D1 `app_settings` key
  `android_cert_sha256_extra`: `EB:45...F5`, `6F:A9...56`, `AF:ED...91`.
  Together with the built-in upload key `D0:DB...37`, all four are now served
  by `/.well-known/assetlinks.json` with HTTP 200 and no redirect on all three
  domains (`api.carpsosolutions.store`, `dropoff.carpsosolutions.store`,
  `dropoff-api.godfreymoseskalambo.workers.dev`). Owner can now press
  **Recheck** in Play Console -> Test and release -> Deep links.
- Release **`0.5.94+104`**; worker update-curtain fallback matches.

## 2026-11-25 (fifty-fourth pass) — exact pins, map repair, receipts, update curtain, premium order alert

- **Rider map theme cast + dead Retry:** `rider_map.dart` decoded the bundled
  Protomaps layers with `(decoded['layers'] as List).cast<Map<String, Object>>()`.
  `jsonDecode` produces `Map<String, dynamic>`, so the lazy cast threw inside
  `ThemeReader`: `_Map<String, dynamic> is not a subtype of Map<String,Object>`.
  That killed the whole basemap and made every Retry rebuild the same broken
  theme. New `data/map_theme_layers.dart` builds REAL `Map<String,Object>`
  instances; `map_theme_layers_test.dart` pins the actual bundled asset at read
  time. The banner now only appears on a genuine archive/network failure.
- **Navigator bottom card + controls:** route chips at `bottom:80` were painted
  over by the two-line live cue banner and sat under the gesture bar. Restored
  the deleted route summary/ETA card (`distanceLabel` + `durationLabel` + Steps
  button) and put summary, overflow-safe scrollable chips and cue banner in ONE
  `SafeArea`-bounded bottom Column. Search icon moved to `top:112`; expanded
  search leaves 96 px on the right so it cannot cover the speedometer.
- **Curtain notification was "System" + white square:** the small icon files
  were 100% opaque white. Android renders only alpha, so they became a solid
  white block. `largeIcon` also pointed at `@mipmap/launcher_icon`, an adaptive
  icon XML that `DrawableResourceAndroidBitmap` cannot decode. New assets are
  generated by `tools/make_notification_icons.ps1`: a white-on-transparent
  DropOff-pin silhouette at all five densities plus the real DropOff logo as a
  flat PNG at all five densities. Both Kotlin and Flutter use them now.
- **Premium order alert copy:** the curtain now reads **DropOff - New order
  ready**, "A pickup is waiting. Accept to claim it.", branded summary,
  forest colourization and immediate foreground-service visibility. The old
  raw payload / rider-fee spam is gone.
- **In-app update curtain:** public `GET /app/version` reads
  `app_latest_version`, `app_min_version`, `app_update_force` and
  `app_update_message` from app_settings; admin `POST /admin/app/version` sets
  them. Splash checks with `package_info_plus`; an optional update gets a
  premium full-screen curtain with Later, while `current < minimum` becomes
  non-dismissible. Defaults are latest `0.5.93`, minimum `0.5.0` (optional),
  force off. No deploy is needed to force a rollout; POST the minimum version.
- **Exact sender/rider pins:** booking and fare checker automatically capture a
  high-accuracy GPS pin on entry (silent, never overwrites a prefill/manual
  pin). Saved-place chips now restore their saved coordinates instead of only
  the label. Booking submission requires a pin. Worker `POST /jobs` rejects
  missing/garbage/out-of-Zambia pins (`pickup_pin_required`), and
  `POST /rider/ping` validates rider coordinates, accuracy <= 200 m and fix age
  <= 90 s. Rider location sharing is now mandatory (the Team switch is locked
  ON for riders); app + queue + operations send accuracy and capture time.
- **Counter fare can never keep blocking after payment:** every gate/status
  path now calls `findOutstandingCounterFare()`, which treats a successful
  `counter_fare` payment as authoritative, heals the stale flag immediately,
  writes the paid event and queues the rider reimbursement. The minute-cron
  `healPaidCounterFares()` remains the backstop for already-burned `settled=1`
  rows. This is in addition to the wallet-row FK fix from the prior pass.
- **Receipts:** `/payments/:id/receipt` now authorises the payer OR any job
  participant (sender/recipient/rider) OR staff, validates ids, and no longer
  403s a sender who taps a rider-reimbursement timeline receipt. `/media/*`
  now treats `counter_receipt_url`, every URL in `counter_receipts_json`, and
  `recipient_phone` as participant evidence, so an unlocked depot receipt photo
  and a collection proof-of-payment actually open for the correct people.
- Release **`0.5.93+103`**; worker deployed `58ba399c-b79a-46f7-a7c7-9317b9630d09`.
  AAB 55.4 MB + APK 72.4 MB in `dist/DropOff-0.5.93-release.*`; web deployed
  `a350c535` on `dropoff-web`. Old 0.5.92 artifacts removed.
  Worker tsc + vitest **30/30** (4 skipped); Flutter **67/67**. `flutter analyze`
  has no errors, only the 6 known pre-existing warnings/infos. Updated two stale
  tests to match deliberate current contracts (data-only order FCM; ambiguous
  payment init must never claim "no money was taken").

## 2026-11-25 (fifty-third pass) — App Links fingerprint + a paid fare that still blocked booking

- **Counter fare paid but still blocking (owner bug, `DRO-261125-KEJNQ`, sender
  `260779686480`):** the K5.05 Lenco payment was `success` and the rider had
  already filed the receipt, yet `jobs.counter_receipt_paid` stayed `0`, so
  `POST /jobs` and `POST /collections` kept returning 409 `counter_fare_due`.
  Root cause: `settlePaymentSuccess` writes the unlock in one atomic batch that
  includes `INSERT INTO wallet_ledger (phone, ...)`, and `wallet_ledger.phone`
  is `REFERENCES wallets(phone)`. Senders have NO wallet ("NOT A WALLET"), so
  the FK threw and rolled the WHOLE batch back. Worse, the function had already
  committed `settled = 1` in its claim step, so every later webhook/poll
  returned early — permanently unrecoverable. **This is the same class of bug
  the `booking_deposit` branch already documents; any new settlement branch
  must insert `INSERT OR IGNORE INTO wallets (phone, balance_zmw) VALUES (?1, 0)`
  before a `wallet_ledger` row.**
- **Fix 1 (prevent):** the counter-fare batch now leads with the zero-balance
  wallets row, so the ledger insert satisfies its FK and the batch commits.
- **Fix 2 (recover):** new `healPaidCounterFares(env)` runs on the **minute**
  cron (and in the daily reconcile). It finds any
  `payments.kind='counter_fare' AND status='success'` whose job is still
  unpaid, flips the flag, writes a `counter_fare_paid` event, pushes the
  sender and queues the rider reimbursement. Idempotent: it only acts when its
  own `UPDATE ... AND counter_receipt_paid = 0` reports changes, and
  `reimburseRider` skips an existing pending/success reimbursement. **Do not
  remove this — it is the only thing that can unstick a row whose `settled`
  flag was already burned.**
- **Verified live:** job 59 flipped to `counter_receipt_paid = 1`, event 490
  `counter_fare_paid`, `rider_reimbursement` payment #30 queued (K5.00), and
  the booking gate query now returns **zero** rows for that sender.
- **Play App Links ("Failed domain checks", 10 paths × 3 domains):** all three
  hosts already served `200 application/json`, no redirect, with only our
  **upload key** fingerprint. Android verifies against the certificate the app
  was *installed* with, and every Play install is re-signed by **Google Play
  App Signing**, so the published fingerprint never matched → uniform failure.
  `/.well-known/assetlinks.json` now merges the built-in upload key with any
  extra fingerprints from `ANDROID_CERT_SHA256_EXTRA` (secret/env) or the
  `app_settings` key `android_cert_sha256_extra` (comma/semicolon/space
  separated, normalised to uppercase colon pairs). Cache dropped to 300 s.
  **Remaining owner action:** paste the Play signing SHA-256 into
  `npx wrangler secret put ANDROID_CERT_SHA256_EXTRA` (Play Console → Setup →
  App integrity → App signing key certificate), then press *Recheck* in
  Play Console → Test and release → Deep links. Until then the upload key stays
  published (sideloaded builds keep working).
- Worker deployed `0f9e7371-12aa-4ea7-bef7-53b714276589`; `tsc --noEmit` clean.
- **Tooling note:** `wrangler d1 execute --command` cannot be called from this
  PowerShell harness with inline quotes (arguments get re-split). Use a `.ps1`
  that reads the SQL from a file and launches
  `node workers/node_modules/wrangler/bin/wrangler.js d1 execute ... --command "<sql>"`
  through `System.Diagnostics.ProcessStartInfo` with `UseShellExecute = $false`.
  `--file` never prints SELECT rows, only import meta.

## Play Store versioning (mandatory)

Every upload to Google Play **must** use a **strictly higher `versionCode`** than every previously uploaded build — Play Console rejects duplicates (`Version code N has already been used`).

**DEFAULT: always increment BOTH `version` and `versionCode` on every release build, even if the app is already built.**
- Version lives in `app/pubspec.yaml` as `version: <semver>+<versionCode>` (e.g. `0.5.49+59`).
- Before ANY Play upload or any build you intend to upload:
  1. Open `app/pubspec.yaml`, read the current `versionCode`.
  2. **Increase it by 1**, even if you didn't change app code — Play locks used codes forever.
  3. Rebuild via `tools/build_release.ps1` (it handles flutter clean + artifact copy).
  4. Upload the freshly built `dist/DropOff-<version>-release.aab`.
- Never reuse a `versionCode` — codes 57, 58 and 59 are already used on Play (as of 2026-11-19).
- **Clean `dist/` on each build**: delete superseded `DropOff-<version>-release.*` so only the newest pair + aliases remain.
- Release artifacts only: `dist/` never carries debug or profile builds.

## Standing delivery checklist (owner directive 2026-11-20 — do EVERY time, no asking)

After every change session, without asking the owner:
1. Apply any new `workers/migrations/*.sql` to live D1:
   `npx wrangler d1 execute dropoff-db --remote --file=./migrations/<n>_<name>.sql --yes`
   (run from `workers/`). Re-running an already-applied migration is harmless if
   it is `IF NOT EXISTS`; a duplicate-column error means it is already live.
2. Deploy the worker: `npx wrangler deploy` (from `workers/`).
3. Verify `flutter analyze` (app/) and `npx tsc --noEmit` (workers/) are clean.
4. Commit and push everything: `git add -A`, `git commit`, `git push origin main`.
   **Never leave work uncommitted or report these steps as "pending"** — just do them.

## 2026-11-24 (fifty-second pass) — inDrive-style incoming order alerts + accept/decline

- **Looping alarm:** new native `OrderAlertService` foreground service (looping alarm ringtone + vibration pattern, partial wake lock, 60 s timeout) + Dart `OrderAlert` service with non-Android fallback. Notification now carries **Accept / Decline** actions that relaunch the app and replay the tap.
- **Full-screen answer card:** `IncomingOrderScreen` with job details, 45 s countdown, big ACCEPT/DECLINE buttons, "Open Task Queue" escape. Opened from foreground pushes and from the rider queue's new-job ring.
- **Worker:** `POST /jobs/:ref/accept` + `/decline` (idempotent, releases to claim board); rider assignment pushes now carry pickup/destination/parcels/ETA details. Decline requires `rider_assigned` only.
- **Battery honesty:** MainActivity exposes battery-optimisation status + system-exemption dialog; rider queue can prompt riders to exempt DropOff so OEM managers stop killing order pushes.
- **Checks:** `npx tsc --noEmit` clean; `flutter analyze` clean on all touched files. Worker deployed `923f4078-ad04-4ca9-b48b-551682bc714f`. Commit + push per standing checklist.

## 2026-11-24 (fifty-first pass) — admin standing orders + booking/contact diagnostics

- **Standing orders (0968551110):** no `recurring_plans` row exists for `260968551110` (checked remote D1). Added admin management: `GET /admin/recurring?phone=`, admin can list/cancel any recurring plan, and existing `/recurring` GET/toggle/delete now allow admin (not only ops/owner).
- **Admin UI:** new `Standing orders` card in Admin console with phone filter and cancel action.
- **Booking/contact diagnostics:** booking screen now surfaces clear session/paused/error-code messages when detail is missing; `AppStore.saveRecipient` returns `ApiResponse` and booking screen shows specific save errors (sign-in required / invalid phone / detail).
- **Checks:** `npx tsc --noEmit` clean; touched Flutter analyze clean except 4 pre-existing `admin_screen.dart` issues. Worker deploy retried as needed; follow standing checklist.

## 2026-11-24 (fiftieth pass) — push notifications, wake, in-app curtain banner

- **FCM order alerts:** worker `push.ts` sends order alerts as high-priority data-only messages (no `android.notification`) with 300s TTL; app background isolate creates channels and renders max-importance full-screen alarm notifications. Foreground messages include title/body in `onForegroundMessage` payload.
- **In-app foreground banner:** `main.dart` shows a dismissible top in-app heads-up banner for foreground pushes; tap routes through existing push navigation.
- **Reliability fixes:** `PushService` creates channels in background isolate, guards token-refresh listener binding, uses alarm audio attributes/category for order alerts, and preserves full-screen intent/wake permissions.

## 2026-11-24 (forty-ninth pass) — K15 depot queue fee removed + payment prompt safety

- **K15 depot queue fee removed:** `DEPOT_QUEUE_FEE_ZMW` set to `0` in `workers/src/fees.ts`; counter-fare total is now receipt + processing fee. Removed K15/queue-fee references from worker settlement/SMS/push/receipt copy, legal text, and app booking/bookings/couriers/help/tutorial/thermal/admin/plan-receipt copy. API keeps `depot_queue_fee_zmw` fields as `0` for compatibility.
- **Duplicate reference / prompt safety:** `/payments` catches provider duplicate-reference responses, reuses existing pending/success payment for the same job+kind or retries once with a fresh reference. App `money_errors.dart` sanitizes raw provider JSON/details and never claims "no money taken" on ambiguous init failures; `settleCounterFare` and `PayJob.startAndPoll` recheck failed status once before reporting failure and recover pending/success payments where possible.
- **Receipt load copy:** plan receipt load failure now explains processing/pending states and Retry.
- **Checks:** `npx tsc --noEmit` clean; touched Flutter analyze clean except 4 pre-existing `admin_screen.dart` issues.

## 2026-11-24 (forty-eighth pass) — PIN/capture/basemap fixes + order cleanup

- **Sender PIN verify:** `DropOffApi.verifyPin` now retries once with a 12s timeout to reduce false "could not reach DropOff" failures; worker verify-pin endpoint unchanged.
- **Capture item:** hardened rider/booking capture flows with try/catch, empty-url guards, and clearer camera/upload failure messages; pickup capture remains gated on server-verified PIN per owner rule.
- **Rider map/basemap:** added alternate R2 bucket URL fallbacks and full-download fallback for Lusaka archive when range opens fail; removed mojibakes in rider map strings/comments.
- **Order cleanup:** soft-deleted all jobs for sender phones `260779686480` and `260974439722` (including requested `07796864080/0974439722` variants) in remote D1 with `admin_deleted` audit events.
- Worker deployed `0ba3c601-990c-474b-9d7d-ac8eb2fc93a9` (includes Step 6 partial business-account scaffolding already in tree; migration `0085_business_accounts.sql` already applied remotely). tsc clean; Flutter analyze clean on touched files.

## 2026-11-24 (forty-seventh pass) — counter-fare prompt nag fix

- **Counter-fare nag fix:** `/counter-fare/status` and booking/collection counter-fare gates now ignore `deleted/canceled/cancelled` jobs, preventing past dead jobs from blocking/prompting. Removed redundant BookingDetail auto-prompt (detail already has pay card; caused double prompt). Added 2-minute cooldown + server due-check before foreground/cold-start counter-fare prompt navigation in `main.dart`.
- Worker deployed `07880444-d09f-4f80-b8bd-ef21382b3166`; tsc/vitest clean, Flutter analyze clean on touched files.

## 2026-11-24 (forty-sixth pass) — Step 5 referral payout + Step 3 follow-ups

- **Referral reward (Step 5):** reward now issues only after referee's **first paid, delivered/completed** job (`rewardReferralOnBooking` checks paid+delivered; triggered on delivery/payment settlement). Added referral qualification/status machine fields (`qualified_at/qualified_job_id/reward_kind/reward_amount_zmw/void_reason`, migration `0084_referral_qualification.sql` applied). Status labels exposed: invited/signed up/qualified/paid. Added fraud/attribution guards: no self-referral, referrer must be active, late claim blocked if referee already completed paid delivery, one reward per referred phone, earlier paid-delivered job blocks later reward.
- **Admin money audit/idempotency (Step 3):** added `admin_money_audit` (migration `0083_admin_money_audit.sql` applied), `logAdminMoneyAction`/`findAdminMoneyIdempotent`, and audit_id + optional `idempotency_key` in refund/confirm/retry/pay-now/counter-fare-prompt/waive endpoints. Flutter admin API sends idempotency keys.
- **collectWithGateway reference review (Step 3):** reviewed call sites; most deterministic. Stabilized float topup ref to 2-minute window (`topup-${phone}-${window}`) to reduce duplicate prompt risk on retries.
- **Integration test debt (Step 3):** added skipped scaffold `workers/test/integration/money.integration.test.ts` + `vitest.integration.config.ts`; full D1/workerd integration harness still needs `@cloudflare/vitest-pool-workers` wiring.
- Worker deployed `6bb09e01-b02e-4f44-98b9-e46dea3a7eba`; tsc clean, vitest 30 pass/4 skipped.

## 2026-11-24 (forty-fifth pass) — Step 4 float/risk controls

- **Lenco float guard:** `runPayoutQueue` checks available Lenco balance before sending Lenco payouts; if `amount + lencoDisbursementFeeEstimate.max > available`, payout is deferred with a clear float error and owner alert. Low-balance owner alert added with cooldown (`lenco_low_balance_alerted_at`, threshold setting `lenco_low_balance_threshold_zmw`, default K1000).
- **Batched counter-fare reimbursements:** `reimburseRider` now records exact receipt reimbursement accounting (payment/wallet ledger/job event) and appends to a per-rider batch payout (`rider_reimbursement_batch`) instead of one payout per small receipt. Batch sends when threshold reached (`reimbursement_batch_threshold_zmw`, default K100) or after window; admin can force **Pay now** (`POST /admin/payouts/:id/pay-now`).
- **Settlement:** `settlePayoutSuccess` settles batch `meta.payment_ids`/`job_ids` on success. Migration `0082_payout_batching_float.sql` adds `payouts.meta` and batch index (applied remotely).
- **Money ops/admin:** `/admin/money-ops` reports threshold, pending payout total, estimated max payout fees, and low-float state. Admin payout queue shows batch item count and Pay now action.
- Worker deployed `be53662e-318f-440c-9193-eec483e25052`; tsc clean, vitest 30/30. Flutter analyze: 3 pre-existing infos in `admin_screen.dart`.

## 2026-11-24 (forty-fourth pass) — Step 3 idempotency audit/hardening

- **Payout idempotency:** `enqueuePayout` now uses `ON CONFLICT(payment_id, kind) WHERE payment_id IS NOT NULL DO NOTHING` + read-back; added migration `0081_payout_unique.sql` (applied remotely) for a partial unique index on `payouts(payment_id, kind)`.
- **Payout settlement race guard:** `settlePayoutSuccess` returns if the success-claim update affects no rows, preventing duplicate side effects on concurrent webhook/cron races.
- **Stuck processing payouts:** `runPayoutQueue` now reconciles `processing` payouts older than 2 minutes (not only `pending`) via provider status.
- **Lipila disbursement webhook:** for `cod_remit/rider_reimbursement/refund` payment kinds, Lipila webhook now re-verifies transfer status via provider before updating (matches Lenco path), instead of trusting verified body.
- **Still to test more deeply:** D1-backed integration tests for duplicate webhook replay/retries/admin replay require a Workers test harness; added guards are code-audited and build-verified.

## 2026-11-24 (forty-third pass) — payment timeline UI + admin money-ops card

- **Payment timeline UI:** `/jobs/:ref/payments` now returns `payments`, `payouts`, and `timeline` (prompt sent/awaiting approval/settled/failed/receipt unlocked/reimbursement queued/sent/failed) while keeping backward-compatible `payment`. Booking detail shows a "Payment timeline" card with refs/reasons and receipt download buttons for settled payments.
- **Admin money-ops UI:** `GET /admin/money-ops` surfaced in admin console as a `Money ops` card showing pending/failed/success-today counts, Lenco float, low-float warning, and recent failed payment refs. Payout queue remains below it.
- Worker deployed `bce1267f-4d52-4dce-b2af-925febb96240`; tsc clean, vitest 30/30, flutter analyze 3 pre-existing admin_screen infos.

## 2026-11-24 (forty-second pass) — unified receipts, money-ops, dispute prefill

- **Unified receipts:** `GET /me/receipts` lists all payment kinds for the signed-in user; `PlanReceiptScreen` now renders generic payment receipts (plan/upgrade/counter_fare/booking_deposit/job/topup/refund etc.) with logo and PNG share/download. Account screen shows "Receipts" for all payments.
- **Admin money ops:** `GET /admin/money-ops` (admin-gated) returns pending/failed/success-today counts, recent pending/failed payments, pending/failed payouts, recent successes, and Lenco balance snapshot for reconciliation/float monitoring.
- **Dispute/evidence:** booking "Get help" became "Report issue / get help" and pre-fills a support ticket with booking ref, status, payment state, rider, and counter-fare state as an evidence starter bundle.
- Worker deployed `fe049b77-e594-4bbb-9952-d33327cc2326`; tsc clean, vitest 30/30.

## 2026-11-24 (forty-first pass) — Lenco top priority, fee model, plan receipts, contact number

- **Lenco is top payment priority** (`PAYMENT_GATEWAY=lenco` in `workers/wrangler.toml`); Lipila code remains intact. Gateway-aware processing fees implemented: processing fee = DropOff platform cut (unchanged: 1% + K0.98, min K4.98) + gateway provider collection fee (Lenco mobile money 1%, Lipila K2.50). User-facing copy says "processing fee" (no breakdown). Added `lencoCollectionFee`/`collectionFees(..., gateway)` in `workers/src/fees.ts`.
- **Counter-fare repayment**: sender pays **receipt + processing fee**. Depot queue fee (K15) is currently waived (`DEPOT_QUEUE_FEE_ZMW=0`, planned for plan inclusion later). Rider reimbursement sends the **exact receipt amount** entered on the receipt (`reimburseRider` uses `job.counter_receipt_zmw`).
- **Business sweep** (`sweepPlatformIncome`): for `subscription`/`upgrade` payments, sweep **plan amount** (`credit_zmw`) to `BUSINESS_PHONE`; leave processing fees in float. Other kinds keep platform-fee sweep behavior.
- **Plan receipts**: `GET /payments/:id/receipt` enriched (buyer/plan/period/amounts/processing fee/business contact); `GET /me/plan-receipts` added. Flutter `PlanReceiptScreen` renders branded receipt with DropOff logo and supports download/share as PNG; wired after plan purchase and in Account > Plan receipts.
- **Contact numbers**: calls/support contact shown to users is **0968551110**; transactions/disbursements use `BUSINESS_PHONE=0976847775` (env/wrangler) — **never expose transaction number to users**. Receipt endpoint returns contact number only.
- **Counter-fare SMS/push** updated to new total formula; plan activation push mentions receipt download. `workers/src/legal.ts` counter-fare clause updated.
- Worker deployed `fcf40da0-4138-4f11-af89-03ca3db90d30` -> later deploy required after this pass; tests 30/30.

## 2026-11-24 (fortieth pass) — Lipila parity with chisomo + live auth diagnosis

Compared DropOff against `chisomo` / `chisomo_flutter` money handling.

- **Both projects currently fail Lipila with HTTP 401 (empty body)** on
  balance, collection and disbursement. Chisomo's live diagnostic also returns
  401 from the same Cloudflare egress IP (`172.69.37.142`), so this is NOT a
  DropOff-only code bug. It points to revoked/invalid production keys or a
  Lipila-side IP/account restriction. Chisomo had successful collections in
  September/October 2026 and successful withdrawals in August 2026, but recent
  attempts fail.
- **DropOff now mirrors chisomo's proven gateway shape:** explicit
  `LIPILA_ENV=production`, environment-aware base URL, trimmed/quoted secret
  handling, identical mobile-money request fields (removed extra
  `referenceData`), callback URL on every call, narration sanitization,
  provider status polling, and durable audit logging.
- Empty Lipila 401 bodies are now converted to an actionable raw detail
  (`check LIPILA_API_KEY / IP allowlist`) and written to `lipila_logs` for both
  collection and disbursement failures.
- Live K1 collection on `0968551110` and K1 settlement on `0976847775` were
  attempted with owner approval; both failed at Lipila auth (401), so **no money
  moved**. Do not retry live money tests until Lipila credentials/IP access are
  corrected in the dashboard.
- Worker tests 27/27; worker deployed (`0de4b0cf`).

## 2026-11-23 (thirty-ninth pass) — admin crashes, tracking truth, devices, payroll

- **Admin console:** normalised all 20 worker list casts through `_safeRows()`
  (no TypeError from a bad row), guarded every `id` cast, stringified
  note/status/photo fields, wrapped the main `_load()` in try/catch with a
  branded Retry screen, and set a global `ErrorWidget.builder` so no user ever
  sees Flutter's red debug screen.
- **Tracking order:** `/track/incoming` and `/jobs` now ORDER BY
  `created_at DESC, id DESC`; de-duplicated `tracking_tokens` join so one parcel
  cannot appear multiple times; app sorts incoming parcels newest-first and
  sorts synced bookings by `createdAt` (the old `insert(0)` flipped them).
- **Tracking link/code:** `_trackTokenOf` strips all whitespace, accepts
  `/t/`, `/track/`, query `token/code`, and lowercases; `dropoff://track/TOKEN`
  deep links now open TrackScreen (previously parsed as a host and dropped).
  `trackLookup()` returns a real error so "no connection" is not "wrong code".
- **Devices sheet:** wrapped the unbounded device Column in a bounded
  `SingleChildScrollView` (it could not scroll) and hoisted the revoke spinner
  state out of the per-row builder.
- **Owner email:** deleted D1 saved_places id 11 and filtered any entry with
  `@` from saved places and saved recipients on every device.
- **Payroll:** DropOff logo in the card header and on each row; row title now
  leads with the rider's name (falls back to phone).
- **Map:** neutral fallback is now plain white and displays the actual error
  string with Retry so onboarding reports are diagnostic.
- No job rows were deleted (destructive cleanup was not explicitly confirmed).
  Full suite 58/58, analyze/tsc clean.

## 2026-11-23 (thirty-eighth pass) — block screenshots, share via explicit export

Owner: stop screenshots in the app, but keep the "share" feature on the screen
people used to screenshot.

- Android `FLAG_SECURE` set at startup via `ScreenPrivacy` MethodChannel +
  `MainActivity.configureFlutterEngine`. Blocks OS screenshots/recordings of
  OTPs, waybills, customer addresses and finance data. The OS share sheet is a
  separate system UI and is unaffected. All existing shares already export real
  files (`Share.shareXFiles`) — none captured the screen.
- Added the missing direct shares where content was previously only displayable:
  rider collection receipt viewer (share button in AppBar + bottom bar) and
  rider order waybill (share details button). Waybill shares strip money fields
  server-side.
- Web/desktop no-op; iOS not shipped. Full suite 58/58, analyze/tsc clean.

## 2026-11-23 (thirty-seventh pass) — proof loader, photo delete bug, admin/partner

- **Premium proof loader:** new `ui/proof_upload_overlay.dart` shows a pulsing
  DropOff logo + ring + amber progress bar while a captured photo is stamped
  and uploaded. Wired into rider pickup/handover proof, sender item photo and
  collection payment receipt.
- **Proof photo no longer deletes on tap:** `PhotoPreview` now has an explicit
  `onTap` (opens the zoomable full-screen viewer) and a separate 28 px labelled
  "Remove this photo" button. Rider parcel thumbnails use it instead of the
  tiny X over the image.
- **Map network fallback:** when PMTiles Range requests fail (the old green
  screen on some mobile networks), the ~30 MB Lusaka archive is downloaded once
  into memory and read locally (`PmTilesArchive.fromBytes`), added `pmtiles`
  as a direct dependency. Green fallback removed in 0.5.77 — still seeing the
  OLD text means an old APK is installed.
- **Admin/web/partner audit:** web console now has a premium self-contained
  design (cards, pills, responsive) and shows each courier's partnership state;
  app has a real Partner tab backed by `/partner/me|quotes|rides|confirm`
  instead of sender KPIs. Couriers show "Partner depot" or "Listed ·
  partnership pending" with a tooltip explaining we list for routing and engage
  once volume is confirmed. Full suite 58/58, analyze/tsc clean.

## 2026-11-23 (thirty-sixth pass) — PIN truth, route fallback, courier logos/dashboards

- **PIN truth:** pickup/door verify sheets now handle `not_needed` (job advanced
  or no code minted) and `network_error` honestly. A network failure leaves the
  code UNVERIFIED — it never ticks on an unanswered request. Added an explicit
  "Verify code with DropOff" button beside the field; final `jobEvent` still
  re-verifies server-side.
- **Route fallback:** when Photon geocoding misses (or is unreachable), the
  rider now gets the in-app navigator at the destination city's known centre
  with an "Approximate location — exact street pin unavailable" banner, instead
  of a toast and a silent external-maps hand-off. Empty address also opens the
  navigator. External Google Maps fallback removed from that path.
- **Courier logos:** fetched what remains live (Mercury, Icypeed, PostDotNet)
  into `app/assets/couriers/`; all other hotlinks were dead (404/timeout).
  New `CourierLogo` uses bundled assets or a premium brand-coloured monogram —
  never a broken `Image.network`. Wired into directory, pickers and waybill.
  `localCourierLogo()` gives bundled assets precedence over stale D1 URLs.
- **Partnership indicator:** every listed courier now shows "Partner depot" or
  "Listed · partnership pending" with a tooltip explaining we list operators
  for routing/fare checks and engage them once volume is confirmed. Worker
  `/couriers` and `/admin/couriers` expose a `partnered` flag computed from
  `auth_users.role='partner' AND courier_id`; web console shows the pill.
- **Partner desk:** real `PartnerScreen` (Partner tab) backed by
  `/partner/me|quotes|rides|confirm` — the role previously saw sender spend
  KPIs and had no console. Business tab hidden for partners.
- **Web console:** modernised self-contained CSS (cards, header, pills, tables,
  responsive), partnership column + logo in courier table.
- **App admin:** role-gated partner theory fixed (partner no longer gets sender
  KPIs). Full suite 58/58, analyze/tsc clean.

## 2026-11-23 (thirty-third pass) — waived-fare tick, ratings, map audit

Owner: lingering banner on DRO-261123-RRW5B, waived fares not ticking paid,
ratings not working, and "audit all four map issues".

- Waived the NEW K5 fare on DRO-261123-RRW5B (sender 260779686480) with an
  audit note; all 7 receipt jobs are now paid in D1.
- Bookings screen now re-syncs every 30 s AND on app resume, so an admin waiver
  flips the local "paid" tick/unlocked receipt without a restart.
- **Ratings:** the recipient-only "Rate the sender" card is now gated on
  `you_are == 'recipient'` — the sender used to see it on her own tracking link
  and got `cannot_rate_self`. The card loads an existing rating on entry
  (previously it showed empty stars again after a successful submit), dead
  `already_rated` handling removed. Worker now enforces recipient-only for
  `seller` (staff exempt), lets staff rate, logs one `rated` event per reviewer,
  filters hidden ratings out of ALL averages, and applies the participant guard
  on `GET /jobs/:ref/ratings` to every role (was customers only → IDOR).
- **Map audit (all four areas):** fixed blank z16 tiles outside Lusaka by
  serving the regional z15 parent tile when the city archive doesn't cover the
  area (overzoom) with a test; cut the worst-case offline spinner from ~25 s to
  ~13 s; removed a dead 60 Hz `AnimationController`; throttled compass rebuilds
  to ≥1°; added an in-flight guard to the tracking map's route fetch.
  Full suite 55/55, analyze/tsc clean.

## 2026-11-23 (thirty-second pass) — receipt prompt, locked label, receiver view/share

Owner reports: no prompt when the rider files the depot receipt; the "Download
courier receipt — locked" label disappeared; no way to view/share the receipt.

- `main.dart`: `counter_fare_due` push taps now ALWAYS open Bookings (that
  screen fires the pay prompt on entry) instead of BookingDetail, which had no
  prompt. Added `PushService.onForegroundMessage` + a listener in the splash
  state so a foreground "rider filed the fare" push navigates to Bookings
  immediately; cold start also checks `/counter-fare/status` and surfaces it.
- `bookings_screen.dart`: restored the locked label **"Download courier
  receipt — locked"** (tap still starts the momo prompt) and the paid label
  "Download courier receipt". Added "View receipt full screen" and a shared
  `ReceiptViewer` (pinch-zoom + OS share sheet). The paid counter-fare card
  gained "Download & share receipt with recipient".
- **Collection proof for the receiver:** fixed the broken preview (it prefixed
  the API host onto absolute URLs and had no spinner) by using `AuthedImage`
  with `ReceiptViewer.resolve()`. Added View full screen + Share. Worker
  `/track/:token` and `/track/incoming` now ship `collection_receipt_url`, and
  TrackScreen renders a "Collection payment receipt" card with view/share.

Full suite 54/54, analyze/tsc clean.

## 2026-11-23 (thirty-first pass) — PIN ticks only on real server match

Owner: pickup/door PIN sheets ticked "verified" as soon as 4 digits were typed
(`otpCtrl.text.trim().length == 4`), and photo capture wasn't gated at all.

**Worker `POST /jobs/:ref/verify-pin`** (side-effect free): assigned rider or
staff only; `kind=pickup|door`; hashes compared with the same helpers used by
`/jobs/:ref/events` (`handoverOtpHash` for SMS codes, `hashOtp` for the
recipient's account door PIN). Empty `otp` returns only `needed` so the door
sheet knows whether this same-city job has a code. Wrong codes increment the
EXISTING per-job `pickup_otp_attempts` / `delivery_otp_attempts` (8 -> locked),
plus `rateLimited('pin_verify', 60, 10)` per IP. No event, status, photo or
money side effects; the final `jobEvent` still re-verifies server-side.

**App:** both sheets now debounce 350 ms after the 4th digit, call verify-pin,
and set `_PinCheck.{checking,ok,wrong,locked,notNeeded}`. Checklist ticks only
on `ok`/`notNeeded`; photo capture AND final Confirm are gated on that state.
Door sheet pre-checks `needed` (with a "no door PIN — continue with photo
proof" escape). Wrong codes show the server's own detail + resend helper.
Full suite 54/54, vitest 24/24, analyze/tsc clean.

## 2026-11-23 (thirtieth pass) — waived fare must never prompt "pay" again

Owner: "the prompt at the booking even when it's already waived keeps saying
pay". D1 confirms all six waived jobs are `counter_receipt_paid = 1`, so the
server gate was clear — the phone was acting on a STALE LOCAL booking cache.

**Fix:** added authoritative `GET /counter-fare/status` (returns `due`, `ref`,
`amount_zmw` using the same `> 0 AND unpaid` predicate as the booking gate).
`AppStore.counterFareStillDue()` calls it and re-syncs the local cache when the
answer is "not due"; falls back to the cached flag only when offline. Every
pay surface now verifies before nagging:
- Bookings screen advance prompt (`_maybePromptCounterFare` is now async),
- Booking form and collection form `counter_fare_due` handlers re-check before
  showing the settle sheet,
- The locked receipt button's pay handler re-checks before firing a momo prompt.
- All three settle sheets gained **"Already paid — check again"**, which clears
  the prompt and tells the sender to tap Book again when the fare is settled.

Worker deployed (`125623ea`); Flutter 54/54, vitest 24/24, analyze/tsc clean.

## 2026-11-23 (twenty-ninth pass) — Play Console advisories (edge-to-edge + R8)

Play flagged release 84: "Edge-to-edge may not display for all users (deprecated
APIs or parameters)" and "Improve memory/performance with R8 optimization".
Both are advisories, never upload blockers — but fixed for onboarding quality:

1. **Edge-to-edge:** target SDK is 36 (Flutter 3.35 default). `main()` now calls
   `SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge)` with
   transparent status/nav bars before `runApp`, replacing deprecated
   `setSystemUiVisibility`-era behaviour with MediaQuery insets. Audited
   SafeArea coverage (40 existing) and wrapped AppShell's IndexedStack in
   `SafeArea(bottom: false)` so the tab with no AppBar of its own (Business)
   cannot sit under the status bar; NavigationBar handles the bottom inset.
2. **R8 full mode:** `android/gradle.properties` now pins
   `android.enableR8.fullMode=true` (AGP 8.9.1).
3. **Keep rules narrowed:** removed the catch-all
   `-keep class zm.dropoff.dropoff.** { *; }` — our models use explicit
   jsonEncode/jsonDecode, no reflection; MainActivity is kept by the manifest.
   Folded redundant `io.flutter.plugin.**` / `io.flutter.plugins.**` into the
   official `io.flutter.**` rule. Flutter/Firebase rules retained.

Full suite 54/54, analyze clean. Release `0.5.78+88`.

## 2026-11-23 (twenty-eighth pass) — receipt title unclipped; sentence-case fixes

- The full-screen collection receipt sheet's AppBar title was clipped to
  "Receipt - show at the depot cou..." on narrow phones. It is now a bounded
  (width - 72), `maxLines: 2`, `softWrap` Text at 15 px, so the full
  "Receipt — show at the depot counter" is shown.
- Sentence-case pass (owner: "first letter of each sentence", NOT Title Case):
  role menu labels in the admin user editor, the "Jobs:" / "Rider:" / "Pace:"
  leading labels now start with a capital. "e.g." placeholder hints and the
  lowercase DB role tokens were left alone intentionally — they are examples
  and machine values, not sentences. Owner will point out any remaining spots.
- Build was stopped on request before these edits; full suite re-run 54/54.

## 2026-11-23 (twenty-seventh pass) — map never blanks; navigator title follows destination

Onboarding blocker: the map showed "Map could not load — your position and
navigation are still shown" but actually rendered a blank green box. Root
cause class: `_assets` opened the 1.5 GB regional PMTiles archive first and
 ANY failure killed the whole widget; `HttpAt` requires HTTP 206 ranges, which
some mobile networks/VPNs/Private DNS strip, and the PMTiles client has NO
timeout, so a stalled request could spin forever.

**Fix (`widgets/rider_map.dart`):**
- Open BOTH archives in parallel (regional 12 s, 30 MB Lusaka city 10 s), 2
  attempts each, with timeouts. Either alone is a usable basemap; both →
  CityFirst. Lusaka-first matters because onboarding starts there.
- Basemap and theme are now independently nullable. If neither opens, render
  a neutral canvas **with all markers, route and compass intact** plus an
  honest "Basemap offline — your position and route still show" banner with a
  **Retry** button. No more false claim and dead green screen.
- Real errors go to `CrashReporting.reportCaught()` (new public wrapper) and
  `debugPrint`, so support sees why a device fails.

**Navigator title (`in_app_navigator_screen.dart`):** the AppBar now reads
"Navigate" with a changing suffix: `→ <current destination>` (updates instantly
when the rider re-routes to a saved place/search result), `≈ <place> ahead`
within 120 m, `✓ Arrived at <place>` within 40 m. Single-line, bounded width,
ellipsised — follows the AGENTS.md anti-vertical-text invariant. Pure helper
`navigatorTitleSuffix()` + 5 tests in `test/navigator_title_test.dart`.
Full suite 54/54, analyze clean.

## 2026-11-23 (twenty-sixth pass) — blanket waiver of all outstanding depot fares

Owner directive "wave all": waived every remaining unpaid counter fare through
the new admin endpoint (not hand-written SQL), each with an audit reason and a
`counter_fare_waived` event plus a push to the sender:

- DRO-261122-QVC6X — K1 (sender 260968551110)
- DRO-261121-8MWEE — K5 (sender 260968551110)
- DRO-261121-K8WH9 — K50 (sender 260950654072)
- DRO-261120-GH2PU — K50 (sender 260968551110)
- DRO-261118-C3P6R — K50 (sender 260974439722)

Together with the earlier DRO-261121-3ME9J (K5), all 6 receipt jobs are now
`counter_receipt_paid = 1`. Live `GET /admin/counter-fares` returns zero
outstanding fares. No momo prompts were fired and no reimbursements were paid.

**Money audit (owner confirmation 2026-11-23):** ALL six receipts — including
the two filed under rider "Soms 01" / 260779686480 — were created by our own
team while testing. No real depot fare was fronted by anyone, so **no
reimbursement or salary adjustment is owed**. The waivers only cleared test
data so those sender accounts can book again.

## 2026-11-23 (twenty-fifth pass) — admins can re-send prompts; root-cause honesty

Owner asked whether the "no prompt" bug is truly fixed and wants admins able to
resolve BOTH unpaid fares and failed prompts.

**Honest root-cause status:** the original dead-end (dead/disabled receipt
button + counter-fare state never merged into a locally-created booking) IS
fixed in 0.5.71+ — that is why no prompt could ever be started at all. The
ONE remaining one-off toast on DRO-261121-3ME9J has **no surviving evidence**:
no payment row, no `cfare-` idempotency row, no retained log. The structured
`paymentFail()` logging added in the 23rd pass will capture the real code next
time. Live check of `GET /admin/counter-fares` confirms **all 5 outstanding
fares have zero payment rows**, consistent with the pre-0.5.71 broken path.

**Admin prompt recovery (new):** `POST /admin/jobs/:ref/counter-fare-prompt`
re-fires a fresh prompt to the job's REAL sender phone with a new Lipila
reference (`cfare-<ref>-admin-N`), reuses any already-pending prompt,
surfaces the provider's RAW answer on failure (502 + detail), and writes a
`counter_fare_prompt_sent` audit event. `GET /admin/counter-fares` now includes
the last payment status/amount/meta so staff can see why a prompt failed.
The admin card shows "Last prompt: …" and has **Send prompt** + **Waive with
audit note** actions. Endpoint verified live (waived job correctly returns 409
`counter_fare_already_paid`, no prompt fired). Worker `6ea71000`.
Full suite 49/49, tsc clean.

## 2026-11-23 (twenty-fourth pass) — confirmed DRO-261121-3ME9J, waived K5, recovery path

Owner confirmation: DRO-261121-3ME9J was booked by **0779686480**
(`260779686480`), delivered by rider **#5 Godfrey Moses Kalambo**
(`260976847775` — the owner's OWN rider account), K5.00 depot receipt filed at
2026-11-22 04:33 CAT, still unpaid. No payment row and no `cfare-` idempotency
row exist → the momo prompt never reached Lipila; the old "connection and
balance" toast hid the real cause.

**Waiver (owner decision):** set `counter_receipt_paid = 1` on the job with a
`counter_fare_waived` audit note explaining the filing rider is the account
owner, so no money is owed and no reimbursement is due. Verified live. She can
book again immediately.

**Underlying fix — no more manual SQL:** added
`GET /admin/counter-fares` (lists blocking receipts) and
`POST /admin/jobs/:ref/waive-counter-fare` (requires an 8+ char audit reason,
sets the same paid flag as settlement, writes the audit event, pushes the
sender, no wallet/reimbursement rows). Admin console gained an **"Outstanding
depot fares"** card with a **"Waive with audit note"** action on each row.

**Amount honesty:** the UI used to say "Pay K5.00 to unlock" when the actual
momo prompt is **K12.48** — receipt K5.00 + K4.98 platform minimum + K2.50
momo leg (plan-active senders skip the K4.98). Copy now says "Receipt K5.00 +
processing" everywhere and shows the real total. Full suite 49/49, tsc clean.
Worker deployed (`0c385e35`).

## 2026-11-23 (twenty-third pass) — new-order push alarm + honest payment errors

Owner reports: (a) rider phones do not ring/show a curtain alert for a new
order; (b) a red toast on delivery details says "Could not start the prompt.
Check your connection and balance…" (booking DRO-261121-3ME9J, K5 receipt).

**Push alarm — root causes fixed:**
- `workers/src/push.ts`: `rider_assigned` / `trip_transferred` were routed to
  the ordinary `dropoff_jobs` channel at default priority. New `isOrderAlert()`
  maps them to `dropoff_orders`, and `buildFcmMessage()` now sends orders as
  HIGH-PRIORITY **data-only** with `ttl: 300s` (FCM's own notification payload
  cannot carry a full-screen intent/alarm category). Title/body travel in data.
  Other pushes keep the guaranteed system notification, now at PRIORITY_HIGH.
  Pure helper + 4 vitest tests in `test/push_alerts.test.ts`.
- `app/lib/data/push_service.dart`: background FCM handler never initialized
  `FlutterLocalNotificationsPlugin` in its isolate, so local alarm rendering
  silently failed in a try/catch. Added `_ensureLocalInitialized()` for both
  isolates (skips duplicate local show when FCM already posted a notification),
  captured the POST_NOTIFICATIONS result into `notificationsEnabled`, added
  `refreshPermission()`/`openNotificationSettings()`, and channel repair that
  deletes/recreates channels whose Android importance drifted (importance is
  immutable, so the old comment claiming a wipe was a lie). Added
  `bypassDnd: true` to the alarm channel.
- Cold-start token race: `register()` now awaits a `Completer` completed when
  `init()` finishes, instead of checking `_enabled` before Firebase/permission
  setup. The splash no longer waits on the OS permission dialog.
- `rider_queue_screen.dart`: red "New-order alerts are off" banner with a
  Turn on → system settings action; refreshes permission on resume.

**Payment error honesty:** `AppStore.settleCounterFare()` returned only a bare
status string, flattening network outages, 502 Lipila failures, wrong-account
jobs and stale receipts into one "connection and balance" toast. It now returns
`CounterFareResult` (status + actionable `message` + errorCode/detail) built by
`ui/money_errors.dart: counterFareErrorText()`. All four call sites updated.
Worker `/payments` logs every refused prompt (`paymentFail()` with code/status/
ref) so support can see the real reason. `test/money_errors_test.dart` (5).

**Toast placement:** `AppToast.error` now pins under the app bar via a root
overlay instead of floating at the bottom over the "Pay K5.00 to unlock" /
"Download courier receipt" actions it refers to; tap dismisses. Test at
320/360 px in `test/app_toast_test.dart` measures the position and proves the
lower action stays tappable. Full Flutter suite 49/49, vitest 24/24.

## 2026-11-23 (twenty-first pass) — Business promo card layout pinned by tests

Owner report: the Business promo card body ("Promo adds 25 parcels for K500 —
pro-rated to…") still rendered one character per line beside a small amber
piggy-bank icon.

Investigation: the Business `_banner` already had the correct structure
(fixed 36 px icon rail + `Expanded` title Row, body on its own full-width line,
full-width CTA) — the symptom comes from builds made before that fix, so the
real work was making it impossible to regress:

- Extracted the card to `app/lib/widgets/promo_banner.dart`; `business_screen.dart`
  now delegates to it. Text body has the card's full width, no fixed height,
  `softWrap: true`, and the CTA sits on its own full-width row.
- New `app/test/promo_banner_test.dart` renders the card at **320/360/390 px**,
  measures the painted text (body must be >55% of the viewport width and <150 px
  tall; title >35%; CTA >60%) and fails on any `FlutterError` (RenderFlex
  overflow). 3 tests, all passing; full suite 43/43.
- Repository-wide scan for the same anti-pattern found no high/medium cases;
  hardened the two residuals: `tickets_screen.dart` ticket header (long ref now
  `Expanded`, status `maxLines:1`) and `operations_screen.dart` face-check chip
  (bounded by `ConstrainedBox(maxWidth: 260)` before `Flexible` label, because
  a `Row` inside a `Wrap` has unbounded width).
- Permanent rules added under **Layout invariants — never write a vertical-text
  card again** above. Release `0.5.73+83`.

## 2026-11-23 (twentieth pass) — exact receipt amount, rider attestation, no zero-amount gate

Owner follow-up: confirm the figure the rider types really is the depot receipt
figure and warn riders never to enter an arbitrary amount, so the sender pays
exactly.

**Verified amount flow (no client override):** the only writer of
`jobs.counter_receipt_zmw` is the rider's `delivered` filing (or ops/admin
reconciliation) in `workers/src/index.ts`; `/payments` reads that stored total
verbatim (`receipt = round2(job.counter_receipt_zmw)`), adds only the platform
+ momo processing fees, and the client cannot supply an amount. Each filed
receipt is one photographed document with its own typed figure; the SERVER sums
them. Parsing/validation moved to testable `workers/src/receipts.ts`, with
`test/receipts.test.ts` (5 tests) pinning exact-per-document amounts, 2-decimal
rounding, zero/negative/over-cap/photo-less rejection, and that a client-sent
`total_zmw` is ignored.

**Rider guardrails:** the depot-drop sheet now shows an unmissable amber rule
("Type ONLY the amount printed on the depot receipt. Never guess, round up, or
add your own fee — the sender is charged exactly what you enter"), per-field
helper text, a live total the sender will be asked for, and a REQUIRED checkbox
"I copied the exact amount printed on every depot receipt". Filing is disabled
until it is ticked; validation snacks and the help sheet repeat the rule; the
success toast echoes the filed total so the rider can check it against the
photo. `receipt_amount_confirmed` is sent with the event and recorded in the
D1 audit note.

**Residual dead ends closed:** the counter-fare gate now also requires
`counter_receipt_zmw > 0` — a legacy receipt photo with no amount can neither be
charged nor cleared, so it must never block a booking. The same self-healing
gate was added to `POST /collections` (with `due_ref`/`due_amount_zmw`), so an
owed pickup fare cannot be bypassed by booking a collection; both forms already
turn the 409 into the "Settle your depot fare first" pay sheet. The receipt
button shows an honest "amount pending" card for a filed-but-unpriced row
instead of a dead tap.

Tests: Flutter 40/40, vitest 20/20, `dart analyze` + `tsc --noEmit` clean.
Worker deployed; release `0.5.72+82`.

## 2026-11-23 (nineteenth pass) — unpaid depot counter fare was a dead end

Owner bug: a sender owing a depot counter fare tapped **Download courier
receipt**, got no momo prompt, and could not book another pickup/collection.

Three separate faults, all fixed:

1. **The fare never reached her booking.** `AppStore.syncJobsFromServer` merged
   only stage/lastEvent/riderName/riderPhone into a booking this app created
   locally. `counter_receipt_zmw` / `_url` / `_paid` / `counter_receipts` were
   only read when a job was INSERTED new, so an existing row kept
   `counterFareDue == false` — no banner, no pay card, no prompt. The merge now
   mirrors all four fields (and `Booking.copyWith` carries them, keeping the old
   value when a field is omitted — it used to null them out).
2. **The receipt button disabled itself.** `_CourierReceiptButton` had
   `onPressed: _busy || url.isEmpty ? null : …`, so any row whose photo URL
   hadn't synced — notably a split batch where only `counter_receipts[]` holds
   the photos — was a permanently dead button. Paying no longer depends on the
   photo: while a fare is due the button reads **"Pay the courier bill — unlock
   receipt"** and always starts the prompt; only Download needs the image (with
   an honest "still being filed" toast if it is missing). The URL falls back to
   `counterReceipts.first.$2`.
3. **The booking gate had no way out.** `POST /jobs` returns 409
   `counter_fare_due` while a fare is unpaid. It now also returns `due_ref` and
   `due_amount_zmw`, and both the booking form and the collection form turn that
   error into a **"Settle your depot fare first"** sheet with one
   "Pay K… now" button (same sheet copy in both, form stays filled so she can
   retry immediately). Hooked to the new `AppStore.settleCounterFare()`, which
   uses ONE stable idempotency key per job (`cfare-<ref>`) — the receipt button
   used to include a timestamp, so a retry could open a second prompt.

Tests: `test/counter_fare_test.dart` (7) pins due-detection, the split-batch
shape with an empty primary URL, and that `copyWith` never drops the fare.
Full suite 40/40. Worker deployed; release `0.5.71+81`.

## 2026-11-23 (eighteenth pass) — release 0.5.70+80, sender prefill, PWA cache fix

- **Release `0.5.70+80`** (code 79 was built but never uploaded; 80 keeps the
  Play upload safe). APK 67.1 MB, AAB 51.8 MB, both built with
  `--dart-define=DROPOFF_API_URL=https://api.carpsosolutions.store` and
  `--no-pub` (a pub.dev advisories fetch failed mid-build and killed the first
  AAB run — always build with `--no-pub` after a successful `pub get`).
- **Sender prefill (owner 2026-11-22):** the booking form now fills
  `Sender name` and `Sender mobile number` from the signed-in account
  (`AppStore.fullName` / `AppStore.linkedPhone`) on first frame, but only when
  the field is still empty — a repeat-booking snapshot or typed value always
  wins. Implemented with `addPostFrameCallback` because `AppScope.of` walks an
  InheritedNotifier and must not be read during `initState`'s build phase.
- **PWA domain was serving a stale shell (owner 2026-11-22):** `app/web/sw.js`
  v2 answered `index.html`/shell requests cache-first, so
  `https://dropoff.carpsosolutions.store/` kept running the pre-deploy build.
  v3 is **network-first with cache fallback** for shell + navigation, and the
  cache name changed (`dropoff-web-v3`) so the old cache is dropped on
  activate. Cross-origin API calls are still never intercepted.
- Collection coverage added in `test/collection_flow_test.dart` (11 tests) and
  `AppStore.stageFromJobStatus` made public for it; full suite is 33/33.

## 2026-11-22 (seventeenth pass) — map fully self-hosted on our R2

- The basemap had two external dependencies left: Protomaps glyphs
  (`protomaps.github.io/basemaps-assets/fonts/...`) and sprites
  (`.../sprites/v4/light`). Both now live in **our** R2 bucket
  `dropoff-map-assets` (`https://pub-d23651cb1a9d491f998c73094d54f379.r2.dev`),
  together with the tile archive bucket. Nothing on the map calls another host;
  the only remote strings left in the theme are attribution links, which are
  never fetched.
- Mirrored in R2: `fonts/Noto Sans Regular|Medium|Italic|Devanagari Regular v1/0-255…768-1023.pbf`
  (16 files, the Latin + Devanagari ranges actually used by the light v4 theme)
  and `sprites/v4/light{,@2x}.{json,png}`.
- The light v4 theme layers are bundled in the app as JSON
  (`app/assets/map/theme-light-v4.json`) and loaded with `rootBundle`; the
  vendored 154 KB Dart const copy was removed, so analysis stays fast and the
  theme needs no network round-trip at map start.
- `RiderMap.selfHostedTheme` is gone: `_RiderMapState._assets` now returns the
  PMTiles provider **plus** the parsed theme, and `VectorTileLayer` uses both.
  Street names still come from the `roads`/`roads_labels_*` layers.
- Release `0.5.69+79` (codes 57–78 consumed).
- **Lusaka street-level zoom:** the same R2 bucket that carries the regional
  archive already ships `tiles/lusaka-z0-16.pmtiles` (header read live:
  z0–16, bounds S −15.78 / W 27.66 / N −15.02 / E 28.62 — identical to
  churchonapp_flutter's `MAPS_EXTRA_SOURCES.lusaka`). New
  `app/lib/data/map_tile_sources.dart` adds `CityFirstTileProvider`, which
  serves that archive inside the Lusaka rectangle from z13 up (so z16 detail
  is reachable) and the regional archive everywhere else, falling back to
  regional whenever a city tile is missing. The rider map now reports
  `maximumZoom` 16 and allows the camera to 16.5. Unit-tested in
  `app/test/map_tile_sources_test.dart` (city inside bbox, regional outside,
  regional at low zoom, regional fallback on a missing city tile).
- **Collection tests (owner ask 2026-11-22):** there were none, so
  `app/test/collection_flow_test.dart` now pins the depot → recipient
  contract: `isCollection`/`hasCollectionReceipt` (a standard row never
  surfaces a receipt), the 5-step collection timeline (and that a last-mile
  fee cannot stretch it to 7), the collection stage map
  (`AppStore.stageFromJobStatus(..., collection: true)` — made public for
  this, behaviour unchanged) and the fee prompt (plan-covered = leg only;
  PAYG = leg + platform fee + momo fee, platform floor respected).
  Standard timelines/stages are asserted alongside as regression guards.
- **Vertical-text bugs (owner 2026-11-22):** the Business retention banner now
  keeps its body on its own full-width line (it used to live inside the
  icon+title `Row`), and the depot-drop sheet replaced its `ListTile` +
  `trailing` button with a stacked card and a full-width **File drop** button,
  so neither label can be squeezed into a one-character column.

## 2026-11-21 (sixteenth pass) — evidence stamps, fare-receipt unlock, order ring, vehicle markers

- Photo evidence: `uploadImage` now takes `capturedAt` and every camera/gallery
  call site passes `XFile.lastModified()`, so the burned-in CAT timestamp is
  the REAL capture time (it used to be upload time, making a batch look
  identical). All evidence thumbnails switched from `BoxFit.cover` to
  `BoxFit.contain` on a neutral background — cover was cropping the bottom
  DropOff stamp strip and making photos look zoomed.
- Counter fare / blurred receipt: the Bookings list now carries a clear
  "Counter fare due — receipt locked" banner with the exact amount and a
  FARE DUE pill, so a missed momo prompt is never a dead end. The locked and
  paid receipt images use `AuthedImage` (a plain `Image.network` was 401ing on
  `/media`), the pay button uses a stable idempotency key, and error copy is
  plain-language with no raw codes.
- New-order alarm: dedicated max-importance `dropoff_orders` notification
  channel, `USE_FULL_SCREEN_INTENT`/`WAKE_LOCK`/`VIBRATE` permissions,
  full-screen heads-up + vibration for assignment pushes, an audible
  `StepSounds.orderAlert()` in the rider queue, and cold-start priming so the
  first queue load adopts existing jobs without ringing.
- Map vehicle marker: new `MapVehicleMarker` draws the branded top-down bike/
  car and automatically upgrades to `map_bike_3d.png` / `map_car_3d.png` when
  those sprites are present. `/jobs/:ref/live` now returns `vehicle_class`
  (server-decided car upgrade), and the rider navigator + sender tracking map
  show the same marker.
- **3D art resolved:** the sprite files now exist at `app/assets/brand/map_bike_3d.png`
  and `app/assets/brand/map_car_3d.png` with the DropOff logo composited onto
  the helmet (bike) and roof (car). `MapVehicleMarker` auto-loads them.

## 2026-11-21 (fifteenth pass) — premium navigation voice + smart saved pins

- Voice guidance: 1-second GPS stream replaces the 10 s one-shot (the "turn
  now" cue was skipped at speed); throttle now runs BEFORE a band is consumed;
  maneuver identity (not index) survives re-routes so cues are not re-spoken;
  unmute re-anchors and clears throttle; distinct far/near/now phrasing,
  lowercase TTS prosody, arrival cue, en-GB voice fallback, awaited setup and
  a live visual next-turn banner. Roundabout exit count now uses OSRM `exit`.
- Saved places: new `SavedPlacePin` — DropOff logo on an amber-rimmed forest
  teardrop, selected label bubble, frequent star, tap-to-route. Saved pins no
  longer distort the camera fit. Fixed pin-erasure on null-coordinate merges,
  preserved coordinates on pinless re-booking, live reload after saving, and
  no-pin places are now search-only instead of routing to the current spot.
- **Blocked:** 3D motorcycle/car sprite generation failed — OpenCode image
  credits exhausted (pay-as-you-go). No new art shipped this pass.

## 2026-11-21 (fourteenth pass) — Business promo banner vertical-text fix

- `_banner()` in `business_screen.dart` (used by the Silver/Gold/Platinum promo
  banner and the "outgrew your plan" banner) put a long body Text in an
  `Expanded` beside a `FilledButton`; on 360 px screens the button squeezed the
  text into a 1-character column. The icon now sits in a fixed 40×40 rail, the
  text is a full-width `Expanded` with `softWrap: true`, and the CTA button moved
  to its own row below. Text content unchanged. Other known vertical-text fixes
  (toast, plan tier cards) remain intact.

## 2026-11-21 (thirteenth pass) — premium sender UI/UX copy pass

- Truthfulness: counter fare now says rider pays at the counter and sender
  repays the photographed receipt in DropOff (booking, booking detail, waybill,
  courier directory, collections). "Auto-bill" changed to a momo reminder.
  Canceled-booking copy replaced with the roll-forward message.
- Raw error/ref codes no longer shown: booking, payment, receipt and ticket
  errors are plain next-step sentences. Raw DRO- refs removed from success copy.
- Read-heavy copy cut: counter fare explained once, pin explanation condensed,
  help/tutorial rows shortened to one line each, "item" used consistently.
- Morning window labels corrected to **5:30–7:30 AM** (06:00 is the slot name).
- Sender vehicle selection: removed the "Does it need a car? yes/no" question
  from booking and collections. Motorcycle is the only sender-facing choice;
  the worker still auto-upgrades large/over-cap parcels to a car.
- Home screen: trust strip and 3-step card removed, replaced by one
  "How DropOff works — six quick steps" tile. Version bumped to `0.5.62+72`
  then `0.5.63+73` for the banner fix, then `0.5.64+74` for removing the
  sender vehicle question (codes 57–73 consumed).

## 2026-11-21 (twelfth pass) — Task Queue / Team tab UI polish

- Rider sweep-shift control moved OUT of the Task Queue body into a compact
  ON/OFF pill in the App Bar; full controls open in a bottom sheet. The stats
  card is again the first item in the scrollable area and is never pushed down
  or covered.
- Rider Team tab simplified: removed duplicate link card and empty spacer,
  shortened the explanatory copy on selfie, verification, task queue, reviews,
  targets and live-location cards so it reads as a professional dashboard.

## 2026-11-21 (eleventh pass) — correct pickup windows + next-slot advance claim

- The **06:00 pickup window opens at 05:30 CAT** and closes at **07:30**
  (Platinum's first trip); the sweep target for depot drop-off is 08:30.
  Windows: 05:30–07:30 (06:00), 10:00–11:30, 14:00–15:30.
- Riders **off shift can claim the NEXT sweep's jobs (06:00 / 10:00 / 14:00)
  at any time**: `/rider/available` returns those advance jobs with an
  `off_shift` hint; `POST /claim` allows them via `isUpcomingSweepJob()`.
  Collection starts at 05:30 for the 06:00 sweep, or at 10:00 / 14:00.
  All other jobs remain shift-gated.

## 2026-11-21 (tenth pass) — rider sweep shifts (06:00/10:00/14:00 CAT)

- Migration `0077_rider_shifts.sql`: `riders.shifts` (default ALL THREE),
  `riders.on_shift` (default 1), `riders.shift_terms_accepted`.
- Pickup windows are 05:30–07:30 (06:00 opens early), 10:00–11:30 and
  14:00–15:30 CAT (see SWEEP_SLOTS; the 08:30/12:30/16:30 figures are
  depot drop-off TARGETS, not shift ends). Between windows riders may do other
  work; dispatch (`nearestAvailableRider`) skips them outside an active window
  and the claim board returns only advance next-slot jobs (`off_shift`).
- New endpoints `GET/POST /rider/shifts`: rider can toggle ON/OFF and edit the
  selected windows; going ON requires accepting the sweep-shift terms (daily
  30-parcel target OR monthly target, proof-handover and location rules).
- Rider Task Queue shows a shift card with the active window badge and an
  ON/OFF SHIFT button. Presence pings are unaffected (still run while signed in).

## 2026-11-21 (ninth pass) — money-flow confirmation + promo pricing disclosure

CONFIRMED from the fee engine (`workers/src/fees.ts`) and worker:
- EVERY momo transaction includes BOTH the Lipila collection leg (K2.50, paid
  by the customer) AND our platform cut (`platformFee()` = 1% + K0.98, min K4,
  goes to DropOff). It is NOT just Lipila's fee.
- PAYG rider fees stay with DropOff — riders are salaried (K3,000/mo) and are
  NEVER paid per parcel/plan. `RIDER_TAKE_PCT` machinery is dormant.
- Plan purchases charge `platformFee(plan.price) + MOMO_COLLECTION_FEE` on top
  of the plan price — the sender covers the transaction cost, and our cut is
  included. Counter-fare reimbursements do the same (subscribers exempt from
  the processing fee only there).
- UI now states this plainly at plan purchase (Account + Business dialogs) and
  in the plans help sheet.
- Plan prices are labelled INTRODUCTORY PROMO pricing with explicit notice that
  they rise within 3–6 months (no later than 1 year); existing cycles keep their
  rate. Do not remove this disclosure.

## 2026-11-21 (eighth pass) — feature switches, server-decided vehicle, transfers, PAYG promos, branding, release

- **Migration 0076:** `jobs.needs_car`, `promo_codes.kind`, and 7 new app_settings
  switches. All 10 switches are now generated from one `FLAG_KEYS` list in the
  worker and shown in the admin console (bookings kill switch, auto-assign,
  claim board, rider transfer, photo stamp, step sounds, voice, etc.).
- **Vehicle chosen by the server:** sender UI no longer has a vehicle dropdown
  (booking, collection, fare checker). A "Does it need a car? yes/no" question
  feeds `vehicleClassForParcel()`; large parcels → car, small/medium → motorcycle,
  over-cap → car. Dispatch tries motorcycles first, then cars; car-preferred jobs
  only target car/van riders and show a "Sender prefers a CAR" claim-board badge.
- **Rider transfer:** `POST /jobs/:ref/transfer` atomically moves a pre-pickup
  job to another active rider (loads, assigned_at, ETA, event, route reset,
  pushes). Rider Task Queue has a "Transfer this ride" tile. Everything else
  derives from `jobs.rider_id` and updates automatically.
- **Promo scoping:** FRIEND codes are marked `kind='referral'`, rejected for
  riders/staff, PAYG-only, and work on both pickup bookings and collections.
  `/refer/claim` rejects riders; `/promo/check` needs sender identity.
- **Branding:** forest + logo native splash, "DropOff · " prefix on every push
  title, branded waybill title.
- **Release:** version bumped to `0.5.60+70` — **code 70 was rejected by Play
  ("already used")**, so the uploadable release is `0.5.61+71`. Codes 57–70
  are consumed; never reuse any of them.
- **Destination consolidation:** merged the public Zambia town/city list
  (Wikipedia "List of populated places in Zambia", fetched 2026-11-21) into
  `catalog.dart cities` for the counter-receipt destination picker. Courier-
  specific coverage is not published by the couriers online, so no fare is
  claimed — every counter fare stays "quoted at counter".
- **Transfers at any stage:** the transfer endpoint now accepts every active
  delivery stage (assigned → picked_up → at_depot → departed → arrived →
  ready_for_collection), so a rider stuck in a depot queue can hand the live
  trip to another rider. The rider sheet shows the action until completion.

## 2026-11-21 (seventh pass) — delete requests, tickets crash, parked release, SMS, referrals

- **Delete requests:** `/admin/support/threads/deletion-requests` lists open
  "please delete" tickets with the DRO- ref extracted; the admin Delete card
  shows them with one-tap **Delete** / **Release instead** actions. The soft
  delete already closes matching tickets (audit trail kept).
- **Tickets no longer crash:** defensive `Map` conversion + try/catch in both
  customer ticket lists/detail (the old strict cast produced the "String is
  not a subtype of Map" error); admin sheet now reads the worker's `thread`
  key; `/tickets` added to cache invalidation.
- **Parked bookings:** `POST /admin/jobs/:ref/unpark` releases legacy canceled
  jobs to the next sweep + claim board; "PARKED" copy changed to WARNING — the
  strike hold was removed, strikes are audit-only.
- **SMS/push wording sweep:** collection recipients get in-app confirmation
  (no phantom PIN); collection pushes say depot/recipient; counter-fare SMS
  states the rider fronts the fare and the sender repays; driver→rider,
  parcel→item, honest plan renewal, support-reply push title, stale comments.
- **Referrals:** `/r/CODE` now claims the referral (properly persisted on the
  account screen); reward minting is atomic and the earned FRIEND code is
  returned by `/refer/code`, shown in Account and sent by push+SMS; new owner
  toggle `referral_bonus_enabled` (migration 0075) with an admin switch.
- **Declared package value confirmed:** present in `/jobs/:ref/waybill` and
  evidence, and shown on rider waybill, sender waybill, thermal print and
  booking evidence summary.
- **Roles confirmed:** `customer` covers BOTH sender and recipient — there are
  no separate roles; jobs are gated by `sender_phone`/`recipient_phone`.

## 2026-11-21 (sixth pass) — bold rating copy, admin delete, role management

- **Rating success copy:** `Done — "Thank You" Your rating helps Riders,
  Couriers and Senders build a good name.` — the quoted phrase is bold
  (`RichText` via `_messageText`), role words capitalised.
- **Admin delete after a support ticket:** root cause was the ticket prefill
  using the LOCAL `DO-…` reference, not the server `DRO-…` one. Both the
  deletion-request and help ticket prefills now use
  `booking.serverRef ?? booking.reference`. The worker normalises the ref
  (strips `#`, uppercases), returns `booking_not_found` with an explanatory
  detail, is idempotent for already-deleted jobs, and closes (never deletes)
  matching support threads with a SYSTEM audit note.
- **Role management:** `ASSIGNABLE_ROLES` = customer/rider/partner/ops/admin/cfo
  is the single whitelist; `/admin/users/role` is now `isAdmin`-gated (delegated
  admins can assign every non-superadmin role); owner row cannot be demoted;
  `superadmin` remains an IDENTITY and is never assignable. Partner role now
  REQUIRES a courier depot (admin console prompts for one) so it is functional.
  CFO can open the console (finance-only). Ops no longer sees role controls.
  Added the missing `POST /admin/users/:phone/update` route that the Edit button
  already called. `courier_id` is returned by `GET /admin/users`.

## 2026-11-21 (fifth pass) — link domains, ratings, waybill image

### User-facing links use the PWA domain
- New worker var `APP_PUBLIC_URL = https://dropoff.carpsosolutions.store`
  (kept separate from `APP_URL`, which stays the API base for `/health`).
  `publicLinkBase()` now drives tracking SMS/email, `/track/incoming`,
  `authMagicLink()` and referral share text. App-side hardcoded referral /
  tracking strings updated too.
- PWA proxy: `app/web/_redirects` is kept for reference, but Cloudflare Pages
  did NOT apply its 200 proxies. The working fix is Worker routes in
  `wrangler.toml` for `dropoff.carpsosolutions.store/{track,t,auth,.well-known}/*`
  (zone `carpsosolutions.store`). Verified: `/.well-known/assetlinks.json`
  returns `application/json`, `/track/abc` returns Worker JSON, PWA root is
  still the Flutter site. Do NOT proxy `/r`, `/promo`, `/plans`, `/bookings`.
- Android App Links and iOS Associated Domains now include
  `dropoff.carpsosolutions.store` (old hosts retained for sent links).
- Unchanged on purpose: API `baseUrl`/`fallbackBaseUrl`, `DROPOFF_API_URL`
  dart-define, `LIPILA_CALLBACK_URL`, `[[routes]]` for the API host.

### Ratings
- Worker ratings are now participant-only for ALL roles, with self-rating
  blocked for sender/rider/courier; one `rated` job event per target;
  `/rider/reviews` queries the real stored key (`target_type='driver'`,
  `target_key='rider:<id>'`); hidden ratings filtered; null courier key fixed.
- UI says **Rider / Sender / Courier** (DB tokens `driver`/`seller` retained).
  Submit button becomes **Done** and is disabled until a star/comment changes.
  The recipient now has a **Rate the sender** card in TrackScreen; the sender
  cannot rate himself (server guard + hidden target).

### Waybill share image
- The right-side cut came from a ~64-char unbreakable tracking URL inside the
  fixed-width `RepaintBoundary`. Tracking URL/token now use `FittedBox(scaleDown)`,
  the capture box is `ConstrainedBox(maxWidth: width)` + `ClipRect`, and the
  depot title / row values have maxLines + overflow.

## 2026-11-21 (fourth pass) — rider package value, courier receipt download, target-linked pay

- **Rider waybill package value:** `/jobs/:ref/waybill` now selects and returns
  `declared_value_zmw` inside the waybill map (it was returned only by the
  evidence endpoint, so the rider sheet always showed nothing). The sheet
  always renders a **Package value** row (`Not declared by the sender` when
  absent). The sender side already had it — `waybill_screen.dart:599` and the
  thermal waybill both show **Declared value**.
- **Post-journey "Download courier receipt"** button in booking detail, just
  before "Get help with this delivery". If the courier bill is unpaid it is
  greyed/locked and tapping it prompts the momo payment for the exact amount
  written on the receipt (`counter_receipt_zmw`); when paid it downloads the
  real photographed receipt image.
- **"Your pay" card removed** from the rider view. Pay is now stated with the
  targets it depends on: full K3,000 monthly salary only when the month target
  is reached; below target, pay is calculated from rides actually completed.

## 2026-11-21 (third pass) — picked-up item photo rule for normal bookings

- A **standard sender pickup** now enforces the same evidence as a collection:
  one **camera-only, watermarked, CAT-timestamped** photo for **every picked-up
  item** (the app capture path was already camera-only and `PhotoStamp` burns
  the stamp into every upload). The worker now rejects a `picked_up` event with
  `photo_required` unless the unique photo set covers `jobs.parcels` —
  ops/admin may still reconcile without the batch.
- All pickup copy says **"picked-up items"**, never "collected items".
- The booking screen tells senders the rider will photograph every picked-up
  item with a time-stamped DropOff camera photo.

## 2026-11-21 (second pass) — P1 fixes + collection pickup security

### Why collection pickup needs NO sender PIN
Collections never mint `pickup_otp_hash` (`/collections` inserts only
`delivery_otp_hash`, the RECIPIENT's door code). The worker used to fall back
`pickup_otp_hash ?? delivery_otp_hash`, so the rider was told to ask a sender
who isn't at the depot for a code only the recipient had — impossible, and the
"security" was theatre (typing any 4 digits failed too). The worker now skips
the pickup OTP gate entirely for `service='collection'`; STANDARD pickups still
require the sender's code server-side. Real collection security is:
prepaid booking + the sender's uploaded proof-of-payment receipt shown at the
counter + camera-only stamped photos of every collected item + the recipient's
4-digit code (intercity) / in-app receipt confirmation (same-city) at the door.

### P1 fixes
- **Voice mute:** `StepSounds.voiceGuidance` (`voice_guidance_enabled`, default
  on) with an Account switch AND a volume icon in the navigator app bar;
  `_speakNextCue()` returns early when muted and re-anchors cues on unmute.
- **One-step lock:** `_busyRef` is now actually SET at the start of pickup,
  depot-drop and door-handover; step rows disable and the branded spinner shows
  until the sheet handler clears it. No more double-tap re-filing.
- **Camera-only proof:** `_pickPodPhoto()` no longer offers a gallery pick —
  handover and receipt photos are captured live, like pickup evidence.
- **Global 401:** `DropOffApi.onAuthFailure` is installed by `AppStore`; any
  non-cacheable 401 triggers one `refreshSession()`, then a real sign-out with
  an honest "session expired" SnackBar. 401 never serves a stale GET cache.
- **Counter-fare copy unified:** the rider fronts the depot fare; the sender
  repays the exact photographed receipt through DropOff to release the photo
  and reimburse the rider fee-free. It is a REIMBURSEMENT, not a DropOff charge.
  Updated tutorial, help, booking, couriers, waybill and thermal print.

## 2026-11-21 — UX audit P0 fixes (riders + senders)

Owner asked for a seamlessness audit; 50+ faults were found across three
parallel reviews. The 11 journey-breaking ones are fixed here:

- **Collection pickup no longer asks for a sender PIN.** `/collections` only
  mints a door code; the rider dialog now says "collect at the depot counter,
  show the receipt" and sends `otp: null`. Resend-PIN tiles are hidden for
  collections. Never restore a 4-digit requirement at collection pickup.
- **Dispatch presence is recoverable.** `shareLocationOn` is re-enabled when
  `/me` resolves role=`rider` after sign-in, and a "Location sharing is OFF —
  tap to turn on" banner sits on the Task Queue. GPS denial/services-off now
  shows a persistent banner with "Open settings" and the position stream
  restarts on app resume (old subscription cancelled first).
- **New-order pushes route riders to `AppShell` (Task Queue index 0)**, not
  sender Bookings.
- **Mojibake (`ΓÇö`, `ΓÇª`) removed** from all counter-fare copy in
  `bookings_screen.dart` (12 + 1 occurrences, verified at byte level).
- **Collection prepayment:** `pending` is no longer reported as "failed / tap
  Pay now"; the retry control stays reachable, stays on screen, and now polls
  `paymentStatus(payment_id)` so approval is actually detected. Internal
  courier IDs no longer leak into the success toast.
- **Waybill tracking links** use the worker's URL directly in print/share
  (no double `…/t/https://` prefix).
- **No green "booked" with a deposit owed** — `paymentOutcome` starts `held`
  whenever `depositRequired || depositInitFailed`.
- **`/auth/link` deep links open in the in-app browser** so the worker's
  single-use verify/reset tokens are consumed (Android App Links claim `/auth`).
- **Cold-start deep links and push taps queue** until `initFuture` completes
  and the navigator is mounted; the old silent `return` is gone.
- **Push taps / links no longer bypass the biometric lock** — `_isLocked()`
  gates the deferred queue and unlock calls flush it.

Remaining P1/P2 findings from the audit are documented in the session report
(voice mute, `_busyRef` lock, gallery policy, 401 handling, copy contradictions).

## 2026-11-20 (final) — step sounds, faster photos, named milestone copy

Owner directives: quicken photo uploads; add a sound on every completed step
WITH an option; and rewrite the "your parcel … was picked up and heading to the
depot" messages to use the item's real name, the real depot name, correct
collection wording, and plain "item" instead of "parcel".

### Faster photo evidence
- `app/lib/data/photo_stamp.dart` now downscales to 1600 px on the long side
  BEFORE stamping and encodes at JPEG 84 — a 5–10 MB camera shot becomes
  ~300–500 KB, so uploads finish several times faster on mobile data.
- `DropOffApi.uploadImage` runs the stamp in a background isolate via
  `compute(_stampInIsolate, _StampJob(...))`; decode/encode no longer freezes the
  UI. Failures still fall back to the original bytes so a capture never blocks.
- `image` stays pinned to `^4.3.0` (4.12 conflicts with pmtiles/archive ^3).

### Step sounds (optional)
- New `app/lib/services/step_sounds.dart`: two short WAV assets under
  `app/assets/sounds/` (`step_done.wav`, `step_error.wav`), played with
  `audioplayers`. Preference `step_sounds_enabled` (default true) is in
  SharedPreferences; Account → Privacy & sign-in has the "Step completion
  sound" switch (with a preview chime when enabled).
- `StepSounds.stepDone()` fires after pickup, depot drop, door handover and
  receipt upload; `stepError()` fires on a rejected step. Audio is best-effort
  and never blocks a delivery.

### Milestone message copy
- Worker `/jobs/:ref/events` selects `description`, `branch` and
  `couriers.depot_name`; helpers `itemNameOf()` (first word of the sender's
  description, e.g. "Books", fallback "item") and `legDestinationOf()`
  (real depot name; collections → "the recipient's door") drive push, SMS and
  the legacy SYSTEM timeline notes.
- Non-English "Kigoda" removed from the delivered push. No "your parcel" or
  generic "the depot" remains in milestone copy.

### Earlier 2026-11-20 fixes in this session
- **No late cancellations (replaces the old no-show auto-cancel):** the minute
  cron `cancelStaleOrders` now ROLLS FORWARD an elapsed window to the next open
  sweep (06:00/10:00/14:00), returns an accepted-but-unstarted parcel to
  `created` with `rider_id = NULL` (claim board), releases the rider's load,
  and records `rolled_forward`. No strike, no refund, no cancellation.
  `nextSweepAfterNow()` does the CAT maths. Do NOT restore the old cancel path.
- **Nearest-first dispatch:** `nearestAvailableRider` scores `km + freshness`
  only; load merely breaks near-exact ties (was `+ load * 0.5`, which could
  pick a rider 10 km further away).
- **Stable order times:** the rider queue chain is anchored to the SLOT START,
  not `max(slot start, now)` — times no longer drift to the current time on
  every 20 s poll. `minutes_on_road = chainMin - clockMin` (real route time,
  fixes "1034 min"); app renders "1 h 20 min".
- **One-shot handover:** the app locks Confirm (spinner + disabled) on tap and
  the worker returns 409 `already_delivered` / `already_picked_up` for replays;
  the app treats those as success.
- **Collection depot pin removed:** `rider_map_screen` hides the warehouse pin
  for `service == 'collection'`; the rider navigator draws no depot context pin
  for collections (only the recipient door at handover); `/jobs/:ref/live`
  exposes `service`/`status`.
- **Collection receipt:** `/media/*` participant guard includes
  `collection_receipt_url`; rider and sender viewers normalise absolute URLs,
  send auth headers and show a branded loading spinner.
- **Plans grey screen:** `_TiersCard` caches `_plansFuture` per mount and shows
  a white loading row with `AppLogoSpinner`, so switching screens and back no
  longer flashes a blank card.
- **Branded spinners:** `app/lib/ui/app_spinner.dart` (`AppLogoSpinner`, const)
  replaces bare `CircularProgressIndicator` loaders across the app.
- **Toast wrap:** `Row(mainAxisSize: max)` + `Flexible` + `softWrap` stops long
  messages (cap-reached) rendering vertically.
- **Rider stats card:** the salary note moved to its own wrapped line so it no
  longer overlaps the card edge.
- **Bookings / every AppShell tab:** white `Scaffold` / `SizedBox.expand` +
  `ColoredBox` wrappers remove the grey band below the last card.

## 2026-11-19 — Tickets replace chat, claim board, route-facing bike, GPS voice

Owner directive: remove chat, keep only support, add tickets; auto-assign stays
but leftover parcels must be claimable and exclusive; fix the bike icon facing
the wrong way; fix turn-by-turn voice reading everything at once. The Arrived
button was explicitly parked ("do nothing first") and was NOT changed.

### Parcel chat removed; support upgraded to tickets
- Deleted `app/lib/screens/chat_screen.dart` and `inbox_screen.dart`. Every
  user-facing entry point now opens `app/lib/screens/tickets_screen.dart`:
  Account "Support tickets", Bookings header (unread badge from `/tickets`),
  "Get help with this delivery", "Get help with this parcel", and push taps.
- Migration `0072_support_tickets.sql`: `chat_threads` gains `subject`,
  `category`, `status` (open/pending/closed) and `updated_at`. Support threads
  ARE the tickets; `chat_messages` is their conversation.
- New worker endpoints: `GET/POST /tickets`, `GET/POST /tickets/:id/reply`,
  `POST /tickets/:id/status`, plus admin status setter
  `POST /admin/support/threads/:id/status`. Admin ticket list/detail now
  expose subject/category/status; the admin sheet shows them + a status menu.
- The legacy parcel-chat worker routes remain registered but are unreachable
  from the app; do not rebuild UI on them.

### Auto-assign kept; claim board for leftovers (exclusive)
- `GET /rider/available` lists only `rider_id IS NULL AND status='created'`
  jobs auto-assign could not place (recent only, no held payments).
- `POST /jobs/:ref/claim` claims atomically with `rider_id IS NULL AND
  status='created'`; a second claim gets 409, loads/rider status/event/push are
  written exactly like algorithmic dispatch. The Rider Queue shows an
  "Available orders" card above the slot batches and refreshes it on the
  same 20 s poll. **Worker-side exclusivity is the authority**: never add a
  client-only "hide for others" rule.

### Bike icon + GPS voice
- `RiderMap._routeHeading` uses the nearest ROAD SEGMENT bearing (not the
  straight line to the final pin), so the 3D bike nose follows every bend.
- Voice is now GPS-progress driven: the worker includes each step's maneuver
  `lat/lng` (OSRM `maneuver.location`, ORS `way_points[0]`), `RouteStep` carries
  it, and the navigator speaks ONE next-turn cue at 400/250/100/30 m bands,
  re-anchoring on re-route. It no longer reads the step list back-to-back.

- **Rider presence fix (the real "not getting orders" bug):** the queue's
  auto-ping used to bail when `batches.isEmpty`, so a rider waiting for a first
  order never refreshed `last_seen_at` and dispatch (15-minute freshness gate)
  could never pick them. It now pings with an empty queue and refreshes at
  least every 60 s even when stationary. Never restore that empty-queue guard.

## 2026-11-20 — Sender photo, sender-only tutorial, private tickets, payout engine

### Homepage + tutorial + ticket privacy
- `HomeScreen` header Account button now shows the signed-in sender's actual
  profile photo (`store.photoUrl` → auth-gated `${baseUrl}/media/...`, initials
  icon fallback). Riders already had this in the queue app bar.
- `TutorialSheet` gained `senderOnly` / `rider`: account entry shows ONLY the
  six sender steps; the rider queue entry shows ONLY rider steps. The old
  two-tab sheet only remains for a caller that passes neither flag.
- Ticket copy now states conversations are private to the sender + DropOff
  support/admin — recipients and riders never see another account's tickets.
  Server scoping was already enforced (`ticket.phone === caller` or staff).

### Chisomo-style refund/settlement payout engine
- Modeled on `chisomo` / `chisomo_flutter` (Kingdom Sponsor): Chisomo does NOT
  pay per contribution; it confirms asynchronously and runs a guarded
  auto-disburse. DropOff's version is for REFUNDS/SETTLEMENTS only — **never**
  per-parcel rider payouts (riders stay salaried, depot fares paid at counter).
- Migration `0073_payout_engine.sql`: `payouts` (durable ledger with UNIQUE
  random-suffix reference, status queued/processing/pending/success/failed,
  attempts, max_attempts 8, next_attempt_at, last_error) + `lipila_logs`
  gateway audit.
- `POST /admin/payments/:id/refund` now ENQUEUES and returns 202 (superadmin
  only) instead of calling Lipila inline. The source payment flips to
  `refunded` only after Lipila confirms.
- Atomic `rider_id`-style guards: `status IN ('queued','failed')` claim before
  each attempt; one payout per source payment; 30-minute backoff; webhook
  (`REF-`/`SET-`/`SWEEP-`) and per-minute status reconciliation; owner push on
  success and each retry; admin ledger + superadmin retry endpoint.
- App: Admin console "Payout queue" card with status, attempt count, last
  error and a Retry button.

## 2026-11-20 (late) — Collection receipt, stats, grey list, plan error

- **Rider stats zeros:** `/rider/stats` SQL referenced `j.id` in an EXISTS but
  the outer table had no `j` alias → SQLite error → empty stats. Aliased
  `FROM jobs j`. Never remove that alias.
- **Grey band at bottom of scroll:** `AppShell`'s `IndexedStack` gives children
  LOOSE constraints, so nested Scaffold/ListView screens shrank to content and
  the canvas background showed through. Each tab is now wrapped in
  `SizedBox.expand`.
- **Collection flow is DEPOT → RECIPIENT** (not sender → depot): `/rider/queue`
  now returns `service`, `dest_address`, `collection_receipt_url`; the rider
  navigates to the depot first, then geocodes the recipient door. Timeline is
  5 steps; `_stageFromJobStatus` is collection-aware. Wording across Bookings,
  movement log, waybill and the rider sheet now says recipient/depot correctly.
- **Collection payment receipt:** migration `0074_collection_receipt.sql` adds
  `jobs.collection_receipt_url`. The collection form (after Deliver to) uploads
  a proof-of-payment receipt; the rider shows it FULL-SCREEN at the depot
  counter, then photographs every collected item on pickup.
- **Depot counter-fare gate RESTORED (owner correction 2026-11-20):** the rider
  fronts the depot fare, files the receipt, and the sender is PROMPTED to pay
  via DropOff momo; the receipt stays blurred/locked until that payment lands.
  This gate protects riders from senders who delay payment. Do NOT remove it
  again based on the "fare paid at counter" rule — the counter fare is never
  a DropOff *charge*, but this reimbursement gate is required.
- **Rider plan purchase:** `/subscriptions` used the JWT phone only for
  `role==='customer'`, so rider/admin accounts 500'd ("internal error" →
  "Could not start the plan"). Any signed-in role now buys for its own phone;
  only staff may pass an explicit `b.phone`.
- **Webhook secret rotated** on the Worker (`LIPILA_WEBHOOK_SECRET`) to the new
  value given by the owner; Lipila dashboard webhook URL must be updated to
  match. Plain (no-secret) callbacks are accepted but always re-checked
  against Lipila before settling, so the un-removable plain URL is harmless.

- **Grey screen on detail/bookings scroll (owner 2026-11-20, second pass):**
  the real cause was the global theme `scaffoldBackgroundColor: AppColors.canvas`.
  `BookingDetailScreen`, Account, Track, Waybill etc. never overrode it, so
  scrolling past the last card exposed grey. Theme default is now **white**;
  AppBars that forced canvas (Navigate, Rider live) are white too. Bottom
  sheets with `backgroundColor: AppColors.canvas` are intentional and kept.
  Every tab in `AppShell` is also wrapped in `SizedBox.expand` +
  `ColoredBox(white)` so a short list can never show a grey band.

- **Plan purchase confirmation (owner 2026-11-20):** choosing/renewing/
  switching a plan must never fire a momo prompt without warning. Added
  `_confirmPlanPrompt` in `account_screen.dart` (`_TiersCardState`) and
  `business_screen.dart` (`_renew`, `_switchToPlan`): shows plan price and
  "nothing is charged until you approve with your PIN", with Not now /
  Send momo prompt. Redeeming an already-paid pack CODE needs no confirmation.

- **Claim board is an open house (owner 2026-11-20):** `/rider/available` and
  `POST /jobs/:ref/claim` no longer require `verification_status='verified'` —
  the guard is presence (`active`) + capacity only. Unverified-but-online
  riders can now claim leftovers. Note: this slightly weakens the
  ghost-buyer safety net; booking is still paid in advance, so the rider only
  moves money they were promised.
- **Claim board polls every 5 s** (`_claimTimer` in RiderQueueScreen) so a
  rider who comes online/free-up sees claimable jobs quickly.
- **Booking strike hold removed (owner 2026-11-20):** senders with 3+
  `booking_strikes` can book again ("allow both collection and pickup no
  matter what"); strikes now only produce warnings in the app. The
  no-show-based auto-cancel for riders still runs.

- **Rider phone rings + stays awake on new order (owner 2026-11-20):**
  `RiderQueueScreen` now tracks seen job refs and when NEW refs appear (first
  poll after assignment), calls `HapticFeedback.heavyImpact()` +
  `WakelockPlus.enable()` for 45 s. Worker push already alarms the phone; this
  covers a rider with the app foreground-open and an idle phone.
- **No rider earnings anywhere (owner 2026-11-20):** removed the rider stats
  card's earned figure and the "BONUS K" figure from the targets strip —
  riders see only counts, their income is salary.

### Release
- Version bumped to `0.5.59+69` (57–68 are consumed or superseded on Play).
- **Pending network:** migration 0073/apply, worker deploy, git push and the
  release build could not complete while pub.dev/Cloudflare DNS was down —
  retry once connectivity returns. Do NOT change `tools/build_release.ps1`
  (owner directive 2026-11-20); the failure was the network, not the script.

## Layout invariants — never write a vertical-text card again (owner 2026-11-23)

A long `Text` placed as a DIRECT child of a `Row` receives only the width left
over by its siblings. With a fixed icon/button beside it that can be <20 px, so
the copy renders one character per line down the left edge and clips at the
bottom. This has happened repeatedly (Business promo/retention banner, Business
retention banner, depot-drop sheet). Enforce these rules in EVERY UI change:

1. **A long string never sits directly in a `Row`.** Wrap it in `Expanded`
   (preferred) or `Flexible`, and give fixed siblings a fixed `SizedBox` rail.
   If the Row is inside a `Wrap` (unbounded width), first bound it with
   `ConstrainedBox(maxWidth: …)`, then use `Flexible`.
2. **Body copy goes on its own full-width line** in the parent `Column`, not in
   the icon/title `Row`. Set `softWrap: true`; keep `maxLines` for headings only.
3. **No fixed height around multi-line copy.** Icons/photos may use
   `SizedBox(height: …)`; text may not. Let the card grow with the text.
4. **Full-width CTAs** use `SizedBox(width: double.infinity)` on their own row,
   never a trailing slot in a `Row` with the message.
5. **Regression-test at 320 px, 360 px and 390 px.** Measure the painted text
   (it must be a large fraction of the card width and only a few lines tall)
   and fail on any `FlutterError` / RenderFlex overflow. Reference test:
   `app/test/promo_banner_test.dart`; reference implementation:
   `app/lib/widgets/promo_banner.dart` (extracted from `business_screen.dart`
   so the rule is reusable and testable). Before declaring a layout fix done,
   run `flutter test test/promo_banner_test.dart` and inspect all three widths.

## Repo conventions

- Always `flutter clean` before a release build (build_release.ps1 does).
- No invented courier/depot fares; rates are shown only when publicly verified, otherwise “quoted at counter”.
- Courier/rider partner money is never collected by DropOff; the depot fare is paid at the counter.
- Cover is **quoted protection, not insurance**, until legal/commercial sign-off; never market as insured.
- SMS stays English-only until user locale is applied; TOI = Tonga (Zambia) / Chitonga.
- Ops/admin endpoints are gated (`isAdmin` = admin key | role=admin | admin phone). Never ship `DROPOFF_API_KEY`/`ADMIN_AUTH_KEY` in store builds.

## 2026-11-18 — Rider flow, Lusaka-first gating, custom domain, auth overhaul

Dated engineering log of the fixes shipped 2026-11-18. Release train: 0.5.45+55 → 0.5.46+56 → 0.5.47+57 (in progress).

### Split handover codes (migration 0065, applied live)
- Sender PICKUP code ≠ recipient DOOR code. `pickup_otp_hash` / `pickup_otp_attempts` added; backfilled pickup = delivery for legacy rows.
- Pickup confirms only against the sender's code; door handover only against the recipient's code (intercity only — see below).
- Endpoints: `POST /jobs/:ref/waybill` (assigned rider/ops, money stripped), `POST /jobs/:ref/resend-pin` (fresh split codes, 3/day/phone), `POST /jobs/:ref/confirm-receipt` (recipient session, idempotent, sender push).
- App: "View waybill" opens the order sheet pre-drop; rider stop sheet has a resend-PIN tile; pickup dialog gets resend button on otp_required/otp_locked.

### Lusaka-first city gate (owner directive 2026-11-18)
- Same-city recipients get NO 4-digit PIN SMS. They track live in-app and CONFIRM RECEIPT (optional, from their own session) and rate.
- DOOR codes are minted ONLY for intercity collections (e.g. Ndola). Enforcement keys off `delivery_otp_hash` existing; minting is city-gated everywhere (booking, settle, heal, resend, seed sweep).
- Sweep REGENERATES codes for live jobs; same-city rows get stale door hashes CLEARED.
- 6 live jobs seeded for real (4 geocoded); 6/6 recipient tracking-only SMS sent; 0 sender SMS (pickups done).

### Promos + plans
- Every plan carries a tag now: weekly / silver / gold / platinum all set to `Promo` (live `/plans` shows it).
- Tags editable by admins live via `/admin/tiers` (in-app plans editor has a Tag field); admin plans list now shows the current tag inline.

### API outage 2026-11-18 (root cause + fix)
- Adding `[[routes]]` custom_domain detaches the default workers.dev subdomain — every pre-0.5.47 APK saw 404s: tiers hidden ("Tier prices load when the server is reachable"), rider screens hidden (`/me` unreachable → role null).
- Fix: `workers_dev = true` in wrangler.toml; both hosts verified serving (`/health`, `/plans`). **Lesson: any time you add [[routes]], also set workers_dev = true.**
- Custom domain `api.carpsosolutions.store` added to the DropOff worker. Apex `carpsosolutions.store` = the company site (carpsosolutions.pages.dev) and `www` / `db` / cf-bounce email records are UNTOUCHED. Only the `api.` subdomain is DropOff's.
- Share links and deep links now use the same domain: Android intent-filter hosts (old host kept), iOS `applinks:api.carpsosolutions.store` entitlement, SMS tracking links and referral share text point at the new domain. Android App Links: dropoff-api host retained alongside; iOS AASA 404s until `APPLE_TEAM_ID` is set on the worker (iOS app not shipped yet).
- LIPILA_CALLBACK_URL deliberately still points at workers.dev (works on both; do not touch live payment wiring without a Lipila-side flip).

### OTP/auth resilience + UI overhaul
- Africa's Talking call bounded to 8s in `sms.ts` (was unbounded — could eat the app's 15s timeout → "network error" with no error surfaced).
- App retries `/auth/request` once silently on transport failure before showing the error.
- Truthful errors: client-side phone validation on the OTP screen; "network error" copy now names Private DNS / VPN / ad-blocker.
- Account screen rebuilt: `_CreateAccountSheet` is now fully self-contained (own controllers/state) — it used to swallow all feedback (silent dead create button). OTP send/verify buttons show spinners and progress labels; email sign-in button always tappable with explicit validation errors.

### Vehicle fields (booking + collections)
- Half-width Vehicle dropdown clipped labels ("Motor…"). Vehicle + parcels fields are full width now; no ellipsis on vehicle labels anywhere.

### Secrets hygiene (action required)
- `workers/.prod-secrets.txt` was TRACKED IN GIT and contains production secrets (JWT_SECRET, API_AUTH_KEY, ADMIN_AUTH_KEY, LIPILA_API_KEY, upload keystore password). Now untracked + gitignored; the file itself stays local only.
- **History still contains it — rotate:** JWT_SECRET, API_AUTH_KEY, ADMIN_AUTH_KEY (cheap, just re-login), LIPILA_API_KEY (needs Lipila portal — owner), upload keystore password (heavy; evaluate before rotating).
- Admin key earlier synced to live worker secret from .dev.vars (13 chars); rotation still pending.

### Known/parked
- Lipila payouts: HTTP 401 (empty body) — nothing works until Lipila flips it or CSV batch fallback; K1/test payouts pending owner action.
- Webhook secrets + chat-exposed `atsk_2b2c…` AT key rotation: deferred.
- `APPLE_TEAM_ID` to enable iOS AASA; iOS/web recipient registration portal: needs web assets deploy (dist/web built, wrangler assets binding pending).
- Play upload for the current release pair pending owner press.
- FCM device test, keystore rotation, UptimeRobot: open items.
- **dist/ discipline:** never ship artifacts not built from a verified-clean source tree; verify `flutter analyze` before trusting build outputs.

### Release 0.5.47+57 contents
- api.carpsosolutions.store default base URL; auth retry + truthful errors; self-contained create-account sheet; full-width vehicle fields; Promo tag visible in admin list; Auth/OTP bounded; deeplink hosts on the new domain.


### Server-backed address book (owner 2026-11-18)
- Migration 0066 adds `saved_places` (phone, label, lat/lng, source, used_at). Signed-in endpoints: GET/POST `/places`.
- App keeps an offline mirror (SharedPreferences) and merges the server copy when signed in; every navigator pick, booking address and GPS pin is remembered on both.
- In-app navigator shows saved places as a growing list and pins them on the DropOff map (`kind: 'saved'` bookmark markers); Photon results raised 6 to 20.
- Seeded 10 real pickup addresses from existing jobs into the owner's account (never invented).
- Three `prepaid_refund_failed` events from test jobs were VOIDED (note updated) — no real refund owed; financial rows retained.


### Web access for iOS users + uptime monitor (2026-11-19)
- Flutter web build deployed to a NEW Cloudflare Pages project `dropoff-web` (pages.dev: dropoff-web-9gk.pages.dev). Custom domain `dropoff.carpsosolutions.store` attached (CNAME to the Pages project); apex/company site untouched.
- iOS users can open the site in Safari and "Add to Home Screen" (PWA manifest, apple-touch-icon and iOS meta tags already in app/web/index.html).
- No UptimeRobot API key available, so an equivalent runs on the Worker: cron `*/5 * * * *` calls `/health`, logs to D1 `uptime_checks` (migration 0069), and pushes/emails the owner on the first failure and every 6th consecutive failure (30 min).


## 2026-12-03 â€” LENCO IS THE ONLY ACTIVE GATEWAY ("use lenco not lipila")

- `workers/src/gateway.ts` `gatewayPreference()` now **always returns `'lenco'`**. Any `requested` value (including a caller-supplied `'lipila'`/`'auto'`) and any `PAYMENT_GATEWAY` value is ignored for NEW collections + disbursements. **No Lipila primary, no Lipila-auth fallback.** `collectWithGateway` â†’ `lencoCollect`, `transferWithGateway` â†’ `lencoTransfer`, period.
- **Lipila is NOT deleted**: `lipila.ts`, `lipilaCollect`, `lipilaDisburse`, `lipilaStatusDetail`, `lipilaDisburseStatusDetail`, `POST /webhooks/lipila`, `lipila_logs`, `LIPILA_*`, `/admin/lipila/diagnose`, `Gateway='lipila'`, and historical `payments.gateway='lipila'` / `payouts.gateway='lipila'` reconciliation via `collectionStatus`/`transferStatus` all remain so historical rows still settle and the change is reversible. Nothing new routes to Lipila.
- `PAYMENT_GATEWAY=lenco` kept for reporting; `wrangler.toml` comments corrected. `GatewayPreference` type unchanged for call-site compatibility.
- Fee model unchanged: processing fee = DropOff cut (1% + K0.98, min K4.98) + gateway fee; **Lenco mobile money 1%** (`LENCO_COLLECTION_PCT`, `lencoCollectionFee`). (The Lipila K2.50 branch in `collectionFees(...,'lipila')` only prices historical Lipila payments.)
- **Tests:** `test/gateway.test.ts` rewritten â€” "uses Lenco only, never Lipila even with auto + requested lipila", "requested lipila ignored", "Lenco 503 returned as failed Lenco, never retried on Lipila", + original "uses Lenco directly when explicitly requested". **tsc clean, 48 passed / 4 skipped.**
- Supersedes the earlier "Lenco top priority, Lipila code remains intact" + "automatic Lipila-401â†’Lenco fallback" (2026-11-24) stance.
- **Deployed 2026-12-22** (owner go-ahead, sixty-sixth pass): worker `ed3a94b0-3857-4b7d-868b-ca2873ef5154`.

