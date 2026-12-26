-- A full 8x8 dashboard of fully configured metric panels goes through its
-- whole life - load, first paint, edit, save, reload, reopen, and rapid
-- visibility changes - with every callback measured and every phase
-- required to finish.
local root = assert(...)
local fixture = assert(loadfile(root .. "/tests/support/widget_fixture.lua"))(root).new()
fixture.reset()
fixture.lvglMock.setAppMode(true)
fixture.lvglMock.setFullScreen(true)
fixture.radio.fields.ch3 = { id = 306, name = "ch3" }
fixture.radio.values[306] = 0

-- A full callback: 32 slots of 500 instructions plus the host's base cost.
local LIMIT = 17000
local SOURCES = { "Alt", "RxBt", "Curr" }

local function layout()
    local lines = { "version: 5", "grid:", "  columns: 8", "  rows: 8", "panels:" }
    for index = 1, 64 do
        lines[#lines + 1] = "  - id: m" .. index
        lines[#lines + 1] = "    type: metric"
        lines[#lines + 1] = "    col: " .. (index - 1) % 8
        lines[#lines + 1] = "    row: " .. (index - 1) // 8
        lines[#lines + 1] = "    colSpan: 1"
        lines[#lines + 1] = "    rowSpan: 1"
        lines[#lines + 1] = "    config:"
        lines[#lines + 1] = "      metrics:"
        for reading = 1, 3 do
            lines[#lines + 1] = "        - source: " .. SOURCES[reading]
            lines[#lines + 1] = "          label: R" .. reading
            lines[#lines + 1] = "          unit: m"
            lines[#lines + 1] = "          precision: 1"
            lines[#lines + 1] = "          rangeMin: 0"
            lines[#lines + 1] = "          rangeMax: 100"
            lines[#lines + 1] = "          warning: 80"
            lines[#lines + 1] = "          critical: 90"
        end
    end
    return table.concat(lines, "\n") .. "\n"
end

local file = assert(fixture.hostIo.open(fixture.path .. "layouts/dense-life.yaml", "w"))
file:write(layout())
file:close()
local definition = fixture.module("main.lua")
local phase, phases, over, worst, failures = "load", { "load" }, {}, {}, {}
local REPORT, TRACE = os.getenv("AEROGRID_LIFECYCLE_REPORT"), os.getenv("AEROGRID_LIFECYCLE_TRACE")

local function check(condition, message)
    if not condition then
        failures[#failures + 1] = message
    end
end
local context

--- Measure every widget callback, attributing it to the current phase.
local function measured(callback)
    return function(...)
        local count = 0
        fixture.lvglMock.setPropertyValidation(false)
        fixture.lvglMock.setCallCounting(false)
        fixture.lcdMock.setTextMeasurement(false)
        debug.sethook(function()
            count = count + 1
        end, "", 200)
        local first, second = callback(...)
        debug.sethook()
        local cost, host = count * 200, context or first
        local label = phase .. ":" .. tostring(host and host.stage or "-")
        worst[phase] = math.max(worst[phase] or 0, cost)
        if TRACE then
            print(label, cost)
        end
        if cost > LIMIT then
            over[#over + 1] = label .. "=" .. cost
        end
        return first, second
    end
end
for _, name in ipairs({ "create", "refresh", "background" }) do
    definition[name] = measured(definition[name])
end

local function enter(name)
    if name ~= phase then
        phase, phases[#phases + 1] = name, name
    end
end

--- Run callbacks 50 ms apart until `ready`, failing after `limit`.
local function run(name, ready, limit, callback)
    enter(name)
    for _ = 1, limit do
        if ready() then
            return
        end
        fixture.tick(5);
        (callback or definition.refresh)(context)
    end
    assert(ready(), name .. " never finished")
end

-- Load and first paint.
context = definition.create(
    { x = 0, y = 0, w = 480, h = 272 },
    { Layout = "dense-life", Theme = "modern-dark" },
    fixture.path
)
run("load", function()
    return not context.stage and not context.debriefDerivePending
end, 400)
assert(#context.errors == 0, table.concat(context.errors, "\n"))
local painted = 0
run("paint", function()
    painted = 0
    for _, entry in ipairs(context.panels) do
        painted = painted + (entry.painted and 1 or 0)
    end
    return painted == 64
end, 400)

--- Count the panel turns until the returned function is called, which
--- returns the fewest turns any panel had.
local function countRuns()
    local host = context.panelHost
    local dispatch, runs = host.dispatch, {}
    host.dispatch = function(entry, method, ...)
        if method == "refresh" or method == "background" then
            runs[entry] = (runs[entry] or 0) + 1
        end
        return dispatch(entry, method, ...)
    end
    return function()
        host.dispatch = dispatch
        local fewest = math.huge
        for _, entry in ipairs(context.panels) do
            fewest = math.min(fewest, runs[entry] or 0)
        end
        return fewest
    end
end

-- Live telemetry whose digit counts change, across several supporting-row checks.
local steady = 0
local stopCounting = countRuns()
fixture.radio.rssi = 80
run("steady", function()
    steady = steady + 1
    fixture.radio.values[106] = steady % 3 == 0 and 1234 or 7
    fixture.radio.values[100] = 3 + steady % 10 * 1.11
    fixture.radio.values[103] = steady % 2 == 0 and 12.5 or 101.5
    return steady > 120
end, 200)
local fewest = stopCounting()

-- Edit one panel, preview it and save, which reloads the dense dashboard.
context.aeroMenuHandlers.uiSetup()
run("open", function()
    local ui = context.editorUi
    return ui and not ui.buildStage and not ui.drawerBuild and not ui.previewPending
end, 400)
local state = context.editorUi
state.session.draft.panels[33].config.accent = "green"
state.session.dirty = true
state.previewPending = true
run("edit", function()
    return not state.previewPending and not state.previewRefresh
end, 400)
state.exitCommand = { action = "save" }
run("save", function()
    return not context.editorUi
        and not context.stage
        and not context.reloadState
        and not context.debriefDerivePending
        and not context.editorRestore
end, 1000)
assert(#context.errors == 0, table.concat(context.errors, "\n"))
assert(context.document.panels[33].config.accent == "green", "the save kept the edit")
run("repaint", function()
    for _, entry in ipairs(context.panels) do
        if not entry.painted then
            return false
        end
    end
    return true
end, 400)

-- Reopening after the reload puts the editor above the new dashboard page.
context.aeroMenuHandlers.uiSetup()
run("reopen", function()
    local ui = context.editorUi
    return ui and not ui.buildStage and not ui.drawerBuild and not ui.previewPending
end, 400)
local children, editorAt, pageAt = context.root.children, nil, nil
for index, child in ipairs(children) do
    if child == context.editorUi.screen then
        editorAt = index
    elseif child == context.page then
        pageAt = index
    end
end
check(editorAt and pageAt and editorAt > pageAt, "the editor is below the dashboard page")
context.editorUi.exitCommand = { action = "discard" }
run("leave", function()
    return not context.editorUi and not context.editorRestore
end, 400)

-- Rapid visibility changes still let every panel and the flight task run.
local stopCounting = countRuns()
local flightState = context.scheduler.state(context.flightTask)
local flightSpent = flightState.spent
enter("switch")
for _ = 1, 100 do
    fixture.tick(5)
    definition.background(context)
    fixture.tick(5)
    definition.refresh(context)
end
local ran = stopCounting()
flightSpent = flightState.spent - flightSpent
assert(#context.errors == 0, table.concat(context.errors, "\n"))

-- A debrief derivation that raises leaves this document without a debrief and
-- the dashboard running; the next document derives one again.
local debrief = assert(context.layoutValidator.debrief())
local stepDerive = debrief.stepDerive
debrief.stepDerive = function()
    error("injected")
end
context.document.debrief = nil
context.configureDebrief(context)
run("fault", function()
    return not context.debriefDerivePending
end, 100)
debrief.stepDerive = stepDerive
check(not context.runtimeFailed and #context.errors == 1, "a failed derivation stopped the dashboard")
stopCounting = countRuns()
for _ = 1, 20 do
    fixture.tick(5)
    definition.refresh(context)
end
check(stopCounting() > 0, "panels stopped after a failed derivation")
local document = {}
for key, value in pairs(context.document) do
    document[key] = value
end
context.document, context.errors = document, {}
context.configureDebrief(context)
run("derive", function()
    return not context.debriefDerivePending
end, 100)
check(document.debrief ~= nil and #context.errors == 0, "the next document derives a debrief")

local flightConfig = fixture.module("lib/flight_config.lua")
fixture.modelSettings({
    armed = "L01",
    flightCount = 0,
    flight = flightConfig.resolve({ minFlightDuration = 1, disarmDuration = 1, countSource = "gv9" }),
})
local owner = context.flightBroker
local settings, info = owner.store:load(owner.filename)
assert(settings, info)
owner:setDocument(settings, info.token)
run("flight configure", function()
    return not context.stage
        and not context.reloadState
        and not context.modelArmingReload
        and not context.debriefDerivePending
        and owner.state.status == "ready"
        and not owner.readyAfterDisarm
end, 500)
local recorder = assert(context.serviceRuntime.byId.debrief)
fixture.radio.logicalSwitches[1] = true
run("flight start", function()
    return context.flightBroker.state.active
end, 200)
local samples = 0
run("flight recording", function()
    samples = samples + 1
    fixture.radio.values[106] = samples % 80
    return samples > 80
end, 100)
fixture.radio.logicalSwitches[1], fixture.radio.rssi = false, 0
run("capture before save", function()
    return recorder.saving ~= nil
end, 500)
local save = recorder.saving.job
local sawSaving = false
local finishedPaint = countRuns()
run("debrief save", function()
    assert(not recorder:result() or save.done, "the debrief was published before the save settled")
    if not save.done and context.debriefPill and context.debriefPill.progress then
        sawSaving = true
    end
    return recorder:result() ~= nil and context.debriefPill and context.debriefPill.progress == nil
end, 1500)
local result = assert(recorder:result())
assert(save.done and not result.saveError, result.saveError)
assert(sawSaving, "the pill shows progress while the debrief saves")
assert(fstat(save.filename) and not fstat(save.filename .. ".tmp"), "the completed archive alone is on the card")
assert(finishedPaint() > 0, "all dense panels refresh while the save and pill complete")

local summary = {}
for _, name in ipairs(phases) do
    summary[#summary + 1] = name .. "=" .. tostring(worst[name])
end
if REPORT then
    print(
        "lifecycle worst: "
            .. table.concat(summary, " ")
            .. " fewest turns: steady "
            .. fewest
            .. ", switch "
            .. ran
            .. "; flight slots "
            .. flightSpent
    )
end
check(#over == 0, "callbacks over " .. LIMIT .. ": " .. table.concat(over, ", ", 1, math.min(#over, 12)))
check(fewest >= 6, "live telemetry left a panel with " .. fewest .. " turns in six seconds")
check(ran >= 5, "rapid visibility changes left a panel with " .. ran .. " turns")
-- Flight runs every 20 ticks, 50 times in these 1000.
check(flightSpent >= 48, "rapid visibility changes gave flight " .. flightSpent .. " slots in 1000 ticks")
assert(#failures == 0, table.concat(failures, "\n") .. "\n" .. table.concat(summary, " "))
