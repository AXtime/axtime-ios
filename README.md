# AXti.me for iPhone and iPad

A native iOS and iPadOS app for autocross event-day volunteers. It connects to an
[AXti.me RM](https://github.com/AXtime/axtime-rm) server on the event's local Wi-Fi, signs in
with the per-event role PIN, and gives each role a screen made for a phone or tablet in the
paddock or out on course.

The first role is the **Cone Counter**: cars appear as they come off course, with big +/−
buttons, DNF and off course, undo, and taps that wait and send in order when the Wi-Fi drops.

## Status

Early. Built in small slices; see the open pull requests.

## Build

Needs Xcode 16 or later (iOS 17 deployment target, Swift 6) and
[XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`).

```bash
xcodegen generate
open AXtime.xcodeproj
```

Run the tests:

```bash
scripts/test.sh
```

To try it against a server, run AXti.me RM on your Mac (`npm ci && npm run dev`, then the setup
wizard and `npm run demo`), make worker PINs for the demo event, and in the simulator choose
**Enter address** and type `localhost:5181`.

See [CONTRIBUTING.md](CONTRIBUTING.md) to help, and [AGENTS.md](AGENTS.md) for AI coding agents.

## License

[Mozilla Public License 2.0](LICENSE). Every source file starts with
`// SPDX-License-Identifier: MPL-2.0`.

AXti.me RM itself is AGPL-3.0. This app talks to it only over its HTTP and socket.io API and
contains none of its code.
