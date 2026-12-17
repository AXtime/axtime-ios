# AXti.me for iPhone and iPad

A native iOS and iPadOS app for autocross event-day volunteers. It connects to an
[AXti.me RM](https://github.com/AXtime/axtime-rm) server on the event's local Wi-Fi, signs in
with the per-event role PIN, and gives each role a screen made for a phone or tablet in the
paddock or out on course.

Roles so far:
- **Cone Counter**: cars appear as they start and come off course, with big +/− buttons, DNF
  and off course, undo, and taps that wait and send in order when the Wi-Fi drops.
- **Car Queuer**: type a car number (or name) and tap to queue it; see who's on course and
  who's next; move cars up and down the line or take them out. Built for an iPad at the grid.
  When the event only queues checked-in (or teched) cars, drivers who aren't ready are tagged
  and a tap says where to send them. The session and run group on course show at the top, and a
  driver from another run group is tagged and asked about ("Queue anyway?") before queuing.
- **Tech Inspector**: find a car, pass it, or fail it with a note for the driver; see who's
  still waiting. Works out of Wi-Fi range: load the list at the trailer, walk the paddock, and
  results are sent (and new entries pulled) once back in range, even if iOS closed the app.
- **Registration check-in** (Registrar or Worker Check-in PIN): find a driver by number or
  name, check them in with one tap, mark paid, fix their number, class, run group or car, and
  (Registrar) add a walk-up.

- **Car photos** (when the club uses photos): Registration, Worker Check-in and Tech take a photo
  of the car; every desk and the Car Queuer see it beside the entry, and a tap shows it large.
- **Event photos** (when the club uses photos): anyone at the event sends photos, with the cars in
  them tagged, and sees when they're shown. The Photographer PIN also checks other people's:
  approve several at once, or open one to fix its caption and tags, hide it or reject it.

Every change shows at once and waits to send if the Wi-Fi drops, photos too.

## Status

Early. Built in small slices; see the open pull requests.

## Build

Needs Xcode 27.1 or later (iOS 17 deployment target, Swift 6; the iOS 27.1 SDK is what lets the
app fill the inner display of the foldable iPhone Duo) and
[XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`).

```bash
xcodegen generate
open AXtime.xcodeproj
```

Run the tests (on the newest iPhone simulator, and on the iPhone Duo simulator too):

```bash
scripts/test.sh
```

The app icon is drawn by `swift scripts/app-icon.swift`, the orange chevron of axti.me as a
vector. Change it there and run it again rather than editing the PNGs.

To try it against a server, run AXti.me RM on your Mac (`npm ci && npm run dev`, then the setup
wizard and `npm run demo`; the demo event's role PINs are in RM's `docs/demo.md`), and in the simulator choose
**Enter address** and type `localhost:5181`.

**Try the demo** on the Connect screen opens the public demo at demo.axti.me, a made-up club
whose cars run by themselves (App Review uses it: [docs/app-review-notes.md](docs/app-review-notes.md)).
To try that button against your Mac, start RM as a public demo
(`AXTIME_PUBLIC_DEMO=1 AXTIME_PORT=5191 AXTIME_DATA_DIR=<an empty folder> node server/src/cli.js start`)
and launch a debug build with `-AXtimeDemoAddress localhost:5191`. Release builds always use
demo.axti.me.

See [CONTRIBUTING.md](CONTRIBUTING.md) to help, and [AGENTS.md](AGENTS.md) for AI coding agents.

## License

[Mozilla Public License 2.0](LICENSE). Every source file starts with
`// SPDX-License-Identifier: MPL-2.0`.

AXti.me RM itself is AGPL-3.0. This app talks to it only over its HTTP and socket.io API and
contains none of its code.
