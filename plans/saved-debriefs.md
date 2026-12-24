# Saved debriefs

Implements `saved-debriefs-spec.md`. Debrief charts gain the Chart panel's
pause gaps, connectors and arm/disarm markers. Each completed debrief is saved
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

`debrief_service.lua` builds charts from history with `columns:sample(at,
value, broken, false, 0)`, so pauses take no space and have no connectors.
Capture them the way the Chart panel does:

- Pass the resumed flag and gap count from the history's recording breaks,
  so the column store places `pause` gaps and seam connectors
  (`chart_columns.lua` `put`).
- Collect arm and disarm boundaries inside the flight from
  `history.armBoundary`, as `panels/chart.lua` (`updateSessionMarkers`)
  does, and convert them to columns.
- Draw connectors and triangles in `debrief_view.lua`, sharing the Chart
  panel's drawing code rather than copying it.

The flight spans from its start to its end, including any disarm and arm
cycles while it stays open.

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

1. When a flight ends, snapshot its identity, flight number and start time
   before capture begins, so a delayed capture still records the right
   flight. Capture reads the display count at `begin` today
   (`debrief_service.lua` `header`).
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

Keep the full latest debrief in memory for as long as its pill is available.
Closing and reopening the view uses that copy. Arming with no flight in
progress, resetting the session, or changing models clears the latest result
and pill. After a reboot, saved flights open from Debrief history.

Cache flights opened while browsing by file name. Returning to a cached
flight reuses its result and rebuilds only its view. Closing the view
releases the browsing cache while retaining the latest result if its pill is
still available. Start a fresh browsing cache when opening a flight from
Debrief history. Set the cache budget after measuring heap usage on the
radio.

## File format (`lib/debrief_file.lua`)

Implement the storage layout and debrief file format in
`saved-debriefs-spec.md` (File format). Read and write fields with
`string.pack`/`string.unpack` using fixed-size formats only. Do scaling in
floating point and clamp after rounding, so 32-bit radios can't overflow.

Expose a chunked encoder, a decoder that accepts arbitrary read boundaries,
a helper that reads a file's `HEAD`, and helpers that build and parse file
names. The encoder writes one resolution per series. The decoder:

- uses each series' first resolution and skips further `COLS`, `LEVL`,
  `SEAM` and `MARK` sections, and unknown sections, reading them in bounded
  chunks;
- checks the remaining bytes before every read and every allocation, and
  applies the spec's limits (file size, column count, tile and series
  counts, finite values) before building tables;
- requires the spec's section order and that the file ends with `END `.

Save the values the view actually shows: the effective unit (`config.unit`,
or the sensor unit when none is set, `debrief_view.lua` around line 455),
the effective precision, and each tile's spans. Map `statistic` (including
`delta`) and `accent` codes to and from the names Debrief setup uses. A
debrief with no tiles is saved with only `HEAD` and `END `.

Use `chart_columns.lua` export and restore helpers to rebuild passive stores
from the column count, recorded minimum and maximum, columns, levels, seam
connectors and markers. The renderer relies on `map.last` and run widths
(`chart_columns_renderer.lua`), so restore those exactly. Draw saved charts
with the saved axis low and high instead of recomputing the range.

## Listing and loading (`lib/debrief_archive.lua`)

When Debrief history opens, list the dashboard's folder with `dir()` in
bounded steps. Keep regular files whose names match the spec's pattern;
ignore folders. Sort by date and time, then by the numeric `-N` suffix,
newest first. For each row on the shown page, read the file's `HEAD` in a
bounded step. Keep the sorted names while the Debrief history or a debrief
opened from it is showing, so paging and the arrows don't list the folder
again. If the folder exists but can't be listed, show the read error rather
than an empty history.

Remove `.tmp` files when listing, except those the coordinator is currently
writing.

To delete a flight, remove its file, confirm it's gone with `fstat`, and
drop it from the sorted names. If it's still there, report that it couldn't
be deleted. Deleting the latest flight leaves its in-memory result and pill
in place; its header arrows then step into the remaining flights as for a
failed save.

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
- **Debrief history** (`lib/debrief_history.lua`): show the model name and
  the dashboard's saved flights, newest first. Each row shows the flight
  number when available, start date and time, duration, and a worst-level
  accent. Fit rows to the viewport and provide **Newer** and **Older**
  paging. An empty archive shows **No saved flights for this model yet.**
  While a flight is being saved, rows are disabled until it finishes.
  Selecting a row loads and opens its debrief. Each row, including damaged
  and newer-format rows, has a delete action that asks **Delete flight n?
  This can't be undone.** before deleting, naming the date and time when
  the number is unknown.
- **Debrief header** (`lib/debrief_view.lua`): place touch-only previous
  (older) and next (newer) arrows beside the flight number when there is room.
  Disable arrows at either end. Virtual previous/next keys scroll chart
  rows. Treat the latest in-memory fallback as newer than the archive when
  the model has an owned archive. Show **PREPARING DEBRIEF n%** when loading
  and building a selected flight.
- **Host wiring** (`main.lua`): route Debrief history through the overlay
  lifecycle. Keep the latest result distinct from the selected archive
  result; the latest owns the pill and the selected result drives the
  debrief view. Release the browsing cache on close and clear stale
  requests when their page or model changes.

## Implementation phases

Each phase leaves AeroGrid working and ends with its tests, `make format`,
`make lint`, and `make test`. Phases 1 to 3 are useful on their own and can
ship before saving exists.

### Debrief charts

1. **Pauses and connectors.** Pass the resumed flag and gap count to the
   column store and draw connectors in the live debrief. Test that debrief
   columns match the Chart panel's for the same history. Check a flight
   with a pause in the simulator. Run the callback budget tests on dense
   grids.
2. **Arm and disarm markers.** Collect boundaries inside the flight and draw
   the triangles. Test disarm and arm cycles inside one flight and missing
   telemetry. Check in the simulator. Run the callback budget tests on dense
   grids.
3. **Flight identity at flight end.** Snapshot the flight number, start time
   and identity when the flight ends. Test a delayed capture.

### File format

4. **Encoder and decoder.** Add `debrief_file.lua` and `chart_columns.lua`
   export and restore. Test round trips for all column kinds, seams and
   markers, quantization (at most one pixel, no overflow with integer
   inputs), statistic and accent codes including `delta`, effective unit and
   precision, per-tile spans, empty debriefs, saved axis, thresholds and
   level runs, skipped extra resolutions and unknown sections, chunk
   boundaries, and each damaged-file rule.
5. **Show a decoded debrief.** Encode a live result, decode it, and show it
   through the debrief view. Compare it with the live debrief in the
   simulator.

### Saving

6. **Storage groundwork.** Add `verified_file.ensureFolder`, ID reservation
   in `model_settings_sidecar.lua`, and file-name helpers. Test unset clock,
   name clashes, `-10` after `-9`, and ignored names and folders.
7. **Save on flight end.** Add the coordinator, temporary file, verify and
   rename, progress, and failure notice. Test save-before-publish, model
   ownership and adoption, failure fallback and temporary-file cleanup, model
   changes, and two dashboards on one flight (same and different layouts).
   Run the callback budget tests on dense grids with a save in progress.
   Check files on the simulator's SD card. On a TX16S with EdgeTX 2.12,
   measure capture-to-pill time and save heap for the eight- and
   36-wide-series cases, and tune chunk sizes with
   `tools/audit-scheduler.py`.

### Browsing

8. **Debrief history.** Add the menu tile and icon, listing, sorting,
   paging, rows, messages, damaged rows, and opening a flight. Test all three
   menu sizes, paging, a reboot, unreadable headers and failed opens, an
   unreadable folder, and files removed by hand. On the radio, time listing
   100 and 500 flights, reading a page of headers, and loading a flight.
9. **Deleting.** Add the delete action and confirmation. Test confirm and
   cancel, deleting the latest flight, and failed deletion.
10. **Header arrows and browsing cache.** Test stepping, skipping
    unavailable flights, reopening the latest from memory, reuse of visited
    flights, and cache release on close. Measure heap per visited flight on
    the radio and set the cache budget.

### Finish

11. **Documentation.** Update **Customize debrief** with Debrief history, the
    arrows, and how pauses and markers appear. Update the menu alt text, menu
    and debrief screenshots, add a Debrief history screenshot, and document
    the archive path in the developer guide.
