Halo AQI Menu 1.3.3, the first public release.

Halo AQI Menu is a small macOS app that sits in the menu bar and tells you what the air is like where you are. It was
built for my own Mac and used privately until now; this is the first time it is public. It is free, it is open source
under the MIT licence, and you are welcome to share it.

## What it is for

Air quality is one of those things you only think about when it is bad. This puts the number where you already look,
so you notice without opening a website: a glance tells you whether the air is good, whether it is getting worse, and
whether it is worth opening the window.

## What it shows

- The current US AQI in the menu bar, as a number with AQI lettering by default. You can switch to the lettering in
  the band's colour, to a colour dot with the number, or to the number alone.
- Click it for a card: the reading in a ring, filled to scale and coloured for the band it is in, a trend arrow on its
  shoulder, the band in words, one plain line saying what it means for you, and how far away the station is.
- A 24-hour or 7-day chart. Neither provider sends history, so the app keeps its own log: one reading per check,
  about every 30 minutes, kept for 7 days, on your Mac. Where a reading is missing the line is dotted rather than
  filled in.
- A square for every pollutant the provider reports, each with its own AQI score.
- Alerts. One banner when the air goes over a number you choose and, if you want it, another when the air comes back
  under a second number. It stays quiet while the reading stays on the same side, and it never repeats within 15
  minutes.

## Where the numbers come from

You choose the source and supply the key, so nothing is preconfigured and there is no account:

- IQAir (iqair.com), whose Community plan is free for personal use;
- or the World Air Quality Index Project (waqi.info), where a token is free to request.

The key is kept in your own Keychain, never in a file. The app talks to the provider (or providers) whose key you
add, to GitHub to check for updates, and to Apple's geocoder when you type a city. There is no account, no analytics
and no server of its own, and the readings log never leaves your Mac.

AQI is shown on the US scale, in your Mac's time zone. WAQI data is credited in the app to the World Air Quality
Index Project and the agencies named under each reading, as its terms require; WAQI's terms do not allow selling the
data, using it in paid apps, or redistributing it as archived data.

## Settings

Four tabs, General first:

- General: menu bar style, chart range, open at login, the update check, and the version.
- Provider: which source, and its key.
- Location: follow where you are, or type a city.
- AQI Alert: the two thresholds.

## Updates, licence and sharing

The app updates itself from this repository's releases: the menu offers the new version, downloads it, replaces the
app and relaunches it. It is open source under the MIT licence, which is in the repository and in the DMG: read it,
change it, share it. Passing the DMG on to someone else is fine.

## Installing

Download the DMG, open it, drag HaloAQIMenu into Applications, and open it. It needs macOS 11 or later, on Apple
silicon or Intel.

The app is ad-hoc signed and not notarised, so macOS blocks the first launch until you allow it in System Settings,
Privacy & Security, Open Anyway. OPEN-ME-FIRST.txt inside the DMG has the steps. Each build carries its own ad-hoc
identity, so macOS asks for Keychain access again after an update; Always Allow covers that version.
