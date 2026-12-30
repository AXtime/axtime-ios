# App Store listing

What to fill in on App Store Connect for version 1.0.0. The notes for Apple's reviewer and the App
Privacy answers are in [app-review-notes.md](app-review-notes.md).

## App information

| Field | Value |
|---|---|
| Name (30 characters at most) | AXti.me |
| Subtitle (30 at most) | Autocross timing and results |
| Bundle ID | `me.axti.app` |
| SKU | `axtime-ios` |
| Primary language | English (U.S.) |
| Category | Sports; second: Utilities |
| Privacy policy | https://axti.me/privacy.html |
| Price | Free, no in-app purchases |
| Content rights | Yes, it shows third-party content, and we have the rights: clubs publish their own results, and whoever sends a photo confirms they took it or may share it, and that the club may show it |

## Version 1.0.0

**Support URL:** https://github.com/AXtime/axtime-rm/discussions

**Marketing URL:** https://axti.me

**Copyright:** the year and the name the developer account is in, such as `2026 Your Name`

**Promotional text** (170 at most):

> Run your autocross event from your pocket: count cones, line up cars, check drivers in and pass tech. Or just follow the results live.

**Keywords** (100 bytes at most):

> autocross,solo,motorsport,timing,results,cones,racing,car club,tech inspection,PAX,registration,grid

**Description** (4,000 characters at most):

> AXti.me is the free companion app for autocross events run with AXti.me RM, the open source registration and timing software for clubs.
>
> FOLLOW THE RESULTS
> See live results as cars finish, season standings and event photos from clubs on live.axti.me. No account needed. Follow a car and the app shows each of its runs while its results are open.
>
> HELP AT THE EVENT
> Volunteers join the event's Wi-Fi and sign in to their job with the PIN from the organizer.
>
> • Cone Counter: big buttons for cones, DNF and off course, as cars come through.
> • Car Queuer: type a number, tap, and the car is in line. Move cars up or down, or take them out.
> • Tech Inspector: pass a car, or fail it with a note for the driver. Works out of Wi-Fi range too.
> • Registration: check drivers in, fix a number or class, and add walk-ups.
> • Photos: send pictures from the event, if the club allows it. The club's photographer can check them in the app.
>
> MADE FOR THE PADDOCK
> Event jobs need no internet, only the event's own Wi-Fi. If the Wi-Fi drops, your changes wait and send themselves when it's back. Cars can be found by scanning the code on their label.
>
> TRY IT NOW
> Not at an event? Tap "Try the demo" for a made-up club with cars running all day.
>
> Event jobs need a club that uses AXti.me RM. No accounts, no ads and no tracking. The app is open source and made by volunteers.

## Screenshots

Apple needs a large iPhone set (Pro Max size) and a 13-inch iPad set, with no transparency. They show
made-up data from RM's demo club.

- **iPhone Pro Max** (1320 × 2868): `app-store/iphone-max-1-results.jpg` to `iphone-max-6-driver.jpg`,
  in that order.
- **iPhone Pro** (1206 × 2622): `app-store/iphone-1-results.jpg` to `iphone-6-driver.jpg`, in that order.
- **iPad 13-inch** (2064 × 2752): `app-store/ipad-1-results.jpg` to `ipad-6-driver.jpg`, in that order.
- **iPhone Duo:** optional until April 2027, by Apple's page. Inner display (2853 × 2007, landscape):
  `app-store/duo-inner-1-results.jpg` to `duo-inner-6-driver.jpg`. Outer display (1398 × 2034):
  `app-store/duo-outer-1-results.jpg` to `duo-outer-6-driver.jpg`.

To take them again, run `LiveServerUITests.testScreenTour` (its settings are at the top of the
file) and set the simulator's clock first: `xcrun simctl status_bar booted override --time 9:41`.
On iPhone Duo's inner display the test's pictures come out black: take them with
`xcrun simctl io <device> screenshot --display=3 <file>.png` while it runs, and hide the club list
for the results.

## Age rating

Answer from what the app does; Apple works out the rating (4+ expected).

| Question | Answer |
|---|---|
| User-generated content | Yes: event photos with captions, which the club can check first |
| Messaging and chat | No: announcements go one way, from the organizers |
| Social media, advertising, unrestricted web access | No |
| Parental controls, age assurance | No |
| Violence, sexual content, language, drugs, horror, medical | None |
| Gambling, contests, loot boxes | None |

## Submitting

1. Enroll in the Apple Developer Program, and sign the free apps agreement in App Store Connect.
2. Create the app in App Store Connect with the bundle ID above, and fill in this page.
3. In Xcode, pick the team under Signing & Capabilities, then Product > Archive, and Distribute App
   to App Store Connect. `xcodegen generate` forgets the team, so pick it after that. For each
   new upload of the same version, raise `CURRENT_PROJECT_VERSION` in `project.yml`.
4. Try that build through TestFlight on a real phone and iPad.
5. Go through "Before submitting" in [app-review-notes.md](app-review-notes.md).
6. Say under Digital Services Act whether you're a trader. The app can't be in EU stores without it.
7. Add the build to version 1.0.0, and submit it for review.
