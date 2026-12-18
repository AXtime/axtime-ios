# AGENTS.md

Notes for AI coding agents (and people) working on this repository.

## What this is
**AXti.me for iPhone and iPad**: a native SwiftUI app for autocross event-day volunteers. It
connects to an [AXti.me RM](https://github.com/AXtime/axtime-rm) server on the event's local
Wi-Fi, signs in with a per-event role PIN, and shows that role's screen (Cone Counter, Car Queuer,
Tech Inspector, Registration check-in). Its Results tab shows published results from
live.axti.me for anyone, anywhere.

## Non-negotiables
1. **License: MPL-2.0.** Every Swift file starts with `// SPDX-License-Identifier: MPL-2.0`.
2. **Never copy code from AXti.me RM** (AGPL-3.0) or its predecessor. Read RM to learn its HTTP
   and socket.io API and its behaviour, then write new Swift code.
3. **Dependencies:** prefer none. If one is truly needed: MIT, BSD, Apache-2.0 or MPL-2.0 only,
   added via Swift Package Manager, and justified in the PR.
4. **Writes go over HTTP** (`/api/v1`, `Content-Type: application/json`). The socket only
   receives pushes from RM, except `stream:join` / `stream:leave` subscriptions.
5. **Offline-first event day:** no internet calls, ever. Everything talks to the local RM server.
   The exceptions are **Try the demo**, which the person taps to reach the public demo RM at
   demo.axti.me (it talks to that RM only, and only while they're on it), and the **Results**
   tab, which reads live.axti.me's public API only while it's open (its one write is a photo
   report the person sends). Event-day screens never call live.axti.me. About's links open in the
   browser, when tapped.
6. **Swift 6 strict concurrency**, iOS 17+, Observation (`@Observable`). UI state is `@MainActor`.

## Layout
```
AXtime/App        app entry, navigation (AppModel, Route)
AXtime/Net        RM HTTP client, API models, address parsing
AXtime/Realtime   socket.io v4 client (Packets, SocketIOClient), stream subscriptions + seq
AXtime/Connect    connect screen: Bonjour, QR scan, typed address, recent servers
AXtime/SignIn     club chooser (several clubs only), event picker, role + PIN sign-in
AXtime/Live       what every role screen shares: LiveLink (socket, streams, retry), Outbox
AXtime/Cones      Cone Counter screen and model
AXtime/Queue      Car Queuer screen and model
AXtime/Tech       Tech Inspector screen and model; TechStore keeps its list + unsent results on disk
AXtime/CheckIn    Registration check-in screen and model (Registrar, Worker Check-in)
AXtime/About      About: version, privacy in short, links to the policy and the source
AXtime/Announcements  messages from the Time Keeper or an admin: the feed, the banner on top of a screen, the list
AXtime/Scan       car label entry codes: parser, lookup, camera button and notices
AXtime/Photos     photos: the JPEG copies, the upload queue, the camera, car photos, event photos (send, check)
AXtime/Results    Results tab: live.axti.me clubs, events, live results, standings, photos, saved copies
AXtime/Support    helpers any screen may use; LargeText: rows that stack at the accessibility text sizes
AXtimeTests       unit tests (Swift Testing)
AXtimeUITests     opt-in end-to-end test against a running RM server
```

## RM API facts this app relies on
- Default port 5181. `GET /api/v1/health` checks a server; `GET /api/v1/clubs`,
  `/clubs/:id/events`, `/events/:id`, `/events/:id/participants` (public view) are public reads.
- `GET /events/:id/worker-roles` lists roles with a PIN; `POST /events/:id/worker-login`
  `{role, pin}` sets the `axt_sid` cookie (kept by `HTTPCookieStorage.shared`).
- `PUT /runs/:id/cones` with `{delta: 1|-1}` or `{station, cones, penalty}`.
- Queue (`car_queuer`): `POST /events/:id/queue {participantId}`, `DELETE /runs/:id/queue`,
  `PUT /events/:id/queue/order {runIds, fromRunIds}` (409 if the queue changed meanwhile).
- Who can be queued (`queue-check`): the event's `queueCheck` is `off`, `registered`,
  `checked_in` or `teched`, and queue roles get `checkedIn` and `teched` on the entry list, so
  the Car Queuer tags and refuses drivers who aren't ready before sending (`QueueCheck`). RM
  checks every add too: a 409 with `error.reason` (`not_checked_in`…) and a message to show.
  `{participantId, override: true}` queues anyway, only for `timing.manage` (a Car Queuer PIN
  gets 403, which the outbox would take for an ended sign-in, so never send it without).
- Tech (`tech_inspector`): `POST /participants/:id/tech {value, note?}`. That role gets the full
  entry list (`teched`, `techNote`, `checkedIn`) from `/participants` and the `reg` stream.
- Check-in (`registrar`, `worker_checkin`): `POST /participants/:id/check-in` and `/paid`
  `{value}`; `PATCH /participants/:id` (check-in may change number, class, car, run group; RM
  answers 409 with `fields.carNumber` if the number is taken); `POST /events/:id/participants`
  for a walk-up needs `registration.manage` (Registrar only). The worker-login answer lists the
  role's `permissions`; the app keeps them in `AppModel.permissions`. Classes:
  `GET /seasons/:id/classes` (public).
- `GET /connect` lists `capabilities`; hide a feature whose name is missing (an older RM).
- Session and run group on course: `currentSession`, `sessions` and `currentRunGroupId` on
  `GET /events/:id`; for the live event `system:status` pushes `liveEvent.currentSession` and
  `currentRunGroup` when they change. The Car Queuer asks before queuing a driver from another
  run group (as RM's web Car Queuer does), and drops the question if a fresh look shows the group
  changed.
- Announcements (`announcements` in `GET /connect`): the public `announcements` stream sends
  `announcements:init` then `announcements:update`, always the whole list newest first, `{items: [{id,
  text, runGroupId, runGroup, at, showUntil}], serverTime}`. Show one as news until `showUntil` by RM's
  clock (`serverTime`), and only in the list after. Tell messages apart by `id` and `at` together. Every
  job's screen follows them through its `LiveLink` (`announcementsOf`) and shows them with
  `.announcements(_:)`; writing them is on RM's event page only.
- Entry codes (`entry-codes`): a car label's QR code is `AXT-<event>-<entry>-<check>`, read in
  any case with `-`, `:`, `_`, `/` or a space between parts (`EntryCode.parse`). Entries carry it
  as `entryCode`. Refuse another event's code without asking RM; else
  `GET /events/:id/entry-code?code=` answers `{code, full, entry, queuedRunId}` (400/409/404
  messages are ready to show). Don't queue a driver whose `queuedRunId` is set.
- Photos (`car-photos`, and the club's `photosEnabled` in `GET /clubs`): RM's
  `docs/app-api.md` has the API. RM never decodes images, so `PhotoCopyMaker` makes the three
  JPEG copies and writes them from pixels alone (no location, no orientation mark). `PhotoUploads`
  belongs to the app, not a screen: files on disk, small copies before any original, resumes
  after a relaunch. An entry's `vehiclePhotoId` is its car photo; queue items don't carry it, so
  the Car Queuer looks it up in the entry list. A photo never changes under its id.
- Event photos (`event-photos`): `GET /events/:id/photo-upload` says what this device still
  needs. Volunteers send with their own sign-in; others get one from `POST
  /events/:id/photo-sessions` or the Photo PIN (`worker-login`, role `photo_uploader`, which
  `worker-roles` leaves out). That replaces the `axt_sid` cookie. Only the sign-in that started an
  event photo may send its files, so `PhotoUploads` starts it again after a new one. Approvers
  (`photos.moderate`, the `photographer` role) follow the `photo-review` stream.
- Public demo (`publicDemo: true` in `GET /connect`, demo.axti.me): made-up data, PIN sign-in
  only, every upload refused (403), so the app hides photos there. Its role PINs are fixed and
  published (`PublicDemo.pins`). It starts over after its last heat (+10 min) and at midnight,
  which ends every sign-in and may or may not keep the event's id; `AppModel` checks
  `/connect` and `GET /auth/me` (a `role` while signed in) every 20 s and goes back to the
  live event's roles. RM's `docs/public-demo.md` has the details.
- Every write needs `Content-Type: application/json`, a `DELETE` too. The one exception is a
  photo's files: the raw JPEG with `X-AXTime-Upload: 1`.
- socket.io: emit `stream:join {eventId, stream, seq?}` with an ack; then `<stream>:init` and
  changes, each with a per-event-and-stream `seq`. A gap means rejoin without `seq` for a fresh
  snapshot. Listen to every message of a joined stream (`runs:init/upsert/remove`,
  `queue:init/update`, `reg:init/upsert/remove/worker/worker-remove`), even ones you ignore.
- The front of the queue is on course: as many cars as `onCourse` in the `chrono` stream
  (`chrono:state`, always the whole state). Then "next up", then the line.
- Private streams (`reg`) check the worker cookie on the socket handshake, so `SocketIOClient`
  sends it.
- Results at the event (`streams:results`): the public `results` stream sends
  `results:init {items, stats}` (every driver with RM's places) and `results:update {items, stats}`,
  where a driver already sent comes with `id` and only the fields that changed (a new one whole,
  with `carNumber`). The public `runs` stream starts with the last 50 finished runs; the rest come
  from `GET /events/:id/runs?status=F&limit=&offset=` (`{items, total}`, at most 1000 a page).
  `GET /connect` (and `system:hello` / `system:status` on the socket) give the live event's
  `liveSync.liveUrl`, its live.axti.me page once published.

## The Results tab at an event
While the Event day tab is on an RM (a screen past Connect), the Results tab opens on that event's
results straight from RM (`LocalEventModel`, "At this event"): the open screen's event, else the
event RM is timing. It says where results come from ("Live from the event's timing" or "Live from
live.axti.me"). When RM can't be reached it keeps the last results and links to live.axti.me's
copy once the club published it there. Everything else in the tab comes from live.axti.me.

Following a car (`FollowedCars`, `FollowWatch`) is a list on the phone, per event (`followKey`). An
event's RM and its live.axti.me copy share one list once RM gives the `liveUrl`: entry ids are the
same on both (`FollowedCars.share`). While that event's results are open and live, each new run or changed run of a
followed car shows a banner with a haptic. Recency is judged by RM's `finishedAt` against the newest
run, never the phone's clock; the first seconds of watching only remember. Push with the app closed
waits on native push (A5b).

## live.axti.me API facts the Results tab relies on
Contract: AXtime/rm-live `conversion/sync-protocol.md`. All public GETs, no sign-in.
- On the platform address (`https://live.axti.me`): `GET /api/v1/live/clubs` → `{clubs: [{slug,
  name, shortName, url}]}` and `GET /api/v1/live/today` → `{events: [{club, name, …, url}]}`. Use each
  club's `url` as its address; never build it from the slug.
- On a club's address (the server picks the club by host name), every path under `/api/v1` too:
  `GET /api/v1/events?limit=` (newest first), `GET /api/v1/events/:pathId` → `{event, seq,
  participants, runs, stats}`, `GET /api/v1/standings` and `GET /api/v1/standings/:year`. RM worked out every place, gap and PAX time: the app sorts and
  formats only (`ResultsBoard`), and decodes every field with a default because RM 2.3 events
  and older RM 3s leave some out.
- Live updates: socket.io on the club's address, `join(pathId)` with an ack `{ok, seq}`, then
  `update {pathId, seq, full, removed, event, rows: [{kind, id, data}]}`. Apply only `seq + 1`;
  a gap, `full` or a reconnect means read the event again. At most 3 events per connection.
- Photos (A8): `GET /api/v1/events/:pathId/photos` → `{items: [{id, kind, url, thumbUrl, width,
  height, caption, credit, takenAt, participantIds}]}`, newest first, files on photos.axti.me (an
  empty list while photos are off). An `update` with `photos: true` means read the list again.
  `POST /api/v1/events/:pathId/photos/:id/report {reason: me|inappropriate|other, note}` is the
  one write the app makes to live: no sign-in, 10 an hour per address. App Store review wants a
  way to report shared photos, so keep it.
- Multi-day events (L22): each day is its own event. `event.multiDay` (`name, dayNumber,
  dayCount, pointsFrom, missingDay, days: [{dayNumber, date, name, pathId}]`, `pathId` null for a
  day not on live) and `notBack` (earlier days' drivers who didn't come back, with their last
  day's `dayNumber` and `pathId`) on `GET /events/:pathId`; `multiDay` and `combinedTop` on
  `GET /events`. Day 2 and later entries carry RM's combined places (`rankCombined*`,
  `combinedMs`, `dayBestMs`, `previousDayId`, …); RM's own `results` stream carries them too, so
  the board works at the event. Pushes leave `multiDay` out (`full: true` when the days change).
- Announcements and the run group on course: `event.announcements` (as RM's, with `runGroupId` only, no
  `runGroup`) and `event.currentRunGroupId`, on the event and in its updates. An event from before
  live had them has neither. Name the group on course only on the event's day, by the club's
  `timeZone` (`GET /api/v1/site` on the club's address), not the phone's.
- `-AXtimeLiveServer http://live.lvh.me:3000` points the app at a live server on your computer
  (run it with `RMLIVE_BASE_DOMAIN=lvh.me`); `lvh.me` is allowed over plain http for this.

## Commands
| Task | Command |
|---|---|
| Generate the Xcode project | `xcodegen generate` (`brew install xcodegen`) |
| Unit tests (newest iPhone + iPhone Duo simulators) | `scripts/test.sh` |
| Photo uploads against a server | see `AXtimeTests/LiveServerPhotoTests.swift` |
| End-to-end against a server (every role) | see `AXtimeUITests/LiveServerUITests.swift` |

If `xcodebuild` says Xcode isn't selected, either run
`sudo xcode-select -s /Applications/Xcode.app/Contents/Developer` or prefix commands with
`DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`.

Build with Xcode 27.1 or later (CI uses the `xcode-27` runner image). Older SDKs leave the app
in a phone-sized box on iPhone Duo's inner display. On Duo, lay out by size class and the space
given, never by orientation (the inner display ignores supported orientations) and never with
`UIScreen.main` (ambiguous with two displays); fold and unfold must not lose a screen's state.
A screen's model (its live stream and outbox) belongs to `AppModel.screens`, which keeps it while
the screen's route is on the path: never stop it in `onDisappear`, which also runs when the camera
covers the screen or a fold builds its views again.

Text size goes up to AccessibilityXXXL: a row of columns needs `AdaptiveRow` or `CarNumberRow`
(`LargeText.swift`), never a time or car number that can break in two. To look at every screen at a
size, in landscape too, run `LiveServerUITests.testScreenTour` (its settings are at the top of the file).

## Privacy
`AXtime/PrivacyInfo.xcprivacy` (Apple's privacy file), the app's part of axti.me's privacy page
(AXtime/public-website `privacy.html`), About's summary and the answers in
`docs/app-review-notes.md` say what the app collects. A change that sends or keeps something new
changes all four. Using one of Apple's "required reason" APIs (file dates, disk space, uptime)
needs an entry in that file too.

## Style
Small, readable code for volunteer contributors: plain SwiftUI, no architecture frameworks,
comments that say why. Keep user-facing text short and friendly.
