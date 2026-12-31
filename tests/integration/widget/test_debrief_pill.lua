-- SPDX-License-Identifier: GPL-2.0-only

-- The debrief bar stays until reset and supports tapping without taking the
-- widget's App-mode long press.

local root = ... or "."
local fixture = assert(loadfile(root .. "/tests/support/widget_fixture.lua"))().new()
fixture.reset()
local definition = fixture.module("main.lua")
local context = fixture.createLoaded(nil, { Layout = "review-navigation", Theme = 3 }, nil, definition)
local other = fixture.createLoaded(nil, { Layout = "review-navigation", Theme = 3 }, nil, definition)
fixture.pump(context, 40)
fixture.pump(other, 40)

EVT_TOUCH_FIRST, EVT_TOUCH_SLIDE, EVT_TOUCH_TAP, EVT_TOUCH_BREAK = 9101, 9102, 9103, 9104
EVT_VIRTUAL_EXIT = 9106

local LONG = "DEBRIEF READY (LONG-PRESS, THEN TAP)"
local SHORT = "DEBRIEF READY (TAP TO OPEN)"
local CLOSE = "DEBRIEF (TAP TO CLOSE, LONG-TAP TO DISMISS)"

local worst = 0
local current
local function callback(event, touch)
    local instructions = 0
    debug.sethook(function()
        instructions = instructions + 100
    end, "", 100)
    definition.refresh(context, event, touch)
    debug.sethook()
    worst = math.max(worst, instructions)
    fixture.lvglMock.settle()
end
local function settle(count)
    for _ = 1, count or 5 do
        fixture.tick(5)
        callback()
    end
end
local function input(event, touch)
    fixture.tick(20)
    callback(event, touch)
    for _ = 1, 200 do
        if not (context.inputQueue or context.openRequest or context.hostKind) then
            return
        end
        callback()
    end
    error("input did not settle")
end
local function build()
    for _ = 1, 1000 do
        local state = context.debrief
        if state and state.result == current and context.debriefModule.ready(state) then
            settle(2)
            return
        end
        fixture.tick(5)
        callback()
    end
    error("debrief view was not built")
end

local H = context.zone.h
local function touch(y, startY, extra)
    local point = { x = 240, y = y, startX = 240, startY = startY }
    for key, value in pairs(extra or {}) do
        point[key] = value
    end
    return point
end

--- The pill's visible text, or nil when no pill is on screen.
local function pill(host)
    host = host or context
    local ui = host.debriefPill and host.debriefPill.ui
    if not ui or host.pillLayer.hidden then
        return nil
    end
    local p = host.pillLayer.properties
    return ui.label.properties.text,
        {
            x = p.x,
            y = p.y + host.debriefOverlay.properties.y + host.debriefViewport.properties.y,
            w = p.w,
            h = p.h,
        }
end

local chartColumns = context.chartColumns
local function makeResult(title)
    local columns = chartColumns.new(100, 1000, nil, { passive = true })
    for at = 0, 1000, 5 do
        columns:sample(at, 4.2 - at / 1500, false, false, 0)
    end
    return {
        duration = 6000,
        flight = 7,
        model = "Edge 540",
        tiles = {
            {
                config = { title = title, colSpan = 4, rowSpan = 2 },
                series = {
                    {
                        config = { source = "RxBt", statistic = "min", unit = "V" },
                        value = 3.6,
                        level = "normal",
                        columns = columns,
                        levels = {},
                    },
                },
            },
        },
    }
end

local runtime = context.serviceRuntime
local realDebrief = runtime.byId.debrief
runtime.byId.debrief = {
    result = function()
        return current
    end,
}

-- Pure fit: long text, then the short one, then nothing.
local view = context.debriefModule or assert(loadfile(root .. "/src/WIDGETS/AeroGrid/lib/debrief_view.lua"))()
local measure = context.themeBuilder.measureText
assert(view.pillFit(context, false, 480, 272) == LONG)
assert(view.pillFit(context, true, 480, 272) == SHORT)
assert(view.pillFit(context, true, 480, 272, true) == CLOSE)
local narrow = measure(SMLSIZE, "DEBRIEF READY") + 18
assert(view.pillFit(context, false, narrow, 272) == "DEBRIEF READY", "a narrow zone shows the short text")
assert(view.pillFit(context, false, narrow - 10, 272) == nil, "a too narrow zone shows no pill")
assert(view.pillFit(context, false, 480, 20) == nil, "a too short zone shows no pill")

-- The bar shows the build's progress, then offers to open the complete view.
local page = context.page
assert(not context.pageBuiltFullscreen, "the page was built in App mode")
fixture.lvglMock.setFullScreen(true)
settle(20)
assert(context.page == page and not pill(), "no debrief, no pill")
current = makeResult("Pack")
settle(2)
assert(context.debrief and not context.debriefModule.ready(context.debrief), "the view is still building")
local preparing = pill()
assert(string.find(preparing, "^PREPARING DEBRIEF %d+%%$"), "the bar says it is preparing: " .. tostring(preparing))
local ui = context.debriefPill.ui
local green = ui.meter.properties.color
assert(green == context.theme.color.green, "the dark debrief keeps its green accent")
assert(ui.label.properties.color == context.theme.color.canvas, "the dark debrief keeps its existing text color")
assert(ui.fill.properties.color ~= green and not ui.meter.hidden, "a muted track fills with green as it builds")
assert(
    ui.fill.properties.opacity == nil and ui.bottom.properties.color == ui.fill.properties.color,
    "one uniform track"
)
assert(ui.arrow.hidden, "no open arrow while preparing")
input(EVT_TOUCH_FIRST, touch(H - 5, H - 5))
fixture.tick(20)
callback(EVT_TOUCH_BREAK, touch(H - 5, H - 5))
settle()
assert(not context.openRequest and not context.debrief.shown, "a tap on the preparing bar does nothing")
local previousFill = ui.meter.properties.w
build()
settle()
assert(context.debriefModule.ready(context.debrief) and pill() == SHORT, "the bar offers to open once complete")
assert(ui.fill.properties.color == green and ui.meter.hidden and not ui.arrow.hidden, "the ready bar is solid green")
assert(previousFill < context.zone.w, "the fill had not reached the end while preparing")
input(EVT_TOUCH_FIRST, touch(H - 5, H - 5))
fixture.tick(20)
callback(EVT_TOUCH_BREAK, touch(H - 5, H - 5))
settle()
assert(context.debrief.shown and pill() == CLOSE, "the tap opens with the close bar visible")
assert(context.pillLayer.parent == context.debrief.ui.viewport, "the bar shares the scrolling debrief canvas")
assert(context.debriefOverlay.properties.y == 0, "the bar reaches the top when the sheet is open")
assert(context.debrief.ui.content.properties.y == context.debrief.barHeight, "content begins below the bar")
input(EVT_VIRTUAL_EXIT)
settle()
assert(pill() == SHORT, "fullscreen pill says tap to open: " .. tostring(pill()))

-- Leaving fullscreen keeps the page. A pill built in fullscreen would take
-- the long press there, so it is rebuilt outside fullscreen.
fixture.lvglMock.setFullScreen(false)
settle(20)
local text, box = pill()
assert(context.page == page and text == LONG, "outside fullscreen the pill says to long-press: " .. tostring(text))
assert(box.x == 0 and box.w == context.zone.w, "the bar spans the dashboard")
assert(box.y + box.h == H and box.y > H - 40, "the bar meets the bottom edge")
assert(not pill(other), "each dashboard shows its own pill")
local function builtOutside(object)
    if object.builtFullscreen then
        return false
    end
    for _, child in ipairs(object.children) do
        if not builtOutside(child) then
            return false
        end
    end
    return true
end
assert(
    #context.pillLayer.children > 0 and builtOutside(context.pillLayer),
    "no fullscreen-built pill outside fullscreen"
)

-- App mode is not widget fullscreen either.
fixture.lvglMock.setAppMode(true)
settle()
assert(pill() == LONG, "App mode keeps the long-press wording")
fixture.lvglMock.setAppMode(false)

-- Rebuilt panels land in the panel layer, below the pill; the page itself
-- gains nothing, however often its panels are replaced.
local function indexOf(object)
    for index, child in ipairs(page.children) do
        if child == object then
            return index
        end
    end
end
local pageObjects, containers = #page.children, context.panels[1].container
local pillWorst = worst
for _ = 1, 5 do
    for _, entry in ipairs(context.panels) do
        entry.builtFullscreen = true
    end
    settle(40)
    assert(not context.appRebuild, "panels rebuilt")
end
-- Rebuilding a panel is the loader's cost, not the pill's.
worst = pillWorst
assert(context.panels[1].container ~= containers, "panels got new containers")
assert(#page.children == pageObjects, "panel rebuilds left objects on the page: " .. #page.children)
assert(context.panels[1].container.parent == context.panelLayer, "panels sit in the panel layer")
assert(
    indexOf(context.panelLayer) < indexOf(context.debriefOverlay) and pill() == LONG,
    "the sheet stays above the panels"
)

local header = context.debriefPill.ui
local fillWrites, bottomWrites = header.fill.writes, header.bottom.writes
fixture.lvglMock.setFullScreen(true)
for _ = 1, 20 do
    settle(1)
    assert(
        context.debriefPill.ui == header and not context.pillLayer.hidden,
        "entering fullscreen must not rebuild or hide the header"
    )
end
assert(
    header.fill.writes == fillWrites and header.bottom.writes == bottomWrites,
    "a text-only change must not update the green background"
)
assert(pill() == SHORT, "back in fullscreen the pill says tap to open")
assert(header.label.properties.w == measure(SMLSIZE, SHORT), "the existing label is resized to the short wording")

-- A drag does not open the debrief.
input(EVT_TOUCH_FIRST, touch(H - 5, H - 5))
input(EVT_TOUCH_SLIDE, touch(H - 40, H - 5))
input(EVT_TOUCH_BREAK, touch(H - 40, H - 5))
settle()
assert(not context.debrief.shown and pill() == SHORT, "dragging the closed bar does not open it")

-- A tap opens and a tap closes; leaving fullscreen retains the same available
-- debrief until it is cleared.
input(EVT_TOUCH_FIRST, touch(H - 5, H - 5))
input(EVT_TOUCH_BREAK, touch(0, 0))
settle()
assert(context.debrief.shown and pill() == CLOSE, "a tap opens and changes the bar")
local _, raised = pill()
assert(raised.y == 0, "the same bar stays at the top of the open sheet")
input(EVT_TOUCH_FIRST, touch(5, 5))
input(EVT_TOUCH_BREAK, touch(0, 0))
settle()
assert(not context.debrief.shown and pill() == SHORT, "tapping the bar closes and restores the open prompt")
fixture.lvglMock.setFullScreen(false)
fixture.pump(context, 40)
build()
assert(pill() == LONG, "the bar survives viewing, leaving fullscreen and rebuilding")
input(EVT_TOUCH_FIRST, touch(H - 5, H - 5))
input(EVT_TOUCH_BREAK, touch(H - 5, H - 5))
assert(not context.debrief.shown and not context.openRequest, "a bar tap outside fullscreen cannot open the debrief")

-- The next flight's debrief brings a new pill; a session reset removes it.
current = makeResult("Next")
build()
assert(pill() == LONG, "a new debrief shows the pill again")
current = nil
settle()
assert(not pill(), "a session reset removes the pill")

-- A reset can retire the view while EdgeTX is not running its reference
-- cleanup. A later debrief must wait, not build controls that cleanup deletes.
current = makeResult("Before reset")
build()
local viewport = context.debriefViewport
fixture.lvglMock.setDeferCleanup(true)
current = nil
settle()
assert(not context.debrief and context.debriefCleared, "the reset waits for native cleanup")
current = makeResult("After reset")
settle(10)
assert(not context.debrief, "a new view cannot reuse a viewport awaiting cleanup")
fixture.lvglMock.setDeferCleanup(false)
build()
assert(context.debriefViewport == viewport, "resets reuse the viewport without accumulating page objects")
assert(pill() == LONG and #context.errors == 0, "the next debrief is usable after delayed cleanup")
fixture.lvglMock.setFullScreen(true)
settle(20)
assert(pill() == SHORT and not context.debriefPill.ui.label.invalid, "the rebuilt pill has live controls")
input(EVT_TOUCH_FIRST, touch(H - 5, H - 5))
input(EVT_TOUCH_BREAK, touch(H - 5, H - 5))
assert(context.debrief.shown, "the next debrief still opens")
input(EVT_VIRTUAL_EXIT)

-- Exercise the host's real session-reset queue, not just result replacement.
runtime.byId.debrief = realDebrief
realDebrief.latest = current
context.sessionResetPending = true
settle(40)
assert(not context.sessionResetPending and not realDebrief:result(), "the flight session was reset")
assert(not context.debrief and not pill() and #context.errors == 0, "reset removes the debrief without errors")

-- Includes a layout reflow, which may share its callback with a menu turn or
-- with task enrollment.
assert(worst < 18500, "pill callback exceeded budget: " .. worst)
runtime.byId.debrief = realDebrief

local light = fixture.createLoaded(nil, { Layout = "review-navigation", Theme = "modern-light" }, nil, definition)
fixture.pumpUntil(light, function(host)
    return not host.debriefDerivePending
end, 200, 5)
local lightResult = makeResult("Light")
lightResult.saveAttempted, lightResult.saveError = true, "Cannot write debrief: SD card full"
light.serviceRuntime.byId.debrief = {
    result = function()
        return lightResult
    end,
}
assert(
    fixture.pumpUntil(light, function(host)
        return host.debriefPill and host.debriefPill.ui and host.debriefPill.progress ~= nil
    end, 100, 5),
    "the light debrief shows preparation"
)
local lightUi = light.debriefPill.ui
assert(lightUi.meter.properties.color == lcd.RGB(0x0F6B78), "the light progress fill uses teal")
assert(lightUi.label.properties.color == lcd.RGB(0xFFFFFF), "the light preparing label uses white text")
local packedTrack = lightUi.track >> 16
local trackRgb = ((packedTrack >> 11 & 31) * 255 // 31) * 65536
    + ((packedTrack >> 5 & 63) * 255 // 63) * 256
    + (packedTrack & 31) * 255 // 31
assert(
    light.themeBuilder.contrast(light.theme.rgb.debriefText, trackRgb) >= 4.5,
    "white preparing text stays readable on the quantized muted track"
)
assert(
    fixture.pumpUntil(light, function(host)
        return host.debrief and host.debriefModule.ready(host.debrief)
    end, 1000, 5),
    "the light debrief finishes building"
)
fixture.pump(light, 2)
assert(
    string.find(table.concat(light.debrief.saveNotice, " "), lightResult.saveError, 1, true),
    "the in-memory debrief explains the save failure"
)
assert(lightUi.fill.properties.color == lcd.RGB(0x0F6B78), "the ready light bar is teal")
assert(lightUi.bottom.properties.color == lightUi.fill.properties.color, "the full ready bar uses one color")
assert(lightUi.arrow.properties.color == lcd.RGB(0xFFFFFF), "the light ready arrow uses white")
assert(lightUi.label.properties.color == lcd.RGB(0xFFFFFF), "the light ready label stays white")

-- A real flight ending with the editor open must not leave a debrief or pill
-- behind after a paused bench re-arm, including when the editor closes.
do
    local path = fixture.makeWidget(
        "paused-rearm-pill",
        [[
version: 5
grid:
  columns: 4
  rows: 4
panels:
  - id: voltage
    type: metric
    col: 0
    row: 0
    colSpan: 2
    rowSpan: 2
    config:
      metrics:
        - source: RxBt
          label: Pack
]]
    )
    local flightConfig = fixture.module("lib/flight_config.lua")
    fixture.modelSettings({
        armed = "L01",
        flightCount = 0,
        flight = flightConfig.resolve({ minFlightDuration = 1, disarmDuration = 1, countSource = "gv9" }),
    }, path)
    model.setGlobalVariable(8, 0, 842)
    fixture.radio.fields.ch3 = { id = 306, name = "ch3" }
    fixture.radio.values[306], fixture.radio.rssi, fixture.radio.logicalSwitches[1] = 0, 80, false
    local pausedDefinition = fixture.module("main.lua")
    local paused = fixture.createLoaded(nil, { Layout = "Default", Theme = 3 }, path, pausedDefinition)
    assert(
        fixture.pumpUntil(paused, function(host)
            return not host.debriefDerivePending and host.serviceRuntime.byId.debrief ~= nil
        end, 400, 5),
        "the real recorder is configured"
    )
    fixture.radio.logicalSwitches[1] = true
    assert(
        fixture.pumpUntil(paused, function(host)
            return host.flightBroker.state.active
        end, 200, 5),
        "the flight starts"
    )
    fixture.pump(paused, 40, 5)
    paused.editorController.openEditor(paused)
    assert(
        fixture.pumpUntil(paused, function(host)
            return host.editorUi and not host.editorUi.buildStage
        end, 400, 5),
        "the editor opens during the flight"
    )
    local recorder = paused.serviceRuntime.byId.debrief
    local refresh, update = pausedDefinition.refresh, recorder.update
    local captureBegan, endCost, captureCost
    function recorder:update(...)
        local job, result = self.job, self.latest
        local used, busy = update(self, ...)
        if not job and (self.job or self.latest and self.latest ~= result) then
            captureBegan = true
        end
        return used, busy
    end
    function pausedDefinition.refresh(...)
        local completed, count = paused.flightBroker.state.completedAt, 0
        captureBegan = false
        fixture.lvglMock.setPropertyValidation(false)
        fixture.lvglMock.setCallCounting(false)
        fixture.lcdMock.setTextMeasurement(false)
        debug.sethook(function()
            count = count + 1
        end, "", 200)
        refresh(...)
        debug.sethook()
        fixture.lvglMock.setPropertyValidation(true)
        fixture.lvglMock.setCallCounting(true)
        fixture.lcdMock.setTextMeasurement(true)
        if paused.flightBroker.state.completedAt ~= completed then
            endCost = count * 200
        end
        if captureBegan then
            captureCost = count * 200
        end
    end
    fixture.radio.logicalSwitches[1], fixture.radio.rssi = false, 0
    assert(
        fixture.pumpUntil(paused, function()
            return recorder:result() ~= nil
        end, 400, 5),
        "the paused flight produces a debrief"
    )
    pausedDefinition.refresh, recorder.update = refresh, update
    assert(endCost and captureCost, "measure callbacks that actually confirm an end and begin capture")
    assert(endCost < 20000 and captureCost < 20000, "flight end and capture callbacks stay within the firmware budget")
    print(
        string.format(
            "  external-count flight end callback: %d; capture-begin callback: %d instructions",
            endCost,
            captureCost
        )
    )
    local session = recorder.session
    local elapsed = session.elapsed
    fixture.pump(paused, 220, 5)
    fixture.radio.logicalSwitches[1] = true
    assert(
        fixture.pumpUntil(paused, function()
            return recorder:result() == nil
        end, 200, 5),
        "the paused bench re-arm clears the real debrief"
    )
    assert(session.elapsed == elapsed, "recording stayed paused throughout the bench re-arm")
    paused.editorUi.exitCommand = { action = "discard" }
    assert(
        fixture.pumpUntil(paused, function(host)
            return not host.editorUi and not host.editorRestore and not host.debrief
        end, 400, 5),
        "the editor closes without restoring the cleared debrief"
    )
    fixture.pump(paused, 40, 5)
    assert(not recorder:result() and not paused.debrief and not pill(paused), "the debrief and pill stay cleared")
    assert(#paused.errors == 0, table.concat(paused.errors, "\n"))
end
print("Debrief pill integration passed; worst callback: " .. worst .. " instructions")
