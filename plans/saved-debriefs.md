# Saved debriefs

Implements `saved-debriefs-spec.md`. Each completed debrief is saved
to the SD card under its model's settings ID and its dashboard's layout.
**AeroGrid → Debrief history** lists saved flights, including after a
reboot, and the arrows in an open debrief step between them. Saved flights
are kept until the pilot deletes them.

Build on [#272](https://github.com/thomaskistler/aero-grid/pull/272)
(4x4, 6x6 and 8x8 grids), after it merges or by rebasing onto it. It changes
the same `main.lua` debrief wiring, `aerogrid_menu.lua`,
`tools/generate-menu-icon.py` and `scheduler.lua`: use its stepped debrief
derivation, its menu icon generator and its scheduler API. Its callback
budget tests (`test_callback_budget.lua`, `test_dense_lifecycle.lua`) must
keep passing with debrief capture and saving active on dense grids.

## Debrief charts

Done in [#275](https://github.com/thomaskistler/aero-grid/pull/275).
`debrief_service.lua` places pause gaps and seam connectors in each series'
columns, sized with `columns.autoFit`. It keeps threshold levels only for
columns on the plot, and stores arm and disarm marker keys per plot width
in the result's `marks` (`columns.mark`: positive arming, negative
disarming). `debrief_view.lua` draws them with the Chart panel's renderer.
The saved file stores exactly these columns, seams, levels and markers.

## Model and dashboard ownership

Store flights under `/AEROGRID/debriefs/<ID>/<layout>/`, where `<ID>` is the
model-settings ID (`AGxxxx` in CH32) and `<layout>` is the dashboard's layout
name. The archive and Debrief history use the flight broker's in-memory
settings state and CH32 output name. Add `owner:debriefOwner()` with these
outcomes:

| State | Condition | Behavior |
| --- | --- | --- |
| `owned`, ID | Settings loaded and linked; valid CH32 ID | Use the model's archive. |
| `pending` | Settings load or adoption in progress | Wait for ownership; show “Linking model settings…” in Debrief history. |
| `none` | CH32 name is empty | Show “Save Model settings once to keep a debrief history for this model.” |
| `blocked` | CH32 name is occupied by an invalid ID | Show “Clear the CH32 name so Model settings can link this model.” |
| `error` | Settings load or adoption failed | Show whether Model settings could not be loaded or linked. |

Model-settings adoption assigns copied models and models with renamed files
their own IDs and empty archives. When generating an ID, also reject IDs that
already have a folder in `/AEROGRID/debriefs/` (`model_settings_sidecar.lua`
`generate` checks only the settings files). A pending save waits for
adoption and uses the resulting ID. For `none`, `blocked`, and `error`, show
an empty Debrief history with the reason, and show each unsaved flight's
debrief with the save-failure notice.

Each dashboard has its own debrief recorder (`main.lua` `configureDebrief`).
Add a factory-scoped archive coordinator that all dashboards share. It runs
one save at a time, and records which (layout, flight) pairs are saved or
being saved, so two dashboards showing the same layout save a flight once.
Identify a flight by the broker's flight boundary sequence and epoch.

## Saving and memory

1. Done in #277. The flight broker freezes the flight number, model name,
   clock and start and completion ticks at the confirmed end. The debrief
   result carries them with `identity` (the end event's sequence and epoch).
2. `debrief_service.lua` hands the completed capture to the coordinator. The
   coordinator saves it in bounded steps, like the capture. The next capture
   waits for a pending save.
3. Resolve the model ID and ensure the archive folder exists. Add
   `verified_file.ensureFolder`, which checks the result of each `mkdir`.
   Name the file from the flight's start, treating a year before 2024 as an
   unset clock, the same rule as `debrief_view.dateText`. Use the same rule
   for `HEAD`. If `fstat` finds the name, try `-2`, `-3`, and so on until
   it's free. `debrief.dateBefore` gains seconds.
4. Stream the encoded result to `<name>.tmp` in chunks. Close it, verify
   its size and checksum through incremental readback, then rename it to
   `<name>`.
5. Publish the latest debrief when the save finishes. Saving counts toward
   the existing **PREPARING DEBRIEF n%** progress. On failure, show the
   in-memory debrief with a notice naming the cause, and remove the
   temporary file. Cancel pending work if the model changes or its resolved
   archive ID changes.

Keep the result on the debrief bar in memory while the bar shows it, unless
browsing needs the memory. The bar shows the latest debrief until a flight
is opened from Debrief history or stepped to; that flight then stays on the
bar until a new latest replaces it, the model or layout changes, the bar is
dismissed, or its file is deleted. A saved latest that is no longer on the
bar releases its charts when browsing ends and reloads from its file if
opened. Closing and reopening the view uses that
copy. Arming with no flight in
progress, resetting the session, or changing models clears the latest result
and the bar. After a reboot, saved flights open from Debrief history.

Cache flights opened while browsing by file name. Returning to a cached
flight reuses its result and rebuilds only its view. Closing the view
releases the browsing cache while retaining the bar's flight. Start a fresh browsing cache when opening a flight from
Debrief history. The cache holds up to 160 KiB of saved file bytes,
counting the bar's flight and the latest while they're held. Before loading a flight that doesn't
fit in memory, drop the browsing cache, then release the saved flights held for the
bar; a released flight reloads from its file when opened.

## File format (`lib/debrief_file.lua`)

Implement the storage layout and debrief file format in
`saved-debriefs-spec.md` (File format). Read and write fields with
`string.pack`/`string.unpack` using fixed-size formats only. Compute chart
positions in floating point and clamp after rounding, so 32-bit radios can't
overflow.

Expose an encoder for live debrief results, a decoder, a helper that reads
a file's `HEAD`, and helpers that build and parse file names. Both encoder
and decoder are resumable: each call does a bounded amount of work, including
checksums and run expansion, so saving and opening fit the callback budget.
The encoder writes one resolution per series. The decoder:

- checks the file size and checksum before building any chart;
- uses each series' first resolution, checks further `COLS`, `LEVL`, `SEAM`
  and `MARK` sections like the first and discards them, and skips unknown
  sections by length;
- checks the remaining bytes before every read and every allocation, and
  applies the spec's limits and consistency rules before building tables;
- requires the spec's section order and that the file ends with `END `.

Save the values the view actually shows: the effective unit (`config.unit`,
or the sensor unit when none is set, `debrief_view.lua` around line 455),
the effective precision, and each tile's spans. Map `statistic` (including
`delta`) and `accent` codes to and from the names Debrief setup uses. A
debrief with no tiles is saved with only `HEAD` and `END `.

Use `chart_columns.lua` export and restore helpers to rebuild passive stores
from the column count, chart positions, levels, seam connectors and markers.
The renderer relies on `map.last` and run widths
(`chart_columns_renderer.lua`), so restore those exactly. Draw saved charts
directly on the `0` to `65535` position range, with threshold lines at their
saved positions, instead of recomputing the range.

## Listing and loading (`lib/debrief_archive.lua`)

When Debrief history opens, list the dashboard's folder with `dir()` in
bounded steps. Keep regular files whose names match the spec's pattern;
ignore folders. Sort by date and time, then by the numeric `-N` suffix,
newest first. Read each row's `HEAD` in a bounded
step as the row is added. Keep the sorted names while the Debrief history or a debrief
opened from it is showing, so the arrows don't list the folder again. If the folder exists but can't be listed, show the read error rather
than an empty history.

Remove `.tmp` files when listing, except those the coordinator is currently
writing.

To delete a flight, remove its file, confirm it's gone with `fstat`, and
drop it from the sorted names. If it's still there, report that it couldn't
be deleted. Deleting the flight on the bar removes the bar; deleting another flight
leaves it.

A file removed by hand is skipped: `HEAD` reads, navigation and loading
treat a missing file as gone, drop it from the sorted names, and move on.

Read selected debrief files in bounded chunks and verify the result before
displaying it. A row whose `HEAD` can't be read is marked **Damaged** and
labelled with the date and time from its file name. A file that fails when
opened is marked **Damaged** from then on. Log the cause once and keep the
file. Mark newer-format files **Saved by a newer AeroGrid**. Previous and
next navigation skips unavailable flights.

## UI

- **AeroGrid menu:** show **Model settings**, **UI setup**, **Debrief setup**,
  and **Debrief history**. Generate the Debrief history icon from EdgeTX's
  `mask_menu_notes` for both themes and all three menu sizes. Fit the popup
  by reducing the gap and tile width as needed on 320 px displays.
- **Debrief history** (`lib/debrief_history.lua`): an EdgeTX dialog showing
  the model name and the dashboard's saved flights, newest first. Rows are
  added as their headers are read, 20 at a time, and 20 more when scrolling
  nears the last one; scrolling reaches every flight. Each row shows the
  flight number when available, start date and time, duration, and a
  worst-level accent; flights that can't be opened are dimmed with the
  reason. An empty archive shows **No saved flights for this model yet.**
  While a flight is being saved, rows are disabled until it finishes.
  Tapping a row offers **Open** and **Delete**; damaged and newer-format rows
  offer **Delete** only. **Open** closes the dialog and opens the flight's
  debrief, which takes the debrief bar. Delete asks **Delete flight n? This
  can't be undone.**, naming the date and time when the number is unknown.
- **Debrief bar** (`lib/debrief_view.lua`): on an open debrief, touch-only
  previous (older) and next (newer) arrows sit at the bar's left and right
  ends, faint at either end; a step puts the flight on the bar. Texts:
  closed **DEBRIEF READY (TAP TO OPEN)**, open **DEBRIEF (TAP TO CLOSE,
  LONG-TAP TO DISMISS)** (narrow: "TAP TO CLOSE, LONG-TAP TO DISMISS", then
  "TAP TO CLOSE"), outside full screen **DEBRIEF READY (LONG-PRESS, THEN
  TAP)**, and **PREPARING DEBRIEF n%** while loading. Holding the open bar
  for 1.5 s dismisses it and closes the debrief without asking. Virtual
  previous/next keys scroll chart rows. The unsaved latest is the newest
  step target.
- **Host wiring** (`main.lua`): keep the bar's flight distinct from the
  recorder's latest and drop it when the latest is replaced or cleared or the
  model or layout changes. Detect the long press while held from the input
  task (every AeroGrid long press uses 1.5 s). Release the browsing cache
  when browsing ends and clear stale requests when their page or model
  changes.

## Implementation phases

Each phase leaves AeroGrid working and ends with its tests, `make format`,
`make lint`, and `make test`.

### Debrief charts

1. **Pauses and connectors.** Done in #275.
2. **Arm and disarm markers.** Done in #275.
3. **Flight identity at flight end.** Done in #277.

### File format

4. **Encoder and decoder.** Done in #279.
5. **Show a decoded debrief.** Done in #279.

### Saving

6. **Storage groundwork.** Done in #280.
7. **Save on flight end.** Done in #281.

### Browsing

8. **Debrief history.** Done in #282.
9. **Deleting.** Done in #283.
10. **Header arrows and browsing cache.** Done in #284.
11. **History dialog and debrief bar.** Replace the paged overlay with an
    EdgeTX dialog that fills in flights newest first as headers are read,
    20 rows at a time as scrolling needs them. **Open** puts the flight on
    the debrief bar, which keeps whichever flight was opened or stepped to
    until it goes away. Move the arrows to the ends of the bar on an open
    debrief, and dismiss the bar with a 1.5 s long press; every AeroGrid long
    press uses 1.5 s. Check memory and callback cost with a long history on
    the simulator.

### Finish

12. **Documentation.** Update **Customize debrief** with Debrief history,
    the debrief bar, the arrows and dismissing. Update the menu alt text, menu
    and debrief screenshots, add a Debrief history screenshot, and document
    the archive path in the developer guide.
