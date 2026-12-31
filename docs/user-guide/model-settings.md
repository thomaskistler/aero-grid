# Edit model settings

<div class="ag-video">
  <iframe width="560" height="315" src="https://www.youtube-nocookie.com/embed/3HjrdTvX9n8" title="Set up AeroGrid model settings" loading="lazy" allow="accelerometer; autoplay; clipboard-write; encrypted-media; gyroscope; picture-in-picture; web-share" referrerpolicy="strict-origin-when-cross-origin" allowfullscreen></iframe>
  <p><a href="https://www.youtube.com/watch?v=3HjrdTvX9n8">Watch the model settings walkthrough on YouTube</a>.</p>
</div>

Long-press the AeroGrid dashboard to enter widget fullscreen. The AeroGrid icon
appears in the top-left corner. Tap it, then choose **Model settings**.

Settings apply to every AeroGrid dashboard for the selected model, not to an individual panel
or layout. Each confirmed change saves automatically; Back closes the page.
Chart recording time stops while this page is open and resumes with a pause gap.

On EdgeTX 2.x, AeroGrid uses the **CH32 name** for its settings ID (for example,
`AGK7Q2`). Leave that name unchanged; CH32's output limits are preserved.
If CH32 already has another name, clear it before saving Model settings.

Display-name changes keep the same settings. A copied model inherits settings
when AeroGrid first loads it, then gets its own independent record. Model
filename changes also create a new record; old records are left on the SD card.
Changing or clearing the CH32 name unlinks settings; restoring the ID relinks
them. The ID can appear in channel source lists and Output panels.
To transfer settings to another radio, also copy
`/AEROGRID/models/<ID>.yaml` from the SD card. Copy
`/AEROGRID/debriefs/<ID>/` too to keep the Debrief history.

![AeroGrid menu with Model settings, UI setup, Debrief setup, and Debrief history](../assets/editor/aero-menu.png)

## Arming

Arming tells AeroGrid when your model is armed, using the switch condition
you select. It starts Chart recording, captures Navigation's **first-arm**
home, and enables flight detection.
It only observes your model's state; it does not arm the aircraft or control
the motor.

| Setting | Default | What it does |
| --- | --- | --- |
| **Arm switch** | None | Physical switch position or logical switch (including inverted logical switches) that means armed. |

Saving **None** for Arm switch disables arming across all dashboards.
Numeric sources such as `ch5` or `sa` are not arm conditions.

## Flight detection

Flight detection distinguishes a flight from simply being armed. It observes
the armed condition, motor output, and (by default) live telemetry to confirm
a flight start, then confirms its end after sustained disarming and (by
default) receiver disconnection.

Each confirmed start increments the model's flight total once, shown by
Flight counter. Detection also supplies Chart flight shading, keeps recording
running through the end-detection window, and drives the optional
[Flight status output](#flight-status-output) for your sounds or announcements.
It runs across the model's dashboards even without a Flight counter panel.
Chart flight shading stays continuous if recording pauses during a flight.

AeroGrid saves its own flight total per model and never writes GV8 or GV9.
It keeps counting even when you display an external total.

![Complete Model settings drawer](../assets/editor/model-settings.png)

| Setting | Default | What it does |
| --- | --- | --- |
| **Motor channel** | CH3 | Channel used to measure motor output. |
| **Reverse motor** | off | Enable when the motor channel runs from high at idle to low at full power. |
| **Require receiver** | on | Require a live receiver telemetry connection to confirm flight start, and receiver disconnection to confirm flight end. Turn off to test without a receiver; arming, motor threshold, and detection windows still apply. |
| **Motor threshold (%)** | 25 | Motor output must be strictly above this percentage to qualify a flight. Set from 0 to 99 in whole-percent steps. |
| **Start detection window (s)** | 30 | How long the start conditions must hold continuously to confirm flight start. |
| **End detection window (s)** | 10 | Continuous disarming required to confirm flight end. With **Require receiver** on, the flight also stays open until the receiver disconnects. Rearming before completion restarts this window. |
| **Smart detection** | off | Also allows supported altitude or GPS groundspeed readings to confirm takeoff earlier. See [Smart detection](#smart-detection). |
| **Flight count source** | AeroGrid | Show AeroGrid's total, **GV9** in flight mode 0, or **GV8:GV9** (`GV8 × 1000 + GV9`) in flight mode 0. External GVs must have precision 0 and values from 0 to 999. |

On first setup, AeroGrid imports the total from a recognized **Flights** widget
configured on the model's saved screens or top bar, including older versions
without a **Type** setting. It also imports compatible
arming and detection settings if AeroGrid has none; review Model settings,
especially for non-plane detection modes. Existing AeroGrid users retain their
previous GV9 total. Without an existing counter, the total starts at zero.
This import happens only once.

Changing **Flight count source** only changes the displayed number; it never
copies or resets either total. AeroGrid's detector still supplies the active-flight
indication, so external and internal totals can differ. If you remove Flights,
select **AeroGrid** to show the total AeroGrid has continued maintaining.
Unavailable external data is reported rather than replaced with the internal total.

Flight detection does not arm the aircraft. With **Require receiver** off,
bench tests can increment the real flight total and activate the Flight status switch.
Both detection windows can be set from 1 to 3600 seconds in whole-second steps.
Flight timestamps use the beginning of each window, not the later confirmation.
Interrupted start conditions restart the start window. A callback gap longer
than a second restarts a pending start or end window rather than assuming
the condition held.

### Smart detection

Smart can confirm takeoff after **more than 3 metres of altitude gain** from
the arming reference, or **more than 10 mph GPS groundspeed**, held for
**2 seconds**. Both paths still require arming, motor output above the
threshold, and live telemetry when **Require receiver** is on.

Supported CRSF/ELRS and FrSky S.Port sensors are discovered automatically.
Model settings shows sensor readiness and any reason for falling back to
standard detection. Missing, stale, or unsupported sensors never block the
standard start window.

Altitude requires a recent reading before or at the observed arm transition;
opening AeroGrid already armed does not establish a reference. Smart is a
takeoff aid, not a guarantee that every short hop will count or that fast
taxiing will not count.

### Flight status output

![Model settings showing the Flight status switch](../assets/editor/model-settings-bottom.png)

**Flight status switch** exposes the detected flight session through a
dedicated Sticky logical switch. It turns on when flight start is confirmed
and off when flight end is confirmed, including the end-detection window.
Session reset also turns it off. Choose **None** to disable the output.

For example, reserve an unused **L01** in EdgeTX's **Logical Switches** page:

| Switch | Function | V1 | V2 | AND switch | Delay | Duration |
| --- | --- | --- | --- | --- | --- | --- |
| L01 | Sticky | unassigned | unassigned | unassigned | 0.0 s | 0.0 s |

Then select **L01** as AeroGrid's **Flight status switch**. The picker lists
configured logical switches. AeroGrid controls the switch's state; leave its
inputs unassigned and reserve it exclusively for this output.

Use **L01** in an EdgeTX Special Function to play your chosen sound when a
flight starts; use **!L01** for an action when it ends. Configure the Special
Function's startup and repeat options to avoid unwanted announcements.
Do not also use this switch as the Arm switch or Session reset switch, or
share it with another script. It is not a safety interlock: stopped scripts,
model changes, and radio restarts cannot guarantee output cleanup.

## Session reset

![Model settings showing the Session reset switch](../assets/editor/model-settings-reset.png)

Set **Session reset switch** to a physical switch position or logical switch.
Activation resets the following AeroGrid session data across all dashboards,
including hidden screens:

| Panel or service | What resets |
| --- | --- |
| Chart | Recordings, recorded extrema, flight shading, and arm/resume markers. |
| Navigation | First-arm captured home; a new disarm/arm transition is needed to capture again. |
| RX battery | Automatic cell estimate; fresh voltage supplies the next estimate. |
| Flight counter / detection | Pending or active detection and its flight-status output, not the flight total. |

Reset runs once per off-to-on transition, not continuously while held.
An input already on at startup, after changing the setting, or after signal
recovery does not trigger a reset. Choose **None** to disable it.

Reset during a flight cancels detection without creating a completion.
Disarm before another flight can be counted. Flight totals, radio timers,
radio telemetry minima/maxima, EdgeTX home, saved settings/layouts, and
unsaved editor changes are preserved. The dashboard stays on screen; only
session-dependent content is redrawn.

## Older layouts

Until you save model arming, older panels can retain their own Arm switch.
Saving **None** explicitly disables these fallbacks. The obsolete layout
`session.armSource` setting is ignored.

Older Flight counters retain their detection settings until you change
Model settings. Choose the intended configuration explicitly if dashboards
disagree, and save it before removing the last legacy counter. Once saved,
model settings apply across the model's dashboards.
