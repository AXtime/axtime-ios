# App Review notes

Text for the **Notes** box under App Review Information in App Store Connect. Paste everything
between the lines. Sign-in information: choose "Sign-in required" off; the demo needs no account.
Keep it in step with the app and with RM's public demo (`docs/public-demo.md` in AXtime/axtime-rm).

---

AXti.me is the free companion app for AXti.me RM, the open source software that autocross
(timed motorsport) clubs use to run an event. At an event, the club's RM runs on a laptop at the
track, usually with no internet, and volunteers use this app on the laptop's local Wi-Fi to do
their jobs: count cones hit by each car, line cars up at the start, check cars in, and pass cars
through tech inspection. The app has no accounts and no in-app purchases; volunteers sign in to
their job for the day with a 6-digit PIN that the event's organizers give them.

Because the app needs a club's RM on the local network, we run a public demo on the internet for
you to try it:

1. Open the app and tap **Try the demo**, at the top of the first screen.
2. You'll see the demo event and its jobs, each with what it does and its PIN beside it. Tap a
   job to sign in; there's nothing to type.
   The PINs are: Registrar 222222, Car Queuer 333333, Cone Counter 444444, Tech Inspector
   555555, Worker Check-in 666666. (A Time Keeper works on the laptop itself.)
3. Try **Car Queuer** first: cars on course move by themselves as the demo's timer runs, and you
   can add cars to the line from the search box. **Cone Counter** adds cones to those runs,
   **Tech Inspector** passes or fails cars, and **Registrar** checks drivers in.

The app runs on iPhone and iPad, and on iPhone Duo on both displays: open, the Results tab shows
its list of clubs beside the results and the Car Queuer shows the search beside the line of
cars; folding keeps what's on screen.

Everything in the demo is made up: the club, the drivers and the cars. The app shows "Demo club,
made-up data" on every screen while connected to it. The demo starts over after its last heat and
at midnight; that signs you out, and the app goes back to the list of jobs so
you can sign in again.

Things the demo can't show:

- The timing hardware (start and finish beams) is connected to the laptop at a real event; in the
  demo a simulated timer produces the runs.
- Car and event photos are turned off in the demo, because it accepts no uploads from the
  public.
- "On this Wi-Fi" finds a club's laptop on the local network (Bonjour), and "Scan QR code" reads
  the code on the laptop's screen or on a car's label. Neither has anything to find away from an
  event, so the camera and local network permissions go unused in the demo.

Photos people share: the club decides who may send them, and can have every photo checked before
anyone sees it. Its photographer can hide, reject or fix a photo and block its sender in the app.
Photos a club publishes on live.axti.me have a Report button in the Results tab.

Source code: https://github.com/AXtime/axtime-ios (MPL-2.0) and
https://github.com/AXtime/axtime-rm. Contact: through the support URL on this listing.

---

## App Privacy answers

For **App Privacy** in App Store Connect. They match `AXtime/PrivacyInfo.xcprivacy`. Privacy policy
address: https://axti.me/privacy.html

Apple counts data as collected when it leaves the device and the developer can keep it. The app
sends what people enter to the club's own computer, which we can't see. It can reach the servers we
run in four ways: a published event on live.axti.me, the club's photo copies and cloud backups there
(encrypted, with a key the server holds), a photo report, and the public demo at demo.axti.me.
Tracking: **No** for all. Purpose: **App Functionality** for all.

| Data type | Linked to the person | What it is |
|---|---|---|
| Photos or Videos | Yes | Event photos a person chooses to send, and cars' photos taken at check-in or tech. The club decides which show on live.axti.me and whether someone checks them first. |
| Name | Yes | The credit on a photo, if typed, and drivers' names a check-in volunteer enters. |
| Other User Content | Yes | A photo's caption, car tags and time, tech notes, and the note on a photo report (that one is sent without a name). |

Not collected: location (removed from photos before they're sent), contacts, identifiers, usage or
crash data. Followed cars and starred clubs stay on the device.

## Before submitting

- The build carries `ITSAppUsesNonExemptEncryption: false`: the app only uses iOS's own https.
- axti.me's privacy page has its "The AXti.me app" part; About links straight to it.
- https://demo.axti.me/api/v1/connect answers with `"publicDemo": true`, and stays up until the
  review is over: without it a reviewer can't see any job.
- Try the demo works from a phone that isn't on a club's Wi-Fi.
