# Saved debriefs specification

## Summary

AeroGrid keeps every flight's debrief, so pilots can review earlier flights
at any time, including after the radio restarts. Saved flights are listed in
a new **Debrief history** dialog. An opened flight stays on the debrief bar
until it's dismissed, and its arrows step to the previous or next flight. Debrief charts show pauses and arming like the Chart panel.

## Goals

- Every completed flight's debrief is kept.
- Pilots can find and open any saved flight for the current model.
- Pilots can step between flights from an open debrief.
- Pilots can dismiss a debrief they're done with.
- Debrief charts show the flight the way the Chart panel does.
- A saved debrief looks the same as it did right after the flight.

## Requirements

### Saving

1. Every flight that produces a debrief is saved automatically. The pilot
   doesn't have to do anything.
2. A debrief is saved before it's shown. The debrief bar appears only once saving
   has finished.
3. Saving is part of preparing the debrief. The existing
   **PREPARING DEBRIEF n%** progress bar covers it, with no separate message.
4. The dashboard stays responsive while a debrief is being saved.
5. AeroGrid deletes a saved flight only when the pilot deletes it
   (requirement 25).
6. Saved flights survive restarting the radio and updating AeroGrid.
7. If a flight can't be saved, its debrief is still shown as usual, with a
   notice saying why. That flight won't appear in the Debrief history.

### Which model and dashboard a flight belongs to

8. Saved flights belong to the model they were flown with. Each model's
   Debrief history shows only its own flights.
9. A copy of a model starts with an empty Debrief history; it doesn't show the
   original model's flights. A new model never inherits flights left behind
   by another model.
10. If AeroGrid can't tell which model a flight belongs to, the flight isn't
    saved. The model's Debrief history explains why and what the pilot can do
    about it.
11. Each dashboard saves its own debrief of a flight, with its own tiles, and
    has its own Debrief history. Dashboards showing the same layout share one
    Debrief history and save each flight once.

### Debrief charts

12. Debrief charts show pauses and arming the same way the Chart panel does:
    a pause leaves a small gap with a faint line joining the values on either
    side, and triangles on the bottom axis mark each disarm and re-arm
    during the flight. With very many pauses a chart can run past its right
    edge, as on the Chart panel.
13. The charts cover the flight only, from its start to its end. A flight
    can include several disarm and arm cycles, for example when **Require
    receiver** keeps it open until the receiver disconnects; all of them
    appear in the one debrief, except a disarm and re-arm while recording is
    paused at the very start or end of the flight.
14. Missing telemetry breaks the line, as on the Chart panel.

### What a saved debrief shows

15. A saved debrief shows everything the debrief showed right after the
    flight: flight number, model name, date and time, flight time, every
    tile and series, statistics, charts with their pauses and markers, and
    threshold colors. A chart may differ by at most one pixel vertically.
16. A saved debrief keeps the tiles, statistics, thresholds and tile sizes
    it was recorded with. Later changes to Debrief setup or thresholds don't
    change it.
17. Opening a saved debrief takes no more than a few seconds, however long
    the flight was. While it opens, the debrief bar shows the same
    **PREPARING DEBRIEF n%** progress bar as when a debrief is generated.

### Debrief history

18. The AeroGrid menu has four tiles: **Model settings**, **UI setup**,
    **Debrief setup** and **Debrief history**. The menu fits every supported
    screen size.
19. The Debrief history is a standard EdgeTX dialog listing the dashboard's
    saved flights for the current model, newest first.
20. Each row shows the flight number, start date and time, flight time, and
    the flight's worst threshold level as a color. The worst level is the
    most serious threshold any series reached: normal, warning or critical.
21. The dialog opens straight away and adds flights as they're read, so the
    pilot never waits for the whole list. Scrolling reaches every flight;
    there are no pages.
22. Tapping a row offers **Open** and **Delete**. A flight that can't be
    opened offers **Delete** only. **Open** closes the dialog and the
    AeroGrid menu and shows the flight's debrief, open, on the debrief bar
    (requirement 37).
23. The Debrief history shows a clear message when:
    - the model has no saved flights yet: **No saved flights for this model
      yet.**
    - the model's settings are still loading: **Linking model settings...**
    - a flight is still being saved: rows are unavailable until it finishes.
    - the model can't keep a debrief history (requirement 10).
    - the saved flights can't be read from the SD card.
24. A flight that can't be opened stays listed, dimmed, with the reason:
    - **Damaged**: the saved flight can't be read. A flight is marked
      Damaged when its row can't be read, or when opening it fails.
    - **Saved by a newer AeroGrid**: opening it needs a newer AeroGrid.

    A row that can't be read shows the date and time from its file name.

### Deleting flights

25. The pilot can delete a saved flight from its row in the Debrief history.
    Flights marked **Damaged** or **Saved by a newer AeroGrid** can be
    deleted too.
26. Deleting asks for confirmation first, naming the flight, for example
    **Delete flight 42? This can't be undone.** A flight without a known
    number is named by its date and time.
27. A deleted flight disappears from the Debrief history and can't be
    reached with the arrows. If it's on the debrief bar, the bar goes away.
    If deleting fails, the
    Debrief history says so and the flight stays listed.
28. Saved flights can also be removed by hand, for example by deleting their
    files on a PC. A removed flight disappears from the Debrief history and
    the arrows, like a deleted one. The other flights are unaffected, and
    flights saved afterwards are kept as usual.

### Stepping between flights

29. An open debrief shows previous (older) and next (newer) arrows at the
    left and right ends of its debrief bar. The bar on the dashboard has no
    arrows.
30. The arrows step through the dashboard's flights in order, skipping
    flights that can't be opened. An arrow is disabled when there's no
    flight in that direction.
31. The arrows are touch only. The radio's previous and next keys keep
    scrolling the debrief's rows.
32. Stepping to another flight shows the progress bar from requirement 17
    while it opens.
33. Only the flight on the debrief bar is kept in memory. Opening or
    stepping to another flight reads it from the SD card, and the saved
    flight it replaces on the bar is freed. Opening the bar's own flight
    from the Debrief history uses the copy in memory. A latest flight that couldn't be saved
    (requirement 7) stays in memory until it's dismissed or replaced by a
    new flight, so the arrows can still reach it.

### The debrief bar

34. The debrief bar shows one flight. After a flight it shows that flight,
    as today. It goes away on arming with no flight in progress, on a
    session reset, on changing model, or when dismissed (requirement 38).
35. While the debrief bar is showing, reopening its debrief doesn't read it
    from the SD card.
36. After a restart there's no debrief bar. Flights, including the last
    one, are opened from the Debrief history.
37. A flight opened from the Debrief history, or stepped to with the arrows,
    takes the debrief bar's place. Opening it from the Debrief history
    opens its debrief straight away. It stays on the bar after the debrief
    is closed, until the bar goes away (requirement 34). The bar reads the
    same for every flight:
    - debrief closed: **DEBRIEF READY (TAP TO OPEN)**
    - debrief open: **DEBRIEF (TAP TO CLOSE, LONG-TAP TO DISMISS)**
    - widget not full screen: **DEBRIEF READY (LONG-PRESS, THEN TAP)**
    - while it opens: **PREPARING DEBRIEF n%**
38. Long-pressing the debrief bar of an open debrief dismisses the bar and
    closes the debrief. It doesn't ask first. The flight stays saved and can
    be opened again from the Debrief history; a flight that couldn't be
    saved (requirement 7) is gone.

## File format

### Storage

Saved flights are kept in `/AEROGRID/debriefs/<ID>/<layout>/`, where `<ID>`
is the model's Model settings ID (`AGxxxx`) and `<layout>` is the name of the
dashboard's layout. The folder holds one file per saved flight and nothing
else; the folder's contents are the Debrief history. Model settings never
assigns an ID that already has a folder in `/AEROGRID/debriefs/`.

A flight's file is named after its start date and time:

```text
YYYY-MM-DD-HHMMSS.bin      e.g. 2026-12-23-143012.bin
YYYY-MM-DD-HHMMSS-N.bin    e.g. 2026-12-23-143012-2.bin
```

- The date and time are the flight's start, from the radio's clock. If the
  clock isn't set (a year before 2024), they're all zeros:
  `0000-00-00-000000.bin`.
- If a file with that name already exists, `-N` is added, starting at 2 and
  increasing until the name is free.
- The Debrief history is ordered by date and time, then by `N`, newest
  first. `N` is compared as a number. Flights saved while the clock wasn't
  set sort as the oldest.
- Folders, and files whose names don't follow this pattern, are ignored. A
  file being written has `.tmp` appended to its name and is ignored until
  it's complete.

Deleting a flight, in AeroGrid or by hand, removes its file. Nothing else
needs updating.

### Conventions

All values are little-endian, with these types:

| Type | Meaning |
| --- | --- |
| `U1` | unsigned 8-bit integer |
| `U2` | unsigned 16-bit integer |
| `U4` | unsigned 32-bit integer |
| `I4` | signed 32-bit integer |
| `F4` | 32-bit IEEE float |
| `C4` | four ASCII characters |
| `S` | `U1` length, then that many bytes (at most 255) |

Fields in brackets are present only when the flag named in their
description is set. Levels are `0` normal, `1` warning, `2` critical.
Durations are in 10 ms ticks.

### Debrief file

A debrief file is an 8-byte header followed by sections.

| Field | Type | Value |
| --- | --- | --- |
| magic | `C4` | `AGDB` |
| version | `U1` | `1` |
| flags | `U1` | `0` |
| reserved | `U2` | `0` |

Each section is a `C4` tag, a `U4` payload length and the payload. Sections
appear in this order:

1. `HEAD`
2. For each tile: `TILE`, then for each of its series: `SERI` followed by
   one or more resolutions. A resolution is `COLS`, `LEVL`, `SEAM` and
   `MARK`.
3. `END `, always last. The file ends with it.

The first resolution is the chart as shown, and all series in a tile have
the same column count there. Any further resolutions are the same chart in
more detail, each with a larger column count, for zooming. Readers that
don't zoom check the further resolutions like the first, then discard them.

Readers skip sections with tags they don't know, so later versions can add
sections without changing the version number. A file with a higher version
than the reader knows is shown as **Saved by a newer AeroGrid**.

#### `HEAD`

| Field | Type | Value |
| --- | --- | --- |
| flight number | `I4` | `-1` if unknown |
| model name | `S` | |
| start year | `U2` | `0` if the clock isn't set |
| start month, day, hour, minute, second | `U1` each | all `0` if the clock isn't set |
| flight time | `U4` | ticks, at most 2147483647 |
| tile count | `U1` | 0 to 12 |
| worst level | `U1` | worst level of any series |

A debrief with no tiles has nothing after `HEAD` but `END `.

#### `TILE`

| Field | Type | Value |
| --- | --- | --- |
| title | `S` | |
| column span | `U1` | |
| row span | `U1` | |
| series count | `U1` | 1 to 3 |

The spans are the tile's size as shown.

#### `SERI`

| Field | Type | Value |
| --- | --- | --- |
| statistic | `U1` | `0` min, `1` max, `2` avg, `3` delta |
| source | `S` | |
| label | `S` | |
| unit | `S` | unit as shown, empty if none |
| precision | `U1` | decimal places as shown; `255` if none |
| accent | `U1` | `0` default for the series' position, `1` cyan, `2` green, `3` amber, `4` orange |
| axis low | `F4` | bottom of the chart's vertical axis |
| axis high | `F4` | top of the chart's vertical axis |
| value type | `U1` | `0` float, `1` integer |
| value | `F4` or `I4` | the statistic, by value type |
| level | `U1` | worst level of the series |
| threshold flags | `U1` | bit 0 warning, bit 1 critical, bit 2 warning line, bit 3 critical line |
| [warning] | `F4` | bit 0 |
| [critical] | `F4` | bit 1 |
| [warning line] | `U2` | bit 2, position on the axis |
| [critical line] | `U2` | bit 3, position on the axis |
| minimum | `F4` | lowest recorded value |
| maximum | `F4` | highest recorded value |

The axis is the one the chart was drawn with: the Debrief setup range, or
the automatic range when none is set. Minimum and maximum are `0` for an
empty chart.

Thresholds are the warning and critical values in force when the flight
ended. A threshold strictly inside the axis is drawn as a line and also has
its line position; the line is drawn at that position.

#### `COLS`

The series' chart at one resolution. It starts with:

| Field | Type | Value |
| --- | --- | --- |
| column count | `U2` | 1 to 800 (the widest screen) in the first resolution; up to 4096 in further ones |

Then records covering columns from `0` onward, in order. The chart ends after
the last record; columns after it are blank, and a chart with no records is
empty. Each record starts with a flag byte:

- bits 0–2: kind
- bit 3: data column has an incoming value
- bit 4: data column is flat (low equals high)

| Kind | Code | Followed by | Columns covered |
| --- | --- | --- | --- |
| empty | 0 | count `U2` | count |
| data | 1 | low `U2`, [high `U2`] unless flat, [incoming `U2`] if bit 3 | 1 |
| hold | 2 | value `U2`, count `U2` | count |
| missing | 3 | count `U2` | count |
| pause | 4 | count `U2` | count |

Counts are at least 1. The records never cover more columns than the column
count.

A `pause` record is the gap left where recording paused. A data column
without an incoming value starts a new line segment, as after missing
telemetry.

Values are positions on the series' axis, from `0` at the bottom to `65535`
at the top, so a reading far off the chart doesn't move the ones on it:

- a value at or below the axis bottom is `0`; at or above its top, `65535`
- otherwise, the nearest integer to `(value - axis low) * 65535 / (axis high
  - axis low)`, in floating point, using the live axis before it is rounded
  to `F4`
- a reader draws positions directly on a `0` to `65535` range and never
  converts them back to readings.

#### `LEVL`

Runs of columns at warning or critical level, in the columns of the
preceding `COLS`. Columns not in a run are normal. Repeated:

| Field | Type | Value |
| --- | --- | --- |
| first column | `U2` | 0-based |
| count | `U2` | at least 1 |
| level | `U1` | `1` or `2` |

#### `SEAM`

Connectors are the faint lines drawn across pause gaps, from the last value
before the gap to the first value after it. `COLS` keeps only each column's
low and high, so these two values are saved here. A pause after a missing
reading has no connector. Columns are those of the preceding `COLS`.

| Field | Type | Value |
| --- | --- | --- |
| count | `U2` | |

Then, for each connector:

| Field | Type | Value |
| --- | --- | --- |
| previous column | `U2` | last data column before the gap |
| previous value | `U2` | its last value, as a position |
| resumed column | `U2` | first data column after the gap |
| resumed value | `U2` | its first value, as a position |

#### `MARK`

The arming and disarming triangles on the bottom axis, in the columns of the
preceding `COLS`, in time order. AeroGrid writes the same markers for every
series of the same column count, and draws the first `MARK` read for each
column count.

| Field | Type | Value |
| --- | --- | --- |
| count | `U2` | |

Then, for each marker:

| Field | Type | Value |
| --- | --- | --- |
| column | `U2` | 0-based |
| kind | `U1` | `0` arming, `1` disarming |

#### `END `

| Field | Type | Value |
| --- | --- | --- |
| file length | `U4` | whole file, including this section |
| checksum A | `U2` | |
| checksum B | `U2` | |

The checksum covers every byte before the `END ` section. Starting with
A = 1 and B = 0, for each byte: A = (A + byte) mod 65521, then
B = (B + A) mod 65521.

#### Size

A file's size depends on the charts' column counts, not on how long the
flight was. A data column takes 3 to 7 bytes, and runs of other columns take
3 or 5 bytes. With one resolution on a 480-pixel-wide screen, a debrief with
8 wide series is about 26 KB and the largest layout (12 tiles of 3 wide
series) is about 116 KB; on an 800-pixel-wide screen the largest layout is
about 198 KB. A file is at most 1 MB.

### Reading the Debrief history

To fill the Debrief history, AeroGrid lists the folder, sorts the flight
files by name as described in Storage, and reads the `HEAD` section of each
file, newest first, for its flight number, flight time and worst level. The
rest of a file is checked when it's opened.

A flight whose file has disappeared, for example because it was removed by
hand, is simply no longer listed. If a file is removed while it's listed,
opening it or stepping to it skips it.

### Damaged files

A debrief file is shown as **Damaged** if:

- it's larger than 1 MB, truncated, or has an unknown magic;
- a section runs past the end of the file, sections are out of order, or
  anything follows `END `;
- the checksum or file length doesn't match;
- a field is out of its range, for example an unknown statistic or column
  kind, a count of 0, a column past the column count, a threshold line
  without its threshold, or a value that isn't a finite number;
- the data contradicts itself, for example series of one tile with
  different column counts, a connector that doesn't cross a pause, a
  threshold line for a threshold outside the axis, or a date with fields
  set while the year is `0`;
- it has more tiles or series than allowed.

AeroGrid checks the file size and checksum before building any chart.

## Not included

- Deleting several flights at once, or all of a model's flights.
- Exporting saved flights or opening them in other tools.
- Zooming into a chart or redrawing it at a different width.
