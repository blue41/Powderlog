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
| `Config` | `Info.plist` additions (background location, GPX and KML file types) and entitlements |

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
tool. It has not been run against a real `.slopes` file. When a file has actions, the imported day keeps Slopes'
run and lift boundaries (`segmentSource == "slopes"`) so counts match the Slopes logbook, and the import summary says
on how many days Powderlog's own detection would have counted the same number of runs. Location and sport are read
from the metadata on a best-effort basis because their attribute names are guesses.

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

Not done: there is no watchOS app, so live heart rate while recording only appears when Health passes readings to the
phone promptly, which in practice means a workout running on the watch. Background delivery is not used; new
workouts are picked up when the app comes to the front.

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
