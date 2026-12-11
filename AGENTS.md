# AGENTS.md

Notes for AI coding agents (and people) working on this repository.

## What this is
**AXti.me for iPhone and iPad**: a native SwiftUI app for autocross event-day volunteers. It
connects to an [AXti.me RM](https://github.com/AXtime/axtime-rm) server on the event's local
Wi-Fi, signs in with a per-event role PIN, and shows that role's screen (first: Cone Counter).

## Non-negotiables
1. **License: MPL-2.0.** Every Swift file starts with `// SPDX-License-Identifier: MPL-2.0`.
2. **Never copy code from AXti.me RM** (AGPL-3.0) or its predecessor. Read RM to learn its HTTP
   and socket.io API and its behaviour, then write new Swift code.
3. **Dependencies:** prefer none. If one is truly needed: MIT, BSD, Apache-2.0 or MPL-2.0 only,
   added via Swift Package Manager, and justified in the PR.
4. **Writes go over HTTP** (`/api/v1`, `Content-Type: application/json`). The socket only
   receives pushes from RM, except `stream:join` / `stream:leave` subscriptions.
5. **Offline-first event day:** no internet calls, ever. Everything talks to the local RM server.
6. **Swift 6 strict concurrency**, iOS 17+, Observation (`@Observable`). UI state is `@MainActor`.

## Layout
```
AXtime/App        app entry, navigation (AppModel, Route)
AXtime/Net        RM HTTP client, API models, address parsing
AXtime/Realtime   socket.io v4 client (Packets, SocketIOClient), stream subscriptions + seq
AXtime/Connect    connect screen: Bonjour, QR scan, typed address, recent servers
AXtime/SignIn     event picker, role + PIN sign-in
AXtime/Cones      Cone Counter screen, model, outbox
AXtimeTests       unit tests (Swift Testing)
AXtimeUITests     opt-in end-to-end test against a running RM server
```

## RM API facts this app relies on
- Default port 5181. `GET /api/v1/health` checks a server; `GET /api/v1/clubs`,
  `/clubs/:id/events`, `/events/:id`, `/events/:id/participants` (public view) are public reads.
- `GET /events/:id/worker-roles` lists roles with a PIN; `POST /events/:id/worker-login`
  `{role, pin}` sets the `axt_sid` cookie (kept by `HTTPCookieStorage.shared`).
- `PUT /runs/:id/cones` with `{delta: 1|-1}` or `{station, cones, penalty}`.
- socket.io: emit `stream:join {eventId, stream, seq?}` with an ack; then `<stream>:init` and
  changes, each with a per-event-and-stream `seq`. A gap means rejoin without `seq` for a fresh
  snapshot. Listen to every message of a joined stream (`runs:init/upsert/remove`,
  `queue:init/update`), even ones you ignore.

## Commands
| Task | Command |
|---|---|
| Generate the Xcode project | `xcodegen generate` (`brew install xcodegen`) |
| Unit tests | `scripts/test.sh` |
| End-to-end against a server | see `AXtimeUITests/LiveServerUITests.swift` |

If `xcodebuild` says Xcode isn't selected, either run
`sudo xcode-select -s /Applications/Xcode.app/Contents/Developer` or prefix commands with
`DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`.

## Style
Small, readable code for volunteer contributors: plain SwiftUI, no architecture frameworks,
comments that say why. Keep user-facing text short and friendly.
