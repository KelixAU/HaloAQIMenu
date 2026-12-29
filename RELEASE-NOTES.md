Halo AQI 1.3.4.

- The app is called Halo AQI now. The bundle, the DMG, the menus and the settings window all say "Halo AQI" instead
  of "Halo AQI Menu". Nothing else about it changes: the identifier is the same, so your settings, your key in the
  Keychain and the readings log carry over, and an update clears away a copy left under the old name.
- The app icon's outer ring now runs the same way as the ring the app draws, with the opening centred on the bottom:
  the fill starts at 7:30, the dim track ends at 4:30, and the two are 77 degrees apart. Only the ring changed; the
  tile, the glow and the centre dot are as they were.
- The ring in the menu card has a thicker line, 6 pt instead of 4.2, and a wider opening, 74 degrees instead of 44,
  so the icon's ring and the app's ring read the same. It also carries a soft glow in the band colour, clear in the
  middle and rising to a light halo at the ring, the way the icon does, and the AQI label sits a little lower under
  the reading.
- Settings notes wrap in full. The height of each note was measured edge to edge, but the label draws its text a
  point or two inside its frame, so a note that only just fitted lost its last line. In General the Menu bar and
  Trend notes and the Credit and terms note were cut off at the end, and the Location and AQI Alert notes were next
  in line. Every note in every tab is measured the way it is drawn now, with room for the last line.
- The window measures itself again when it opens, after the status lines are filled in, so a longer line, such as
  an update result or a login item error, cannot push anything out of view.

What the app is and what it does is in the README.

Readings come from IQAir or the World Air Quality Index Project, whichever key you add. No account, no analytics,
no server of its own, and the app's log stays on your Mac.

The DMG is ad-hoc signed and not notarised, so macOS blocks the first launch until you allow it in System Settings,
Privacy & Security, Open Anyway. OPEN-ME-FIRST.txt inside the DMG has the steps.

WAQI data is credited in the app to the World Air Quality Index Project and the originating agency, as its terms
require.
