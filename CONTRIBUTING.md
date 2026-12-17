# Contributing

Thanks for helping! This app is built by and for autocross volunteers.

## Getting started
1. Install Xcode (27.1 or later) and XcodeGen: `brew install xcodegen`.
2. `xcodegen generate && open AXtime.xcodeproj`.
3. Run the tests with `scripts/test.sh`.
4. To try the app, run [AXti.me RM](https://github.com/AXtime/axtime-rm) on your Mac
   (`npm ci && npm run dev`, the setup wizard, then `npm run demo`; the demo event's role PINs
   are in RM's `docs/demo.md`), and connect the simulator to `localhost:5181`.

## Pull requests
- One change per PR, with tests for logic (parsing, protocol, state).
- Every Swift file starts with `// SPDX-License-Identifier: MPL-2.0`.
- Don't copy code from AXti.me RM or any AGPL/GPL project. Reading it to learn the API is fine.
- New dependencies need a reason and a permissive license (MIT, BSD, Apache-2.0, MPL-2.0).
- Say in the PR if an AI tool helped write it.

## Developer Certificate of Origin
By contributing you certify the [Developer Certificate of Origin 1.1](https://developercertificate.org/):
that you wrote the change or have the right to submit it under this project's license. Sign off
every commit:

```bash
git commit -s
```

which adds `Signed-off-by: Your Name <you@example.com>` to the message.

## License
Contributions are licensed under the [Mozilla Public License 2.0](LICENSE).
