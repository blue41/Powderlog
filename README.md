# Powderlog

A ski and snowboard day tracker for iPhone, written in SwiftUI. It records a day on the hill, splits it into
runs and lift rides on its own, keeps a logbook with season and lifetime stats, replays days over 3D terrain,
and shows interactive trail maps built from OpenStreetMap.

## Run it

Open `Powderlog.xcodeproj` in Xcode 16 and run the `Powderlog` scheme on an iOS 17+ simulator or device.

In the simulator, **demo mode** is on by default: pressing Start plays back a simulated day at Cypress Mountain
about 24 times faster than real time, so the whole flow can be tried at a desk. Turn it off in Settings to use GPS.

Launch arguments, for demos and scripted checks:

| Argument | Effect |
| --- | --- |
| `-seedSample YES` | Fills the logbook with 13 simulated days across two seasons |
| `-startTab 0…4` | Opens on Record, Logbook, Resorts, Explore or Friends |
| `-testingTier 0…2` | Unlocks Free, Plus or Peak without a purchase |
| `-demoMode NO` | Records from GPS instead of the simulated day |
| `-importFile <path>` | Imports a file, or a folder of files, at launch |
| `-openDay <title>` | Opens the first day whose name starts with the text |
| `-healthSelfTest run` | Debug builds only: exercises the Apple Health round trip and writes `Documents/Powderlog/health-selftest.json` |
| `-healthSelfTest cleanup` | Debug builds only: removes everything the self-test put in Health and the logbook |

## Tests

```bash
cd PowderCore && swift test
```

The engine (run and lift detection, stats, GPX and KML, season maths, terrain maths, the day simulator) lives in
`PowderCore/` with no UI or CoreLocation dependency, so it tests on the Mac in under a second. The app compiles
the same sources directly; there is no package dependency to manage in the Xcode project.

## Layout

| Path | What is there |
| --- | --- |
| `PowderCore/Sources/PowderCore` | Engine: `Segmenter`, models, `ResortMap` and the Overpass parser, `GPX`/`KML`, the Slopes backup and zip readers, aggregates, heart rate and energy, `SkiDaySimulator` |
| `Powderlog/Record` | Location sources (GPS with barometer, simulated replay) and the recording engine and screen |
| `Powderlog/Logbook` | Season and lifetime stats, day and run detail, charts |
| `Powderlog/Replay` | 2D and 3D playback, and racing two runs |
| `Powderlog/Resorts` | Catalogue, resort pages, weather, conditions, the interactive trail map |
| `Powderlog/Explore` | Heatmap, terrain overlays, route planner, pins, routes and collections |
| `Powderlog/Friends` | Leaderboards and friends on the map (placeholder data) |
| `Powderlog/Premium` | Tiers, feature gating, StoreKit 2 purchase flow, paywall |
| `Powderlog/Services` | Network services, resort store, HealthKit bridge |
| `Powderlog/Health` | Apple Health screen, per-day Health card, heart-rate zones, the Debug self-test |
| `PowderlogWatch` | The Apple Watch app: live stats from the phone, start, pause and finish, and a workout that measures heart rate and energy |
| `Config` | `Info.plist` additions (background location, GPX and KML file types; the watch's workout background mode) and entitlements |

## Bringing history in from Slopes or another tracker

The import button on the Logbook (and Settings → Data) opens one screen with two ways in. Days already in the
logbook are skipped by time overlap, so both can be used, and repeated, without duplicates.

- **Apple Health.** One tap imports every ski, snowboard and nordic workout that has a route. Whether Slopes'
  workouts carry routes has not been confirmed; trying it is the test.
- **Files.** Choose files or a whole folder. Reads Slopes backup files (`.slopes`), GPX, KML, and zip archives of
  them. Slopes exports one recording at a time (Logbook → a day → ··· → Export As); no bulk export is documented.

A `.slopes` file is a zip holding `GPS.csv` and/or `RawGPS.csv` (no header: Unix time, latitude, longitude,
altitude, course, speed, two accuracy figures) and `Metadata.xml`, whose `Action` elements give each lift ride and
run. The format is not published; `PowderCore/Sources/PowderCore/SlopesFile.swift` is written from two public
write-ups by Slopes users and tested against the sample rows they published, plus archives made by the system `zip`
tool. It has since been run against 13 real exports written by Slopes builds 8988 to 9797 (7 days at 4 resorts,
recorded on an Apple Watch); those files are not in this repository, and the tests use made-up data in the same shape.

When a file has actions, the imported day is Slopes' day, not a re-measurement of its track:

- Runs and lift rides keep Slopes' boundaries and clock times (`segmentSource == "slopes"`), and each one keeps the
  `duration`, `distance`, `vertical`, `topSpeed`, `avgSpeed` and altitude range Slopes stored for it. The day's runs,
  lifts, vertical, distance, top speed and time on runs and lifts are sums of those, so they equal the Slopes logbook.
- The day's recorded time and peak altitude come from the file's `Activity` (`recordedTotals`); resting time is the
  recorded time less runs and lifts. Later recalculations (trail names arriving, heart rate from Apple Health) keep all of it.
- Slopes starts a new file each time recording is stopped and started again. Files from the same place and the same
  calendar day there (by the file's `timeZoneOffset`) that do not overlap are joined into one day, and a recording
  exported twice is used once. This happens within one import, so choose all of a day's files, or the folder, together.
- Still Powderlog's own on such a day: the day's average speed (worked out from Slopes' per-run figures; Slopes stores
  none for the day), steepest pitch, energy, and the speed and altitude charts, which are drawn from the GPS track
  and so can peak a little below the stated top speed or peak altitude.
- Current Slopes builds write the sport as numbers with no published list. `sport="1"` with `equipment="2"` is read
  as snowboard because that is what a snowboarder's exports contain; any other numbers fall back to the sport chosen
  in the app. A sport written as a word is read as before.

The import summary says on how many days Powderlog's own detection would have counted the same number of runs.

A GPX that stores each run and lift as its own track is joined back into one day. A day skied somewhere outside
the 42-resort catalogue gets its ski area looked up in OpenStreetMap so its runs can be named.

## Apple Health

Settings → Apple Health holds the whole connection. `Powderlog/Services/HealthService.swift` talks to HealthKit;
the maths that needs no HealthKit (merging heart rate into a track, zones, energy) is in
`PowderCore/Sources/PowderCore/Fitness.swift` and is unit tested.

What is written, per day:

- One workout (downhill skiing, snowboarding or cross-country skiing) with total descent, top and average speed.
- A segment event and a distance sample for every run, each with its descent, speeds and slope grade.
- The full route, every recorded point.
- Active energy, split across runs, lifts and breaks — only when no other device measured it.
- The day's id as the workout's external id, plus its title, notes and conditions, so saving again replaces the
  workout instead of adding one, and a deleted logbook can be rebuilt from Health.

What is read:

- Heart rate for the day's time window, merged into the track for the chart, zones and season summary.
- Active energy measured by a watch or other wearable, which replaces the estimate. The phone's own step-based
  figure and anything Powderlog wrote are ignored.
- Weight, date of birth, sex and resting heart rate, for energy and zones.
- Ski, snowboard and nordic workouts with routes from other apps, which can be imported as days.

Rules that keep Health's totals honest: heart rate is never written; energy another device measured is never written
again; a day is not saved automatically when a watch or another app already saved a workout for the same hours; days
imported from Health are never written back; deleting a day deletes the workout Powderlog saved for it.

Energy has three sources, shown on each day: measured (from Health), worked out from heart rate (Keytel et al.
2005, needs age), or estimated from time on runs, lifts and breaks. All three are active energy, so the number
matches what Health shows.

`-healthSelfTest run` checks all of this against the real HealthKit store by reading every write back. A simulator has
no watch, so the test plays one, writing tagged heart rate, energy and a snowboard workout that the app treats as
another device's. It has not been run against a real Apple Watch.

Background delivery is not used; new workouts are picked up when the app comes to the front.

## Apple Watch

`PowderlogWatch/` is a watchOS 10 app embedded in the iPhone app. The phone stays the recorder: it has the GPS track,
the barometer and the run detection. The watch adds three things.

- **Heart rate and energy.** While the phone records, the watch runs a workout session, which is what makes it measure
  heart rate every few seconds. Each reading is sent straight to the phone and stamped onto the track, so the live
  screen and the saved day have heart rate without waiting for Health to sync. Such a day is marked as having its
  heart rate from the watch, and Health's copy of the same data, which reaches the phone in pieces over the next
  minutes or hours, only fills gaps in it. The watch's active-energy figure replaces the phone's estimate when the
  day is saved.
- **Live stats on the wrist.** Speed, vertical, runs, time and the trail or lift name, pushed from the phone about
  every two seconds, plus heart rate from the watch itself.
- **Controls.** Start, pause, resume, finish and discard, from either device. Starting on the phone wakes the watch
  app; starting on the watch starts the phone.

One workout per day reaches Health, and the phone writes it, because only the phone has the route and the runs. The
watch's workout session is ended without saving a workout; the heart rate and energy it measured are stored in Health
by the watch regardless. A simulated (demo) day shows on the watch but never starts a workout there.

The messages between the two are defined and tested in `PowderCore/Sources/PowderCore/WatchLink.swift`
(`WatchLinkTests`), together with the rule for how the watch's workout follows the phone's recording.
`Powderlog/Services/WatchBridge.swift` is the phone's end and `PowderlogWatch/WatchModel.swift` the watch's.
`-watchAction start|pause|resume|finish|discard` on the watch app (Debug builds) presses that button a few seconds
after launch, for scripted checks.

Checked in a paired iPhone and Apple Watch simulator: starting from either device, live stats on the watch, pause,
resume, finish and discard from the watch, heart rate reaching the phone's live screen and the saved day, and the
watch's workout ending without a saved workout. Starting, pausing and resuming from the watch were also tried with
the phone app in the background, and recording carried on after the resume.

Not yet seen working: the simulator reports no active energy, so the energy hand-over has never carried a real
figure. Nothing here has run on a real watch. In particular, starting or resuming from the watch while the phone is
locked in a pocket depends on iOS letting the phone app begin location updates in the background with When In Use
access; the simulator allowed it, which does not show a phone will. Until that is tried on a device, start the day on
the phone.

Not done: the watch cannot record on its own with the phone left behind, and there are no complications.

## Data sources

- Trails and lifts: OpenStreetMap via the public Overpass API. © OpenStreetMap contributors, ODbL. The public
  server is shared and sometimes at capacity (the app retries); a shipping app should host its own extract.
  `Powderlog/Resources/demo_resort_map.json` is an extract for Cypress Mountain.
- Elevation and weather: Open-Meteo. The free tier is rate limited (about 600 elevation points a minute) and is
  for non-commercial use; a shipping app needs a paid plan or its own elevation tiles.
- Base maps and 3D terrain: Apple MapKit.

Coordinates in `Powderlog/Resources/resorts.json` are approximate centres used to search for trails nearby.

## What is real and what is a stand-in

Stats, the logbook, replays, trail maps, weather, import, export, Apple Health and the route planner run on real data
and real services. Recording and run detection have been exercised with simulated days, an imported GPX, and
tests that add phone-grade GPS error (5–10 m, drifting altitude); they have not yet been taken up a real lift,
and the simulator supplies no altitude, so a day on snow is the test that still matters. Three things need a server or a data agreement that this project does not have,
and are clearly labelled as placeholders in the app: friends and their leaderboards, condition reports from other
riders, and live lift status. Purchases use StoreKit 2 but no products exist in App Store Connect yet, so the
paywall offers a testing unlock instead.
