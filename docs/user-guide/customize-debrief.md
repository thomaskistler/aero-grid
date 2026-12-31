# Flight debriefs

<div class="ag-video">
  <iframe width="560" height="315" src="https://www.youtube-nocookie.com/embed/N3q7D7pY414" title="Review and customize AeroGrid flight debriefs" loading="lazy" allow="accelerometer; autoplay; clipboard-write; encrypted-media; gyroscope; picture-in-picture; web-share" referrerpolicy="strict-origin-when-cross-origin" allowfullscreen></iframe>
  <p><a href="https://www.youtube.com/watch?v=N3q7D7pY414">Watch the flight debrief walkthrough on YouTube</a>.</p>
</div>

After a recorded flight, the flight debrief shows a flight summary and a set of
recorded telemetry values.

## Preparation

Before flying, set up your arm switch and
[flight detection](model-settings.md#flight-detection) in **AeroGrid → Model settings**.
Flight detection must be enabled so AeroGrid can recognize when a flight ends
and prepare its debrief.

## View the debrief

After a flight, the **Preparing debrief** bar shows progress while AeroGrid
prepares and saves your flight summary and telemetry charts. When it changes to
**Debrief ready**, tap it to review your flight. If the widget isn't full
screen, long-press it first. If saving fails, you can still review the debrief
and see why it wasn't saved.

![Dashboard with the Debrief ready bar at the bottom](../assets/editor/debrief-ready.png)

Drag up or down to browse the charts. The scroll bar on the right shows
where you are in the debrief. Tap the bar or press **RTN** to return to the
dashboard.

Tap the arrows at the ends of the bar to step to the previous or next
flight. An arrow is dimmed when there's no flight that way.

Yellow and red highlights help you spot warnings and critical readings from
the flight. **MIN** and **MAX** mark the lowest and highest recorded values.

The charts cover the flight from its start to its end and show it as the
[Chart panel](../panels/chart.md) does. A pause in recording leaves a small gap
with a faint line joining the values on either side. Triangles on the bottom
axis mark each disarm (pointing down) and re-arm (pointing up) during the
flight. Missing telemetry breaks the line. A disarm and re-arm while recording
is paused at the very start or end of a flight have no triangles, and with very
many pauses the chart can run past its right edge, as on the Chart panel.

![Flight debrief showing flight 42 with RX battery, Link, Altitude and Current tiles](../assets/editor/debrief-view.png)

The bar keeps the flight you last opened or stepped to. It goes when you arm
for a new flight, reset the session, change model or layout, or delete that
flight. After a restart, open earlier flights from Debrief history.

To dismiss it sooner, hold the bar for 1.5 seconds while the debrief is open.
A saved flight stays in the Debrief history; a flight that couldn't be saved
is gone.

## Debrief history

Every flight's debrief is saved until you delete it. Open
**AeroGrid → Debrief history** to see this model's saved flights for the
current layout, newest first. Each row shows the flight number, start date and
time, flight time, and a color for the most serious reading: green, yellow, or
red.

![Debrief history listing four saved flights](../assets/editor/debrief-history.png)

Tap a flight, then choose **Open** to show its debrief, or **Delete** to remove
it. Deleting can't be undone. A dimmed flight shows why it can't be opened,
**Damaged** or **Saved by a newer AeroGrid**, and can only be deleted.

A copied model starts with an empty Debrief history.

## Configure the debrief

Open **AeroGrid → Debrief setup** to choose what you review after each flight.
These settings apply to the current layout.

Use **Enabled** to turn debriefs on or off. Choose **Compact** under **Tile size**
to see more tiles at once, or **Wide** for larger charts.

**Fill from dashboard** creates tiles from your existing dashboard panels.
This replaces any debrief tiles you've already configured.

![Flight debrief settings with the toggle on, Compact tile size, and four tiles](../assets/editor/debrief-settings.png)

Each tile can show up to three telemetry readings. Tap a tile to edit it, then
edit a series to choose its source and highlight its minimum, maximum, average,
or change over the flight. You can also move or delete tiles and series.

![Link tile settings with two series, minimum RQly and minimum 1RSS](../assets/editor/debrief-tile.png)

When you leave, choose **Save layout** to keep your changes. Use
**Save layout as...** to save a separate layout, or **Discard changes**
to leave without saving.
