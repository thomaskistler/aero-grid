# SPDX-License-Identifier: GPL-2.0-only
"""Capture dashboards and editor UI in the native macOS EdgeTX TX16S simulator."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import shutil
import struct
import subprocess
import zlib

ROOT = Path(__file__).resolve().parents[1]
OUTPUT = ROOT / "build/editor-capture"
SCENES = ("overview", "settings", "state-settings", "state-entry", "state-condition", "metric-entry", "chart-metric-entry", "exit", "save-as", "navigation-tape",
          "navigation-location")
# Configuration drawers captured as full-height images rather than one screen.
# Settings drawers of the remaining panels, one per panel page.
PANEL_DRAWER_CONFIG = {
    "chart": {"label": "CHART", "metrics": [{"source": "gvar1", "label": "Reading"}]},
    "host-diagnostics": {"label": "Host", "section": "identity"},
}
PANEL_DRAWER_KINDS = ("chart", "flight-counter", "flight-mode", "flight-timer", "host-diagnostics", "link-status",
                      "model-identity", "navigation", "output", "rx-battery", "trim-panel",
                      "tx-battery")
PANEL_SETTINGS_SCENES = tuple(f"{kind}-settings" for kind in PANEL_DRAWER_KINDS)
SCENES = SCENES + PANEL_SETTINGS_SCENES
STITCHED_SCENES = ("model-settings", "debrief-settings", "debrief-tile", "settings", "state-settings", "state-entry", "state-condition", "metric-entry", "chart-metric-entry") + PANEL_SETTINGS_SCENES
THEME_SCENES = ("theme-modern-dark", "theme-modern-light", "theme-custom")
DASHBOARD_SCENES = ("dashboard", "dashboard-light")
FLIGHT_SETTINGS_SCENES = ("aero-menu", "aero-menu-selected", "aero-ui-setup", "model-settings", "model-settings-motor", "model-settings-reset", "model-settings-bottom", "model-settings-switch", "model-settings-switch-select",
                         "model-settings-autosave", "model-settings-exit",
                         "native-app-icon", "aero-fullscreen-icon")
DASHBOARD_INPUTS = """model.setGlobalVariable(0, 0, 30)
assert(model.getGlobalVariable(0, 0) == 30, "capture could not initialize GV1")
local sources = {
    { name = "RxBt", id = 30000, unit = 1, prec = 2, value = 8.12 },
    { name = "RQly", id = 30001, unit = 13, prec = 0, value = 98 },
    { name = "1RSS", id = 30002, unit = 29, prec = 0, value = -87 },
    { name = "RFMD", id = 30003, unit = 0, prec = 0, value = 6 },
    { name = "Alt", id = 30004, unit = 9, prec = 1, value = 128.4 },
    { name = "Alt+", id = 30005, unit = 9, prec = 1, value = 176.2 },
    { name = "VSpd", id = 30006, unit = 5, prec = 1, value = 2.4 },
    { name = "VSpd+", id = 30007, unit = 5, prec = 1, value = 3.6 },
}
local disarmed = assert(getSwitchIndex("SF" .. CHAR_UP))
local armed = assert(getSwitchIndex("SF" .. CHAR_DOWN))
return {
    getFieldInfo = function(name)
        for _, source in ipairs(sources) do
            if source.name == name then return source end
        end
        return getFieldInfo(name)
    end,
    getValue = function(id)
        if id == "tx-voltage" then return 8.1 end
        for _, source in ipairs(sources) do
            if source.id == id or source.name == id then return source.value end
        end
        return getValue(id)
    end,
    getSwitchValue = function(id)
        if id == disarmed then return true end
        if id == armed then return false end
        return getSwitchValue(id)
    end,
    getRSSI = function() return 85 end,
    model = {
        getInfo = model.getInfo,
        getTimer = model.getTimer,
        getGlobalVariable = model.getGlobalVariable,
        setGlobalVariable = model.setGlobalVariable,
        getGlobalVariableDetails = model.getGlobalVariableDetails,
        getSensor = function(index) return sources[index + 1] end,
    },
}
"""
# A real flight is armed and recorded through the production services.
DEBRIEF_SCENES = ("debrief-settings", "debrief-tile", "debrief-ready", "debrief-view", "debrief-history")
# Saved example flights from the AG Debrief fixture, older than the scripted flight.
DEBRIEF_ARCHIVE = ROOT / "tests/fixtures/sdcard/AEROGRID/debriefs/AGDBRF/debrief"
DEBRIEF_FLIGHT = (800, 5300)
DEBRIEF_SECTION = """debrief:
  size: compact
  tiles:
    - title: RX battery
      series:
        - source: RxBt
          statistic: min
    - title: Link
      series:
        - source: RQly
          statistic: min
        - source: 1RSS
          statistic: min
    - title: Altitude
      series:
        - source: Alt
          statistic: max
        - source: VSpd
          statistic: max
    - title: Current
      series:
        - source: Curr
          statistic: max
"""
DEBRIEF_INPUTS = """model.setGlobalVariable(0, 0, 30)
local START, FINISH = ARM_START, ARM_FINISH
local function progress()
    local now = getTime()
    if now <= START then return 0 end
    return math.min(1, (now - START) / (FINISH - START))
end
local function bump(at, width)
    local d = (progress() - at) / width
    return math.exp(-d * d)
end
local sources = {
    { name = "RxBt", id = 30000, unit = 1, prec = 2,
      value = function() return 8.24 - 0.38 * progress() - 0.22 * bump(0.35, 0.05) end },
    { name = "RQly", id = 30001, unit = 13, prec = 0,
      value = function() return math.floor(99 - 31 * bump(0.62, 0.06) + 0.5) end },
    { name = "1RSS", id = 30002, unit = 29, prec = 0,
      value = function() return math.floor(-58 - 22 * progress() - 14 * bump(0.62, 0.06) + 0.5) end },
    { name = "RFMD", id = 30003, unit = 0, prec = 0, value = function() return 6 end },
    { name = "Alt", id = 30004, unit = 9, prec = 1,
      value = function() return 2 + 176 * math.sin(math.pi * progress()) ^ 2 end },
    { name = "Alt+", id = 30005, unit = 9, prec = 1, value = function() return 178.0 end },
    { name = "VSpd", id = 30006, unit = 5, prec = 1,
      value = function() return 6.2 * math.sin(2 * math.pi * progress()) end },
    { name = "VSpd+", id = 30007, unit = 5, prec = 1, value = function() return 6.2 end },
    { name = "Curr", id = 30008, unit = 2, prec = 1,
      value = function() return progress() > 0 and progress() < 1 and 14 + 22 * bump(0.12, 0.08) or 0.4 end },
}
local function armed()
    local now = getTime()
    return now >= START and now < FINISH
end
local motor = getFieldInfo("ch3")
motor = motor and motor.id
local disarmedSwitch = assert(getSwitchIndex("SF" .. CHAR_UP))
local armedSwitch = assert(getSwitchIndex("SF" .. CHAR_DOWN))
return {
    getFieldInfo = function(name)
        for _, source in ipairs(sources) do
            if source.name == name then return source end
        end
        return getFieldInfo(name)
    end,
    getValue = function(id)
        if id == "tx-voltage" then return 8.1 end
        if id == "ch3" or (motor and id == motor) then return armed() and 1024 or -1024 end
        for _, source in ipairs(sources) do
            if source.id == id or source.name == id then return source.value() end
        end
        return getValue(id)
    end,
    getSwitchValue = function(id)
        if id == disarmedSwitch then return not armed() end
        if id == armedSwitch then return armed() end
        return getSwitchValue(id)
    end,
    getRSSI = function() return 85 end,
    model = {
        getInfo = model.getInfo,
        getTimer = model.getTimer,
        getGlobalVariable = model.getGlobalVariable,
        setGlobalVariable = model.setGlobalVariable,
        getGlobalVariableDetails = model.getGlobalVariableDetails,
        getSensor = function(index) return sources[index + 1] end,
    },
}
""".replace("ARM_START", str(DEBRIEF_FLIGHT[0])).replace("ARM_FINISH", str(DEBRIEF_FLIGHT[1]))
SETUP_SCENES = {
    "screen-menu": [(500, 20, 20, 1), (520, 20, 20, 0)],
    "screens": [(500, 20, 20, 1), (520, 20, 20, 0),
                (650, 395, 98, 1), (670, 395, 98, 0)],
}
SETUP_SCENES["add-screen"] = SETUP_SCENES["screens"] + [
    (800, 130, 22, 1), (820, 130, 22, 0)]
SETUP_SCENES["new-screen"] = SETUP_SCENES["add-screen"] + [
    (950, 240, 158, 1), (970, 240, 158, 0)]
SETUP_SCENES["screen-layout"] = SETUP_SCENES["new-screen"] + [
    (1100, 225, 95, 1), (1120, 225, 95, 0)]
# Reopen after choosing App mode so the chooser highlights the recommended row.
SETUP_SCENES["app-mode-choice"] = SETUP_SCENES["screen-layout"] + [
    (1250, 230, 52, 1), (1270, 230, 52, 0),
    (1400, 225, 95, 1), (1420, 225, 95, 0)]
SETUP_SCENES["app-screen"] = SETUP_SCENES["screen-layout"] + [
    (1250, 230, 52, 1), (1270, 230, 52, 0)]
SETUP_SCENES["setup-widgets"] = SETUP_SCENES["app-screen"] + [
    (1400, 345, 95, 1), (1420, 345, 95, 0)]
SETUP_SCENES["select-widget"] = SETUP_SCENES["setup-widgets"] + [
    (1550, 220, 130, 1), (1570, 220, 130, 0)]
SETUP_SCENES["widget-options"] = SETUP_SCENES["select-widget"] + [
    (1700, 215, 60, 1), (1720, 215, 60, 0)]
SETUP_SCENES["select-layout"] = SETUP_SCENES["widget-options"] + [
    (1850, 277, 133, 1), (1870, 277, 133, 0)]

LAYOUT = """version: 3
grid:
  columns: 4
  rows: 4
panels:
  - id: reading
    type: metric
    col: 0
    row: 0
    colSpan: 2
    rowSpan: 2
    config:
      metrics:
        - source: gvar1
          label: Reading
  - id: timer
    type: flight-timer
    col: 2
    row: 0
    colSpan: 2
    rowSpan: 1
    config:
      timer: 0
"""

STATE_LAYOUT = """version: 2
grid:
  columns: 4
  rows: 4
panels:
  - id: labels
    type: state
    col: 0
    row: 0
    colSpan: 2
    rowSpan: 2
    config:
      entries:
        - label: MODE
          states:
            - switch: SA^
              text: UP
            - switch: SA-
              text: MID
            - switch: SAv
              text: DOWN
        - label: GEAR
          states:
            - switch: SB^
              text: UP
            - switch: SBv
              text: DOWN
"""


def instrument_settings_rows(sd, shift):
    """Hide shared settings rows above ``shift`` and lift the rest, for stitched pages."""
    shared_ui = sd / "WIDGETS/AeroGrid/lib/settings_ui.lua"
    shared_source = shared_ui.read_text()
    shared_source = shared_source.replace(
        "function ui.description(view, text)",
        """local function captureNode(view, kind, properties)
    local node = lvgl[kind](view.dialog, properties)
    view.captureNodes[#view.captureNodes + 1] = { node = node, y = properties.y }
    return node
end

function ui.description(view, text)""")
    shared_source = shared_source.replace(
        "lvgl.label(view.dialog, {", 'captureNode(view, "label", {')
    shared_source = shared_source.replace(
        "lvgl.setting(view.dialog, {", 'captureNode(view, "setting", {')
    shared_source = shared_source.replace(
        "function ui.row(view, field)",
        "function ui.row(view, field)\n    view.captureNodes = {}")
    row_needle = "    return entry\nend\n\nfunction ui.advance(view)"
    if shared_source.count(row_needle) != 1:
        raise RuntimeError("Shared settings row changed; update stitched capture instrumentation.")
    shared_source = shared_source.replace(row_needle, """
    if view.nextY <= CAPTURE_SHIFT then
        view.captureShift = view.nextY - 4
        for _, item in ipairs(view.captureNodes) do lvgl.hide(item.node) end
    else
        for _, item in ipairs(view.captureNodes) do
            item.node:set({ y = item.y - (view.captureShift or 0) })
        end
    end
    return entry
end

function ui.advance(view)""".replace("CAPTURE_SHIFT", str(shift)))
    shared_ui.write_text(shared_source)


def prepare(sd, scene, shift=0):
    shutil.copytree(ROOT / "tests/fixtures/sdcard", sd)
    shutil.copytree(ROOT / "src/WIDGETS/AeroGrid", sd / "WIDGETS/AeroGrid")
    shutil.copytree(
        ROOT / "tests/fixtures/layouts/development",
        sd / "WIDGETS/AeroGrid/layouts",
        dirs_exist_ok=True,
    )
    shutil.copytree(ROOT / "tests/fixtures/panels", sd / "WIDGETS/AeroGrid/panels", dirs_exist_ok=True)
    # Keep capture scenes independent of the development model's extra screens.
    (sd / "MODELS/model1.yml").write_text("""semver: 3.0.0
header:
   name: "AEROGRID SHOT"
   bitmap: ""
   labels: ""
disableThrottleWarning: 1
limitData:
   31:
      name: "AGCAP1"
screenData:
   0:
      LayoutId: Layout1x1AM
      layoutData:
         zones:
            0:
               widgetName: AeroGrid
               widgetData:
                  options:
                     0:
                        type: Unsigned
                        value:
                           unsignedValue: 2
                     1:
                        type: Unsigned
                        value:
                           unsignedValue: THEME
""".replace("THEME", {"theme-modern-light": "2", "dashboard-light": "2", "theme-custom": "3"}.get(scene, "1")))
    if scene in DASHBOARD_SCENES + DEBRIEF_SCENES:
        model = sd / "MODELS/model1.yml"
        model.write_text(model.read_text().replace('name: "AEROGRID SHOT"', 'name: "Crack Yak"')
                         .replace('bitmap: ""', 'bitmap: "crackyak.png"') + """timers:
   0:
      start: 600
      value: 347
      mode: OFF
      persistent: 1
      name: "Flight"
""")
        shutil.copyfile(ROOT / "tools/capture-assets/crackyak.png", sd / "IMAGES/crackyak.png")
        widget = sd / "WIDGETS/AeroGrid"
        (widget / "capture-inputs.lua").write_text(
            DEBRIEF_INPUTS if scene in DEBRIEF_SCENES and scene != "debrief-history" else DASHBOARD_INPUTS)
        loader = widget / "lib/dashboard_loader.lua"
        loader_source = loader.read_text()
        if loader_source.count("support.environment()") != 1:
            raise RuntimeError("Service environment setup changed; update capture instrumentation.")
        loader.write_text(loader_source.replace(
            "support.environment()",
            'support.environment(assert(loadScript("/WIDGETS/AeroGrid/capture-inputs.lua"))())',
        ))
    if scene in SETUP_SCENES:
        # Show only the layouts included in the installation ZIP, not the
        # development fixture's review and diagnostic screens.
        for layout in (sd / "WIDGETS/AeroGrid/layouts").glob("*.yaml"):
            if layout.stem not in ("Empty", "Default"):
                layout.unlink()
        (sd / "AEROGRID/layout-registry.txt").write_text("Empty\nDefault\nHost\nTheme\n")
        (sd / "capture-ready.txt").write_text("native setup capture")
        return
    if scene in THEME_SCENES:
        layout = (ROOT / "tests/fixtures/layouts/development/Palette.yaml").read_text()
        mode = scene.removeprefix("theme-")
        if mode == "custom":
            source = sd / "WIDGETS/AeroGrid/themes/modern-dark.yml"
            custom = source.read_text()
            custom = custom.replace("name: modern-dark\n", "name: custom\n", 1)
            custom = custom.replace("label: Modern Dark\n", "label: Custom\n", 1)
            custom = custom.replace("accent: cyan\n", "accent: green\n", 1)
            custom = custom.replace("correctForContrast: false\n", "correctForContrast: true\n", 1)
            custom = custom.replace("canvas: 0x0A0C0E", "canvas: 0x101820", 1)
            custom = custom.replace("surface: 0x212830", "surface: 0x304050", 1)
            custom = custom.replace("text: 0xF4F6F7", "text: 0xFFF4DF", 1)
            user_themes = sd / "AEROGRID/themes"
            user_themes.mkdir(parents=True, exist_ok=True)
            (user_themes / "custom.yml").write_text(custom)
            (sd / "AEROGRID/theme-registry.txt").write_text("modern-dark\nmodern-light\ncustom\n")
    elif scene in FLIGHT_SETTINGS_SCENES:
        layout = "version: 5\ngrid:\n  columns: 4\n  rows: 4\npanels: []\n"
    elif scene in DASHBOARD_SCENES:
        layout = (ROOT / "src/WIDGETS/AeroGrid/layouts/Default.yaml").read_text()
    elif scene in ("debrief-settings", "debrief-tile"):
        layout = "version: 5\ngrid:\n  columns: 4\n  rows: 4\npanels: []\n" + DEBRIEF_SECTION
    elif scene in DEBRIEF_SCENES:
        layout = (ROOT / "src/WIDGETS/AeroGrid/layouts/Default.yaml").read_text() + DEBRIEF_SECTION
    elif scene in PANEL_SETTINGS_SCENES or scene == "chart-metric-entry":
        from capture_recipes import config_yaml, load_recipe
        kind = "chart" if scene == "chart-metric-entry" else scene.removesuffix("-settings")
        recipe = ROOT / f"tools/capture-recipes/{kind}.yaml"
        config = PANEL_DRAWER_CONFIG.get(kind) or load_recipe(recipe)["config"]
        settings = sd / "AEROGRID/models"
        settings.mkdir(parents=True, exist_ok=True)
        (settings / "AGCAP1.yaml").write_text(
            'version: 1\nmodelFilename: "model1.yml"\nrevision: 1\nflightCount: 42\narmed: "SFv"\n')
        layout = f"""version: 3
grid:
  columns: 4
  rows: 4
panels:
  - id: panel
    type: {kind}
    col: 0
    row: 0
    colSpan: 2
    rowSpan: 2
    config:
{config_yaml(config)}"""
    else:
        layout = STATE_LAYOUT if scene.startswith("state-") else LAYOUT
    if scene in ("navigation-tape", "navigation-location"):
        layout = """version: 3
grid:
  columns: 4
  rows: 4
panels:
  - id: nav
    type: navigation
    col: 0
    row: 0
    colSpan: 2
    rowSpan: 2
    config:
      source: GPS
"""
        from capture_recipes import fixture_inputs, load_recipe
        recipe = load_recipe(ROOT / "tools/capture-recipes/navigation.yaml")
        widget = sd / "WIDGETS/AeroGrid"
        (widget / "capture-inputs.lua").write_text(fixture_inputs(recipe))
        loader = widget / "lib/dashboard_loader.lua"
        loader.write_text(loader.read_text().replace(
            "support.environment()",
            'support.environment(assert(loadScript("/WIDGETS/AeroGrid/capture-inputs.lua"))())',
        ))
    if scene == "settings":
        layout = layout.replace("        - source: gvar1\n          label: Reading", """        - source: Alt
          label: Altitude
          unit: m
        - source: GSpd
          label: Speed
          unit: km/h""")
    (sd / "WIDGETS/AeroGrid/layouts/Default.yaml").write_text(layout)
    if scene in DASHBOARD_SCENES:
        settings = sd / "AEROGRID/models"
        settings.mkdir(parents=True, exist_ok=True)
        (settings / "AGCAP1.yaml").write_text(
            'version: 1\nmodelFilename: "model1.yml"\nrevision: 0\nflightCount: 42\n')
    if scene in DEBRIEF_SCENES:
        # Discovered sensors, so the debrief page finds every series source.
        model = sd / "MODELS/model1.yml"
        sensors = "".join(f"""   {index}:
      id1:
         id: {20 + index}
      id2:
         instance: 0
      label: "{label}"
      subId: 0
      type: TYPE_CUSTOM
      unit: {unit}
      prec: {prec}
      autoOffset: 0
      filter: 0
      logs: 1
      persistent: 0
      onlyPositive: 0
      cfg:
         custom:
            ratio: 0
            offset: 0
""" for index, (label, unit, prec) in enumerate(
            (("RxBt", 1, 2), ("RQly", 13, 0), ("1RSS", 17, 0), ("Alt", 9, 1), ("VSpd", 5, 1), ("Curr", 2, 1))))
        model.write_text(model.read_text() + "telemetrySensors:\n" + sensors)
        settings = sd / "AEROGRID/models"
        settings.mkdir(parents=True, exist_ok=True)
        (settings / "AGCAP1.yaml").write_text(
            'version: 1\nmodelFilename: "model1.yml"\nrevision: 1\nflightCount: 41\narmed: "SFv"\n'
            'flight:\n  requireReceiver: false\n  minFlightDuration: 1\n  disarmDuration: 1\n')
        if scene in ("debrief-view", "debrief-history"):
            shutil.copytree(DEBRIEF_ARCHIVE, sd / "AEROGRID/debriefs/AGCAP1/Default")
    main = sd / "WIDGETS/AeroGrid/main.lua"
    source = main.read_text()
    needle = "    refresh = refresh,"
    if source.count(needle) != 1:
        raise RuntimeError("Widget refresh export changed; update capture instrumentation.")
    if scene == "navigation-location":
        source = source.replace(needle, """
    refresh = function(context, widgetEvent, touchState)
        refresh(context, widgetEvent, touchState)
        if #context.errors > 0 then error(table.concat(context.errors, "\\n")) end
        if context.captureReady then return end
        if not context.locationDetails then
            context.capturePreviousLocation = nil
            return
        end
        local details = context.locationDetails
        assert(isFullScreen() and details.valid and details.code, "location QR not displayed")
        assert(not context.editorUi, "navigation tap opened editing")
        if details ~= context.capturePreviousLocation then
            context.captureLocationOpens = (context.captureLocationOpens or 0) + 1
            context.capturePreviousLocation = details
        end
        if context.captureLocationOpens < 3 then return end
        local file = assert(io.open("/capture-ready.txt", "w"))
        io.write(file, details.url)
        io.close(file)
        context.captureReady = true
    end,
""")
        main.write_text(source)
        return
    if scene in DASHBOARD_SCENES:
        source = source.replace(needle, """
    refresh = function(context, widgetEvent, touchState)
        refresh(context, widgetEvent, touchState)
        if #context.errors > 0 then error(table.concat(context.errors, "\\n")) end
        if not isFullScreen() or context.stage or context.reloadState or context.captureReady then return end
        if #context.panels ~= 7 then return end
        local expected = {
            ["receiver-battery"] = "4.06", ["link"] = "98",
            ["transmitter-battery"] = "8.1",
            ["flight-clock"] = "5:47", ["flight-count"] = "42",
        }
        for _, entry in ipairs(context.panels) do
            local instance = entry.instance
            if not instance or instance.stateName == "unavailable" or instance.stateName == "stale" then return end
            local text = expected[entry.placement.id]
            assert(text or entry.placement.id == "identity" or entry.placement.id == "outputs",
                "Default layout changed; update capture checks")
            if text and instance.text ~= text then return end
            if entry.placement.id == "identity" then
                if not instance.image or not instance.feed.available or instance.feed.name ~= "Crack Yak" then return end
            end
            if entry.placement.id == "outputs" then
                assert(instance.area.count >= 4, "Default outputs must fit the primary control channels")
                if #instance.rows < instance.area.count then return end
                for _, row in ipairs(instance.rows) do
                    if not row.feed or not row.feed.available or not row.available then return end
                end
            end
        end
        local file = assert(io.open("/capture-ready.txt", "w"))
        io.write(file, "production Default dashboard and sample readings verified")
        io.close(file)
        context.captureReady = true
    end,
""")
        main.write_text(source)
        return
    if scene in DEBRIEF_SCENES:
        if scene in ("debrief-settings", "debrief-tile"):
            instrument_settings_rows(sd, shift)
        source = source.replace(needle, """
    refresh = function(context, widgetEvent, touchState)
        refresh(context, widgetEvent, touchState)
        if #context.errors > 0 then error(table.concat(context.errors, "\\n")) end
        if not isFullScreen() or context.stage or context.reloadState or context.captureReady then return end
        local scene = "SCENE"
        local settle = function()
            context.captureSettled = (context.captureSettled or 0) + 1
            if context.captureSettled < 15 then return end
            local file = assert(io.open("/capture-ready.txt", "w"))
            io.write(file, "production Flight debrief scene ready")
            local view = context.editorUi and context.editorUi.drawerView
            if (scene == "debrief-settings" or scene == "debrief-tile") and view then
                io.write(file, string.format("\\ndrawer shift %d total %d row 0\\n",
                    view.captureShift or 0, view.nextY))
            end
            io.close(file)
            context.captureReady = true
        end
        if scene == "debrief-settings" or scene == "debrief-tile" then
            context.captureTicks = (context.captureTicks or 0) + 1
            if not context.editorUi then
                if context.captureTicks < 12 then return end
                context.editorDebriefRequest = true
                assert(context.editorController.openEditor(context), "capture could not open the Flight debrief page")
                return
            end
            local state = context.editorUi
            if state.buildStage or state.previewPending or state.previewRefresh
                or state.drawerBuild or state.drawerPending or state.mode ~= "debrief" then return end
            if scene == "debrief-tile" and not context.captureTileOpened then
                state.drawerPending = { action = "choice", choice = "edit", index = 2 }
                context.captureTileOpened = true
                return
            end
            return settle()
        end
        if scene == "debrief-history" then
            local state = context.debriefHistory
            if not state or not state.names or #state.names ~= 4 then return end
            for _, name in ipairs(state.names) do
                if not state.headers[name] then return end
            end
            if context.debriefHistoryModule.busy(context) then return end
            return settle()
        end
        local result = debriefResult(context)
        if not result or not context.debrief or context.debrief.result ~= result then return end
        if scene == "debrief-ready" then
            if not debriefReady(context) or not context.debriefPill or debriefPillStale(context) then return end
            return settle()
        end
        if not debriefShown(context) then
            if not context.openRequest and not debriefPillStale(context) and context.debriefPill then
                -- The same request a tap on the Debrief ready bar makes.
                requestOpen(context, "debrief", { swipe = true, released = true })
            end
            return
        end
        if not debriefReady(context) then return end
        -- Wait until both arrows know whether there's a flight that way.
        local browse = context.debriefBrowse
        if not browse or not browse.nav or browse.nav.older == nil or browse.nav.newer == nil then return end
        return settle()
    end,
""".replace("SCENE", scene))
        main.write_text(source)
        return
    if scene in THEME_SCENES:
        source = source.replace(needle, """
    refresh = function(context, widgetEvent, touchState)
        refresh(context, widgetEvent, touchState)
        if #context.errors > 0 then error(table.concat(context.errors, "\\n")) end
        if not isFullScreen() or context.stage or context.reloadState or context.captureReady then return end
        assert(#context.panels == 1 and context.panels[1].instance, "theme showcase not loaded")
        assert(context.theme.mode == "EXPECTED", "unexpected showcase theme")
        local file = assert(io.open("/capture-ready.txt", "w"))
        io.write(file, "production theme showcase ready")
        io.close(file)
        context.captureReady = true
    end,
""".replace("EXPECTED", mode))
        main.write_text(source)
        return
    if scene in FLIGHT_SETTINGS_SCENES:
        if scene == "model-settings":
            instrument_settings_rows(sd, shift)
            settings_ui = sd / "WIDGETS/AeroGrid/lib/model_settings_ui.lua"
            settings_source = settings_ui.read_text()
            settings_source = settings_source.replace(
                "state.smartStatus:set({ y = state.nextY })",
                "state.smartStatus:set({ y = state.nextY - (state.view.captureShift or 0) })")
            settings_source = settings_source.replace(
                "state.status:set({ y = state.nextY })",
                "state.status:set({ y = state.nextY - (state.view.captureShift or 0) })")
            settings_ui.write_text(settings_source)
        source = source.replace(needle, """
    refresh = function(context, widgetEvent, touchState)
        local scene = "SCENE"
        if scene == "aero-fullscreen-icon" and isFullScreen() and not context.captureEnteredFullscreen then
            assert(context.capturePreloadedMenu and context.capturePreloadedMenu == context.aerogridMenu,
                "first fullscreen entry must reuse the icon preloaded in App mode")
            assert(context.menuVisibleFullscreen == true, "update must show the icon before the first fullscreen refresh")
            context.captureEnteredFullscreen = true
        end
        refresh(context, widgetEvent, touchState)
        if #context.errors > 0 then error(table.concat(context.errors, "\\n")) end
        if scene == "aero-fullscreen-icon" and not isFullScreen() then
            context.capturePreloadedMenu = context.aerogridMenu
        end
        if string.sub(scene, 1, 21) == "model-settings-switch" and not context.captureSwitchConfigured then
            model.setLogicalSwitch(19, { func = 17, v1 = 0, v2 = 0, andSwitch = 0, delay = 0, duration = 0 })
            context.captureSwitchConfigured = true
        end
        local expectedFullscreen = scene ~= "native-app-icon"
        if isFullScreen() ~= expectedFullscreen or context.stage or context.reloadState or context.captureReady then return end
        if scene == "aero-fullscreen-icon" and not context.aerogridMenu then return end
        if scene == "aero-menu" or scene == "aero-menu-selected" then
            if not context.aerogridMenu or not context.aerogridMenu.open then return end
            if scene == "aero-menu-selected" and context.aerogridMenu.selected ~= 2 then return end
        end
        if scene == "model-settings-switch-select" then
            local flight = context.flightBroker.document.flight
            if not flight or flight.flightSwitch ~= "L20" then return end
        end
        if scene == "model-settings-autosave" or scene == "model-settings-exit" then
            local flight = context.flightBroker.document.flight
            if not flight or not flight.motorReversed then return end
            if scene == "model-settings-autosave" then
                assert(context.modelSettingsUi, "field save must leave Model settings open")
            elseif context.modelSettingsUi then
                context.modelSettingsUiModule.handle(context, EVT_VIRTUAL_EXIT)
                return
            end
        elseif string.sub(scene, 1, 14) == "model-settings" and not context.modelSettingsUi then
            return
        end
        if context.modelSettingsUi and context.modelSettingsUi.build then return end
        if "SCENE" == "aero-ui-setup" and (not context.editorUi or context.editorUi.buildStage) then return end
        assert(#context.panels == 0, "flight settings capture must use an Empty dashboard")
        local file = assert(io.open("/capture-ready.txt", "w"))
        io.write(file, "production Empty dashboard and AeroGrid menu ready")
        if scene == "model-settings" then
            local state = context.modelSettingsUi
            io.write(file, string.format("\\ndrawer shift %d total %d row 0\\n",
                state.view.captureShift or 0, state.nextY + state.height * 2))
        end
        io.close(file)
        context.captureReady = true
    end,
""".replace("SCENE", scene))
        main.write_text(source)
        return
    # Only the isolated copy is instrumented. Fullscreen is entered with a real
    # simulator long-press; these commands open the production editor/dialogs.
    source = source.replace(needle, """
    refresh = function(context, widgetEvent, touchState)
        refresh(context, widgetEvent, touchState)
        if #context.errors > 0 then error(table.concat(context.errors, "\\n")) end
        if not isFullScreen() or context.stage or context.reloadState then return end
        context.captureTicks = (context.captureTicks or 0) + 1
        if context.captureTicks < 12 then return end
        if not context.editorUi then
            assert(context.editorController.openEditor(context), "capture could not open editor")
            return
        end
        local state = context.editorUi
        if state.buildStage or state.previewPending or state.previewRefresh
            or state.drawerBuild or state.drawerPending then return end
        if not context.captureSceneOpened then
            state.session.selected = 1
            local scene = "SCENE"
            if scene == "settings" or string.sub(scene, -9) == "-settings" or scene == "navigation-tape" then
                context.editorDrawerModule.open(context, state, "configure")
            elseif scene == "metric-entry" or scene == "chart-metric-entry" then
                context.editorDrawerModule.open(context, state, "configure", "metrics", 1)
            elseif scene == "state-entry" then
                context.editorDrawerModule.open(context, state, "configure", "entries", 1)
            elseif scene == "state-condition" then
                context.editorDrawerModule.open(context, state, "configure", "entries", nil, { 1, "states", 1 })
            elseif scene == "exit" then
                state.session.dirty = true
                context.editorDrawerModule.openExit(context, state)
            elseif scene == "save-as" then
                context.editorDrawerModule.openName(context, state, "Sonic1")
            end
            if state.drawerFields then
                -- Stitched pages hide leading rows, up to DRAWER_SHIFT pixels,
                -- so rows that would need scrolling move into view. The
                -- native dialog scrolls to its focused row, so hiding rows
                -- (which are not focusable) is used instead of offsetting them.
                local _, config = state.handlers.editor.settings(state.session)
                local function shown(field)
                    local condition = field.visibleWhen
                    if type(condition) == "function" then return condition(config) end
                    if type(condition) ~= "table" then return true end
                    local matches = config[condition.key] == condition.value
                    if condition.invert then return not matches end
                    return matches
                end
                local function height(field)
                    if not shown(field) then return 0 end
                    return field.type == "section" and math.floor(state.drawerControlHeight * 0.625)
                        or state.drawerRowHeight
                end
                local shift, total = 0, 0
                for _, field in ipairs(state.drawerFields) do
                    total = total + height(field)
                end
                for _, field in ipairs(state.drawerFields) do
                    local rowHeight = height(field)
                    if rowHeight > 0 then
                        if shift + rowHeight > DRAWER_SHIFT then break end
                        shift = shift + rowHeight
                        field.visibleWhen = function() return false end
                    end
                end
                context.captureDrawer = string.format("drawer shift %d total %d row %d\\n",
                    shift, total, state.drawerRowHeight)
            end
            context.captureSceneOpened = true
            context.captureSettled = 0
            return
        end
        if "SCENE" == "navigation-tape" and not context.captureToggled then
            for _, row in ipairs(state.drawerControls) do
                if row.field.key == "showTape" then
                    state.drawerPending = { action = "write", field = row.field, value = true, control = row }
                    break
                end
            end
            lvgl.close(state.nativeDrawer)
            context.captureToggled = true
            return
        end
        if "SCENE" == "navigation-tape" and not context.captureResized then
            assert(state.handlers.editor.resize(state.session, 0, -1))
            assert(state.handlers.preview(state.session.draft))
            context.captureResized = true
            return
        end
        context.captureSettled = context.captureSettled + 1
        if context.captureSettled < 15 or context.captureReady then return end
        local file = assert(io.open("/capture-ready.txt", "w"))
        io.write(file, "production editor scene ready\\n")
        if context.captureDrawer then
            io.write(file, context.captureDrawer)
        end
        io.close(file)
        context.captureReady = true
    end,
""".replace("SCENE", scene).replace("DRAWER_SHIFT", str(shift)))
    main.write_text(source)


def decode(frame):
    rgb = bytearray()
    for (pixel,) in struct.iter_unpack("<H", frame):
        rgb.extend(((pixel >> 11) * 255 // 31, ((pixel >> 5) & 63) * 255 // 63,
                    (pixel & 31) * 255 // 31))
    return [bytes(rgb[y * 480 * 3:(y + 1) * 480 * 3]) for y in range(272)]


def write_png(path, rows):
    def chunk(kind, data):
        return (struct.pack(">I", len(data)) + kind + data
                + struct.pack(">I", zlib.crc32(kind + data)))
    width = len(rows[0]) // 3
    path.write_bytes(b"\x89PNG\r\n\x1a\n"
                     + chunk(b"IHDR", struct.pack(">IIBBBBB", width, len(rows), 8, 2, 0, 0, 0))
                     + chunk(b"IDAT", zlib.compress(b"".join(b"\0" + row for row in rows)))
                     + chunk(b"IEND", b""))


def verify_menu_icon_pair(native, fullscreen, radius=8):
    """Keep the native footprint, with only the fullscreen bottom-right rounded."""
    masks = []
    for rows in (native, fullscreen):
        background = rows[50][150:153]
        masks.append([[rows[y][x * 3:x * 3 + 3] != background for x in range(64)]
                      for y in range(64)])
    counts = []
    for name, mask in zip(("native", "fullscreen"), masks):
        points = [(x, y) for y, row in enumerate(mask) for x, visible in enumerate(row) if visible]
        if not points:
            raise RuntimeError(f"Missing {name} TX16S icon")
        bounds = (min(x for x, _ in points), min(y for _, y in points),
                  max(x for x, _ in points) + 1, max(y for _, y in points) + 1)
        if bounds != (0, 0, 45, 45):
            raise RuntimeError(f"Unexpected {name} TX16S icon bounds: {bounds}")
        counts.append(len(points))
    for y, row in enumerate(masks[1][:45]):
        span = [x for x, visible in enumerate(row) if visible]
        offset = max(0, y + 0.5 - (45 - radius))
        edge = min(44, int(45 - radius + (radius ** 2 - offset ** 2) ** 0.5 - 0.5)) if offset else 44
        # Allow one antialiased edge pixel in the RGB565 framebuffer.
        if not span or span != list(range(span[-1] + 1)) or abs(span[-1] - edge) > 1:
            raise RuntimeError("Fullscreen tab must be square with only its bottom-right corner rounded")
    return {"display": [480, 272], "bounds": [0, 0, 45, 45],
            "native_visible_pixels": counts[0], "visible_pixels": counts[1],
            "corner_radius": radius, "reserved_footprint": [47, 45]}


def verify_menu_grid(rows, selected):
    """Check the real TX16S frame, including inverse artwork and centered title."""
    pixel = lambda x, y: rows[y][x * 3:x * 3 + 3]
    black, white = b"\0\0\0", b"\xff\xff\xff"
    if pixel(34, 53) != black or pixel(445, 172) != black:
        raise RuntimeError("AeroGrid icon grid must have a black rectangular popup below the header")
    if any(pixel(x, 50) != white for x in range(34, 446)):
        raise RuntimeError("AeroGrid menu must use the native full-width title rule")
    if pixel(183, 54) != white or pixel(296, 54) != white or pixel(239, 72) != white:
        raise RuntimeError("AeroGrid menu must use the native tapered title tab")
    title = [x for y in range(54, 78) for x in range(34, 446) if pixel(x, y) == white]
    if not title or abs((min(title) + max(title)) / 2 - 239.5) > 2:
        raise RuntimeError("AeroGrid menu title must be visibly centered")
    for index, left in enumerate((46, 146, 246, 346), 1):
        background, foreground = (white, black) if index == selected else (black, white)
        if pixel(left + 3, 84) != background:
            raise RuntimeError("AeroGrid selected tile must invert to white")
        # A static :set(file=...) silently fails to reload StaticImage in 2.12.
        # Require actual opposite-color glyph pixels, not just a valid PNG path.
        icon = [pixel(x, y) for y in range(87, 117) for x in range(left + 29, left + 59)]
        if icon.count(foreground) < 30 or icon.count(background) < 30:
            raise RuntimeError("AeroGrid tile icon is missing or has the wrong selection color")
    return {"popup": [34, 49, 412, 124], "selected": selected, "icons": ["model", "theme", "stats", "notes"]}


def dialog_geometry(rows):
    """Locate the native dialog's title bar and scrolling body in one frame."""
    pixel = lambda x, y: rows[y][x * 3:x * 3 + 3]
    # Title text is short, so its rows still contain mostly title color.
    title = max((pixel(x, 40) for x in range(480)), key=lambda color: rows[40].count(color))
    count = lambda y: sum(pixel(x, y) == title for x in range(480))
    top = 40
    while top > 0 and count(top - 1) > 240:
        top -= 1
    body = 40
    while count(body) > 240:
        body += 1
    edge = [x for x in range(480) if pixel(x, top + 1) == title]
    left, right = edge[0], edge[-1] + 1
    background = pixel(left + 2, body + 1)
    bottom = body
    while bottom < 272 and pixel(left + 2, bottom) == background:
        bottom += 1
    return left, right, top, body, bottom, background


def stitch(frames, guard):
    """Join the title bar and successive body pages into one tall drawer image.

    Each frame is (rows, shift): its body shows drawer content starting
    ``shift`` pixels down. Content within ``guard`` pixels of a later page's
    top (blank margin and its focused first row) comes from the page before.
    """
    left, right, top, body, bottom, background = dialog_geometry(frames[0][0])
    height = bottom - body
    crop = lambda row: row[left * 3:right * 3]
    # Paint over the native scrollbar, which reflects only the hidden-row page.
    clear = lambda row: row[:-12 * 3] + background * 12
    output = [crop(row) for row in frames[0][0][top:body]]
    blank = background * (right - left)
    end = frames[-1][1] + height
    content = []
    for offset in range(end):
        for index, (rows, shift) in enumerate(frames):
            if offset < shift + height and (index == 0 or offset >= shift + guard):
                content.append(clear(crop(rows[body + offset - shift])))
                break
        else:
            raise RuntimeError(f"Stitched pages do not cover drawer offset {offset}")
    used = [index for index, row in enumerate(content) if row != blank]
    if not used:
        raise RuntimeError("Drawer capture has no content")
    return output + content[:min(len(content), used[-1] + 1 + used[0])]


def capture(executable, library, directory, scene, shift=0):
    if directory.is_symlink():
        raise RuntimeError(f"Capture directory must not be a symlink: {directory}")
    if directory.exists():
        shutil.rmtree(directory)
    directory.mkdir()
    sd = directory / "sdcard"
    prepare(sd, scene, shift)
    regions = directory / "regions.txt"
    regions.write_text("0 0 480 272\n")
    frame = directory / "frame.rgb565"
    mode = "fullscreen"
    if scene in FLIGHT_SETTINGS_SCENES:
        actions = directory / "actions.txt"
        script = "500 200 140 1\n600 200 140 0\n850 18 18 1\n860 18 18 0\n"
        if scene == "native-app-icon":
            script = "500 479 271 0\n"
        elif scene == "aero-fullscreen-icon":
            script = "500 200 140 1\n600 200 140 0\n"
        if scene.startswith("model-settings"):
            script += "1100 140 100 1\n1120 140 100 0\n"
        elif scene == "aero-ui-setup":
            script += "1100 240 100 1\n1120 240 100 0\n"
        elif scene == "aero-menu-selected":
            # Move after pressing so the second tile is highlighted without
            # activating UI setup when the gesture ends.
            script += "1100 228 120 1\n1110 240 122 1\n1120 240 122 0\n"
        if scene in ("model-settings-reset", "model-settings-bottom", "model-settings-switch", "model-settings-switch-select"):
            ticks = (1350, 1550, 1750) if scene == "model-settings-reset" else (1350, 1550)
            for tick in ticks:
                script += (f"{tick} 390 220 1\n{tick + 20} 390 170 1\n"
                           f"{tick + 40} 390 110 1\n{tick + 60} 390 65 1\n"
                           f"{tick + 80} 390 65 0\n")
            if scene != "model-settings-reset":
                # Keep the count source and whole Flight status switch row in view.
                script += "1750 390 220 1\n1770 390 177 1\n1790 390 134 1\n1810 390 90 1\n1830 390 90 0\n"
            if scene == "model-settings-reset":
                # A short drag past the Flight status switch keeps the Session reset section in view.
                script += "1950 390 220 1\n1970 390 187 1\n1990 390 154 1\n2010 390 120 1\n2030 390 120 0\n"
            if scene.startswith("model-settings-switch"):
                script += "2600 330 206 1\n2620 330 206 0\n"
            if scene == "model-settings-switch-select":
                script += "2770 220 170 1\n2790 220 170 0\n"
        if scene in ("model-settings-autosave", "model-settings-exit", "model-settings-motor"):
            script += ("1450 390 220 1\n1470 390 170 1\n"
                       "1490 390 110 1\n1510 390 65 1\n1530 390 65 0\n")
            if scene != "model-settings-motor":
                script += "1750 270 110 1\n1770 270 110 0\n"
        actions.write_text(script)
        mode = "actions=" + str(actions)
    if scene == "debrief-history":
        # Long-press into fullscreen, tap the AeroGrid icon, then the Debrief history tile.
        actions = directory / "actions.txt"
        actions.write_text("500 200 140 1\n600 200 140 0\n850 18 18 1\n860 18 18 0\n"
                           "1100 390 120 1\n1120 390 120 0\n")
        mode = "actions=" + str(actions)
    if scene == "navigation-location":
        actions = directory / "actions.txt"
        actions.write_text(
            "500 200 140 1\n600 200 140 0\n"
            "850 100 80 1\n860 100 80 0\n1000 410 245 1\n1010 410 245 0\n"
            "1150 100 80 1\n1160 100 80 0\n1300 410 245 1\n1310 410 245 0\n"
            "1450 100 80 1\n1460 100 80 0\n")
        mode = "actions=" + str(actions)
    if scene in SETUP_SCENES:
        actions = directory / "actions.txt"
        actions.write_text("".join(" ".join(map(str, action)) + "\n"
                                  for action in SETUP_SCENES[scene]))
        mode = "actions=" + str(actions)
    with (directory / "simulator.log").open("w") as log:
        try:
            flight = scene in ("debrief-ready", "debrief-view")
            environment = dict(os.environ, CAPTURE_TICKS="9000") if flight else None
            subprocess.run([str(executable), str(library), str(sd), str(frame),
                            str(regions), mode], stdout=log, env=environment,
                           stderr=subprocess.STDOUT, check=True, timeout=120 if flight else 45)
        except (subprocess.CalledProcessError, subprocess.TimeoutExpired) as error:
            raise RuntimeError(f"Capture failed; inspect {directory / 'simulator.log'}") from error
    pixels = frame.read_bytes()
    if scene == "model-settings-switch-select":
        settings = sd / "AEROGRID/models/AGCAP1.yaml"
        if not settings.is_file() or 'flightSwitch: "L20"' not in settings.read_text():
            raise RuntimeError("Native logical switch selection was not persisted")
    if scene in ("model-settings-autosave", "model-settings-exit"):
        settings = sd / "AEROGRID/models/AGCAP1.yaml"
        if not settings.is_file() or "motorReversed: true" not in settings.read_text():
            raise RuntimeError("Model field change was not persisted automatically")
    if len(pixels) != 480 * 272 * 2:
        raise RuntimeError("Unexpected framebuffer size")
    drawer = None
    for line in (sd / "capture-ready.txt").read_text().splitlines():
        words = line.split()
        if words[:1] == ["drawer"]:
            drawer = dict(zip(words[1::2], map(int, words[2::2])))
    rows = decode(pixels)
    if scene in ("aero-menu", "aero-menu-selected"):
        report = verify_menu_grid(rows, 1 if scene == "aero-menu" else 2)
        (directory / "menu-grid.json").write_text(json.dumps(report, indent=2) + "\n")
    return rows, drawer


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--companion", type=Path, default=Path("/Applications/EdgeTX Companion 2.12.app"))
    parser.add_argument("--scene", choices=SCENES + tuple(SETUP_SCENES) + THEME_SCENES + DASHBOARD_SCENES + FLIGHT_SETTINGS_SCENES
                        + DEBRIEF_SCENES)
    args = parser.parse_args()
    library = args.companion / "Contents/Resources/libedgetx-tx16s-simulator.dylib"
    if not library.is_file():
        parser.error(f"Simulator library not found: {library}")
    architecture = subprocess.check_output(["lipo", "-archs", str(library)], text=True).split()
    if len(architecture) != 1:
        parser.error("A single-architecture simulator library is required.")
    OUTPUT.mkdir(parents=True, exist_ok=True)
    executable = OUTPUT / "capture-native"
    subprocess.run(["clang++", "-std=c++11", "-arch", architecture[0],
                    str(ROOT / "tools/capture-native.cpp"),
                    f"-Wl,-rpath,{args.companion / 'Contents/Frameworks'}",
                    "-o", str(executable)], check=True)
    for scene in (args.scene,) if args.scene else SCENES + tuple(SETUP_SCENES):
        directory = OUTPUT / scene
        rows, drawer = capture(executable, library, directory, scene)
        if scene in STITCHED_SCENES:
            if drawer is None:
                raise RuntimeError(f"{scene} did not report drawer geometry")
            _, _, _, body, bottom, _ = dialog_geometry(rows)
            height = bottom - body
            guard = drawer["row"] + 24
            frames = [(rows, 0)]
            # 24 px allows for the dialog's own top padding around the rows.
            padding = 0 if scene == "model-settings" else 24
            while frames[-1][1] + height < drawer["total"] + padding:
                page, report = capture(executable, library,
                                       directory.with_name(f"{scene}-page{len(frames)}"),
                                       scene, frames[-1][1] + height - guard)
                if report["shift"] <= frames[-1][1]:
                    raise RuntimeError(f"{scene} drawer rows do not fit one page")
                frames.append((page, report["shift"]))
            rows = stitch(frames, guard)
        write_png(directory / f"{scene}.png", rows)
        print(directory / f"{scene}.png")
        if scene in ("native-app-icon", "aero-fullscreen-icon"):
            pair = [OUTPUT / name / "frame.rgb565" for name in ("native-app-icon", "aero-fullscreen-icon")]
            if all(path.is_file() for path in pair):
                report = verify_menu_icon_pair(*(decode(path.read_bytes()) for path in pair))
                (OUTPUT / "icon-parity.json").write_text(json.dumps(report, indent=2) + "\n")
    (OUTPUT / "provenance.json").write_text(json.dumps({
        "revision": subprocess.check_output(["git", "rev-parse", "HEAD"], text=True).strip(),
        "simulator": str(library),
        "simulator_sha256": hashlib.sha256(library.read_bytes()).hexdigest(),
        "source_sha256": {
            str(path.relative_to(ROOT)): hashlib.sha256(path.read_bytes()).hexdigest()
            for path in sorted((ROOT / "src/WIDGETS/AeroGrid").rglob("*"))
            if path.is_file()
        },
        "capture_sha256": {
            path.name: hashlib.sha256(path.read_bytes()).hexdigest()
            for path in (Path(__file__), ROOT / "tools/capture-native.cpp")
        },
        "dashboard_sample": ({
            "layout": "src/WIDGETS/AeroGrid/layouts/Default.yaml",
            "inputs": DASHBOARD_INPUTS,
            "timer_remaining_seconds": 347,
            "timer_start_seconds": 600,
            "model": "Crack Yak",
            "bitmap": "tools/capture-assets/crackyak.png",
            "bitmap_sha256": hashlib.sha256(
                (ROOT / "tools/capture-assets/crackyak.png").read_bytes()).hexdigest(),
            "disclosure": "Synthetic telemetry, TX voltage, and switch inputs through real services; "
                          "isolated firmware timer and global variables; unmodified production layout and theme.",
        } if args.scene in DASHBOARD_SCENES else None),
        "method": ("Native TX16S framebuffer; fullscreen production Default dashboard with isolated sample inputs."
                   if args.scene in DASHBOARD_SCENES else
                   ("Native TX16S framebuffer; production Default dashboard with a sample debrief section "
                    "and the four example saved flights from the AG Debrief fixture. "
                    "Native taps open the AeroGrid menu and Debrief history."
                    if args.scene == "debrief-history" else
                    "Native TX16S framebuffer; isolated empty dashboard with a sample debrief section. "
                    "Settings drawers are cropped to the dialog and stitched."
                    if args.scene in ("debrief-settings", "debrief-tile") else
                    "Native TX16S framebuffer; production Default dashboard with a sample debrief section. "
                    "A scripted flight arms SF and drives the motor channel and synthetic telemetry "
                    "through real services, which detect, record and show the flight."
                    + (" The four example saved flights from the AG Debrief fixture are older, so the "
                       "previous arrow is enabled." if args.scene == "debrief-view" else ""))
                   if args.scene in DEBRIEF_SCENES else
                   "Native TX16S framebuffer; isolated sample layouts and editor command automation."
                   + (" Configuration drawers are cropped to the dialog and stitched from pages whose "
                      "leading rows are hidden in the isolated copy; the native scrollbar is painted over."
                      if set(STITCHED_SCENES) & set((args.scene,) if args.scene else SCENES) else "")),
        "scenes": (args.scene,) if args.scene else SCENES + tuple(SETUP_SCENES),
    }, indent=2) + "\n")


if __name__ == "__main__":
    main()
