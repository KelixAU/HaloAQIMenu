# Halo AQI

A small macOS menu-bar app for air quality. It shows the US AQI in your menu bar and a ring, a trend arrow, a chart and the pollutant breakdown when you click it. It reads IQAir or the World Air Quality Index Project, whichever key you add. It is free and open source under the MIT licence, and you are welcome to pass it on.

![The menu](docs/menu.png)

![The alert](docs/alert.png)

## Install

1. Open [Releases](../../releases/latest) and download the `.dmg`.
2. Open the DMG and drag **Halo AQI** into **Applications**.
3. Open it from Applications. It lives in the menu bar, top right.

The first launch is blocked by macOS because the app is not notarised by Apple. That is expected for a free build from GitHub. Open **System Settings → Privacy & Security**, scroll down, click **Open Anyway**, then **Open** in the prompt. The full note is in `OPEN-ME-FIRST.txt` inside the DMG.

Then paste a key (see below). You can let it follow where you are, or type a city instead.

**Requirements:** macOS 11 or later, Apple silicon or Intel.

## Keys

You need one key, for the provider you want to use. Both are free.

- **IQAir**: create a key at [dashboard.iqair.com](https://dashboard.iqair.com). The free Community plan is for personal use.
- **WAQI**: request a token at [aqicn.org/data-platform/token](https://aqicn.org/data-platform/token).

Add it in **Settings → Provider**. It is stored in your own Keychain, never in a file, and the app talks only to the provider whose key you added. Adding both lets you switch source from the menu.

## What it shows

- **The ring** carries the reading, labelled AQI, filled to scale in the colour of the band the air is in now, with a soft glow in the same colour, and a trend arrow on its shoulder: north-east when the air is getting worse, south-east when it is getting better, flat when it has not really moved.
- **The band** as coloured words ("Moderate", "Unhealthy for sensitive groups") and the distance to the station the reading came from.
- **A 24-hour or 7-day chart** of the readings this Mac collected. Neither provider sends history, so the app keeps its own log, one reading per check, and draws real gaps as gaps.
- **Pollutants as plain figures** for every pollutant the provider sends, each with its AQI score, with only the main one in the band's colour.
- **The weather**, if you leave it on: the condition and its symbol, the feels-like temperature, and the actual temperature and humidity beside it. It is model data for your area from Open-Meteo, not a reading from a station down the road, and it is credited with a link where it is shown.
- **Eight menu bar styles**, in Settings: ring + AQI, plain AQI + number, ring + number, open gauge + number, dot + number, number only, number + trend, and worst pollutant. The ring, the gauge and the dot take the band's colour, so the bar still tells you at a glance.
- **Source, station, measurement time** and the data credit, with the source row opening the provider's site.

## Alerts

Settings → AQI Alert. Two thresholds, each with its own number:

- **over** a number you choose, default 100;
- **under** another, off until you tick it, default 50, so you hear when clean air comes back.

A banner appears in the top right when a new reading crosses either one. It stays about 12 seconds, closes with its cross, and opens the menu when clicked. It stays quiet while the reading stays on the same side, and never repeats within 15 minutes. The menu row shows the state and opens the same tab.

## Updates

The app checks this repository's releases shortly after launch and once a day. When a newer version exists, the menu shows **Update to x.y.z…**: one click downloads the DMG, replaces the app and relaunches it. Nothing is downloaded except from GitHub.

Because every build is ad-hoc signed, macOS asks for **Keychain access again after an update**, exactly as it does after a rebuild: the app is identified by a hash of that exact build, and the key you saved belongs to the build that saved it. The next time it needs the key, macOS asks once whether Halo AQI may use it; **Always Allow** covers that version. It may also ask for location permission again, since the app is not notarised.

## Privacy

No account, no analytics, no server of its own. The app talks to the provider (or providers) whose key you add, to `api.open-meteo.com` for the weather if you leave that on, to GitHub to check for updates, and to Apple's geocoder when you type a city. It keeps one small log of its own readings on your Mac at `~/Library/Application Support/HaloAQIMenu/history.json` for the chart, and that file never leaves the Mac.

## Credit and terms

IQAir data comes from [IQAir](https://www.iqair.com). WAQI data comes from the [World Air Quality Index Project](https://waqi.info) and the agencies named under each reading, and is credited in the app as WAQI's terms require. WAQI's terms do not allow selling the data, using it in paid apps, or redistributing it as archived data.

Weather data by [Open-Meteo.com](https://open-meteo.com), used under [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/). It is forecast model output for the area around you, not a measurement from a nearby station, so treat it as an outlook rather than a reading.

Both providers' numbers are shown on the US AQI scale. Times are the provider's measurement time, shown in your Mac's time zone.

## Build from source

No Xcode project, just Swift and the command line tools.

```sh
bash check.sh      # the logic tests, no AppKit needed
bash build.sh      # builds "build/Halo AQI.app" for this Mac
open "build/Halo AQI.app"
```

`bash make-dmg.sh` builds a universal app (Apple silicon and Intel) and packages it as a DMG, which is what the release workflow runs on a tag.

## Licence

MIT. See [LICENSE](LICENSE). Read it, change it, share it, and passing the DMG on to someone else is fine. The only
conditions come from the data sources: WAQI's terms do not allow selling the data, using it in paid apps, or
redistributing it as archived data.
