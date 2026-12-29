# Changelog

## 1.3.5

- The reading sits on the ring's centre now, with the AQI label below it toward the gap, so the number looks centred
  rather than the number and the label together.
- The ring's glow is stronger: 34% at the ring's inner edge in a dark menu and 17% in a light one, still clear in the
  middle where the number sits.
- The line under the band name is gone. The card's two lines, the station and the band, are centred against the ring
  instead of hanging from the top of the card.
- The sentence under the chart is gone. The axis reads as two ends now: the clock time the log starts at on the left,
  "now" on the right, and "24h ago" or "7d ago" once the log covers the whole window.

## 1.3.4

- The app is called **Halo AQI**. The bundle, the DMG, the menus, the alerts and the settings window all say
  "Halo AQI" instead of "Halo AQI Menu". The bundle identifier is unchanged, so the settings, the Keychain entry and
  the readings log carry over, and an update removes a copy still sitting under the old name.
- The app icon's outer ring runs the same way as the ring the app draws, with the opening centred on the bottom: the
  fill starts at 7:30, the dim track ends at 4:30, and the two are 77 degrees apart, which leaves the same visible
  opening as the menu ring. Only the ring changed; the tile, the glow and the centre dot are as they were.
- The ring in the menu card is drawn with a thicker line, 6 pt instead of 4.2, and a wider opening, 74 degrees
  instead of 44, so the icon's ring and the app's ring read the same. That is as thick as fits in the 64 pt ring
  without crowding the reading.
- The ring carries a soft glow in the band colour, the way the icon does: clear in the middle where the number sits,
  rising to a light halo at the ring's inner edge, 22% on a dark menu and 11% on a light one. It is drawn inside the
  ring, so nothing is clipped and nothing crosses the track.
- The AQI label sits lower under the reading, with 3.5 pt of space instead of 1, so the number has room to breathe.
- Settings notes wrap in full. The height of each note was measured edge to edge, but the label draws its text a
  point or two inside its frame, so a note that only just fitted lost its last line: the Menu bar and Trend notes
  and the Credit and terms note in General were cut off at the end, and the Location and AQI Alert notes were next
  in line. Every note in every tab is now measured the way it is drawn, with room for the last line.
- The window measures itself again when it opens, after the status lines are filled in, so a longer line, such as
  an update result or a login item error, cannot push anything out of view.

## 1.3.3

First public release. The app was built and used privately before this, so there is no earlier public version to
compare it against and nothing to list as a change: the change log starts with the next version.

What the first public version is:

- A macOS menu-bar app showing the current US AQI, with a trend arrow, a 24-hour or 7-day chart of the readings this
  Mac collected, a score for every pollutant the provider sends, and air quality alerts.
- Reads IQAir or the World Air Quality Index Project, with your own key, kept in the Keychain.
- Settings in four tabs: General, Provider, Location, AQI Alert.
- Universal build (Apple silicon and Intel), packaged as a DMG on every tagged release.
- In-app updates from this repository's releases.
- Open source under the MIT licence.
