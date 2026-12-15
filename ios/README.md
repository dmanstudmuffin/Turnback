# Turnback: a turnback decision aid for one airplane

An iPhone app that watches your departure climb and tells you, live, whether a turnback to the
runway is possible after an engine failure, or whether you must **LAND AHEAD**.
It is set up for a single aircraft: a **Van's RV-14A**. The defaults come from Van's figures: best glide 84 KIAS, Vy 95 KIAS, 1,500 fpm at gross, 630 ft ground roll.
Van's publishes **no glide ratio**, so the 9.5:1 default is an estimate. Measure yours, and your turn loss, and enter them in the **Aircraft** tab.

> Advisory only. If in doubt, land ahead.

## What it does
- **Fly tab.** A big status banner:
  - **ARMED**: on the runway. Shows the planned turnback altitude for this runway and wind.
  - **LAND ON RUNWAY** (blue): there is still enough runway ahead of you.
  - **LAND AHEAD** (red): below the height you need to turn back.
  - **LAND AHEAD, turnback in N ft** (amber): within 150 ft of it.
  - **TURNBACK OK** (green): you have enough height to turn and glide to the departure end, with margin to spare.
- Voice callouts ("Turnback available" / "Land ahead") that play through your headset, plus haptics.
- Height above the runway comes from the iPhone **barometer**, zeroed when you arm on the runway. GPS altitude is the fallback.
- Position and groundspeed come from **GPS**. The runway heading is learned from GPS during the takeoff roll.
- **Automatic weather from your location.** It uses the nearest METAR within 30 nm from aviationweather.gov. If there's no station nearby, it uses a weather-model estimate from Open-Meteo. Neither needs an API key.
  - Weather refreshes every 10 minutes and has a manual refresh button. Fetch it on the ramp, because you may have no data connection in the air.
  - **Auto wind:** works out the headwind component from the wind and the runway's TRUE heading (METAR wind is true). It is conservative: it uses the worse of steady wind and gust, and counts a variable wind as a tailwind.
  - Touch the stepper to switch to manual wind. Tap **Auto** to go back.
  - **Density altitude** comes from temperature and altimeter setting. It's used for true airspeed and to derate the climb rate by about 5% per 1,000 ft.
- **Measure turn loss.** A start/stop tool to measure, at altitude, how many feet your airplane really loses in the turnback maneuver. It keeps a list of trials and uses the worst one.
- **Runways tab.** Save your home runways (threshold position, true heading, length, elevation).
- **Simulate a departure.** Ground practice that flies a fake climb at 2x speed, so you can see the display work.

## Automatic runway detection
- A built-in database of about 35,000 runways (OurAirports, public domain) is bundled in `Turnback/runways.json`.
- On the ground the app shows the airport you're at and the wind-favored runway it's planning for.
- **Auto-arm.** When you accelerate through 30 kt on a runway, within 2 minutes of being stopped and near field elevation, the app works out which runway it is. It then arms itself and zeroes the height.
  - On runways with surveyed ends, it matches your position and direction exactly, and the far end is exact.
  - On other runways (grass and small strips), it matches your track to the runway heading. It takes the point where your roll began as the start, and the database length for the far end, which is then an estimate shown in orange. Save that runway once to make it exact.
- Saved runways always win over the database. After landing (below 25 kt, below 100 ft) it disarms, ready for the next takeoff.
- You can still arm by hand. The Arm screen lists the runways at the airport you're at, your saved runways, and the capture option.

## EFIS data over Wi-Fi (EFIS tab)
- The app listens for **GDL90 on UDP port 4000**, the format EFIS Wi-Fi adapters send to ForeFlight. It also sends ForeFlight's discovery message, so adapters that wait for it start sending.
- **Ownship report:** EFIS GPS position, groundspeed and track replace the phone's GPS. **Pressure altitude** becomes the height source (25 ft steps).
- **ForeFlight AHRS message:** IAS and TAS. During the climb, **TAS − groundspeed = the measured headwind** along your track. In Auto wind, the worse of the measured and weather values is used.
- Whatever isn't sent falls back to phone GPS and barometer. Height sources hand over smoothly if the EFIS connects or drops mid-flight.
- The EFIS tab shows exactly which fields your EFIS sends. Check it on the ground on your first session.
- iOS will ask to **find devices on your local network**. Tap Allow.

## How the decision is made
```
needed height AGL = measured turn loss
                  + (distance to the departure end of the runway + turn radius) / effective glide ratio × (1 + glide buffer %)
                  + extra altitude buffer
                  (never less than your personal minimum)

effective glide ratio = glide ratio × (TAS + departure headwind) / TAS
```
The planned turnback altitude assumes a straight-out climb at your climb speed and climb rate, starting at liftoff (after the takeoff ground roll).
It shows **NONE** when your climb angle is shallower than your glide back. In that case every foot you climb puts you farther from the runway than you can glide.
With the RV-14A defaults, a sea-level day gives a window from about 700–1,000 ft AGL. On hot, high days the window can disappear, because the derated climb gets close to the glide angle.
The answer depends heavily on your real glide ratio and climb rate, so measure them.

## Build it (you need a Mac with Xcode 15 or later)
**Option A: XcodeGen (quickest)**
```bash
brew install xcodegen
cd Turnback
xcodegen            # creates Turnback.xcodeproj from project.yml
open Turnback.xcodeproj
```
**Option B: by hand**
1. In Xcode, choose File > New > Project > iOS App. Name it `Turnback`, set Interface to SwiftUI, and set the minimum iOS version to 17.
2. Delete the generated `ContentView.swift` and `TurnbackApp.swift`. Drag in everything from `Turnback/`, including `Views/` and **`runways.json`**. Tick "Copy items if needed" and the Turnback target.
3. Target > Info, add:
   - `Privacy - Location When In Use Usage Description`
   - `Privacy - Motion Usage Description`
   - `Privacy - Local Network Usage Description`

**Put it on your iPhone**
1. Plug the phone in and select it as the run destination.
2. Under Signing & Capabilities, choose your Apple ID team and change the bundle ID to something unique.
3. Press Run.

A free Apple ID works, but the app expires after 7 days. A paid developer account lasts a year.

## Before you trust it
1. Enter your POH numbers: best glide, glide ratio, Vy, a realistic climb rate, and takeoff ground roll.
2. With an instructor, at 3,000 ft AGL or higher, fly the turnback maneuver several times in each direction, using **Measure turn loss**. Use the worst trial.
3. Save your home runway, and check the heading (TRUE) and length.
4. Watch the display on a few normal departures before you rely on it.
