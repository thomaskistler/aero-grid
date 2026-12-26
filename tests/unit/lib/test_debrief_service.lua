-- SPDX-License-Identifier: GPL-2.0-only

local root = assert(...)
local base = root .. "/src/WIDGETS/AeroGrid/lib/"
local support = assert(loadfile(base .. "services.lua"))()
local historyModule = assert(loadfile(base .. "history_service.lua"))()
local armedModule = assert(loadfile(base .. "armed_service.lua"))()
local controlModule = assert(loadfile(base .. "control_service.lua"))()
local telemetryModule = assert(loadfile(base .. "telemetry_service.lua"))()
local debriefModule = assert(loadfile(base .. "debrief_service.lua"))()
local equal = assert(loadfile(root .. "/tests/support/assertions.lua"))().assertEqual

local state = { epoch = 1, armKey = "L01", active = false, status = "ready", countAvailable = true, displayCount = 42 }
local events, sequence, values = {}, 0, {}
-- Radio wall clock in ticks from 2025-01-01, or a fixed 00:00:05.
local wall
local modelName = "Edge 540"
local env = support.environment({
    getSwitchIndex = function(name)
        return name == "L01" and 1 or 2
    end,
    getSwitchValue = function(id)
        return values[id]
    end,
    getDateTime = function()
        local seconds = wall and wall // 100 or 5
        return { year = 2025, mon = 1, day = 1, hour = seconds // 3600, min = seconds % 3600 // 60, sec = seconds % 60 }
    end,
    model = {
        getInfo = function()
            return { name = modelName }
        end,
    },
})
local flight = {}
function flight:state()
    return support.snapshot(state)
end
function flight:boundaries(after, epoch)
    local records = {}
    for _, event in ipairs(events) do
        if event.sequence > after then
            records[#records + 1] = event
        end
    end
    local oldest = events[1] and events[1].sequence or sequence + 1
    return records, oldest, epoch ~= nil and epoch ~= state.epoch or after < oldest - 1
end
local flightId = 0
local function event(kind, at, observedAt)
    if kind == "start" then
        flightId = flightId + 1
        state.startedAt = at
    end
    sequence = sequence + 1
    observedAt = observedAt or at
    local header = kind == "end"
            and support.snapshot({
                identity = support.snapshot({ epoch = state.epoch, sequence = sequence }),
                flight = state.countAvailable and state.displayCount or nil,
                model = env.getInfo().name,
                date = support.snapshot(env.getDateTime()),
                startedAt = state.startedAt,
                observedAt = observedAt,
            })
        or nil
    events[#events + 1] = {
        epoch = state.epoch,
        sequence = sequence,
        kind = kind,
        at = at,
        observedAt = observedAt,
        flightId = flightId,
        armKey = "L01",
        header = header,
    }
    state.active = kind == "start"
    state.flightId = flightId
end

local subscribed, thresholds = {}, {}
local telemetry = { level = telemetryModule.level }
function telemetry:subscribe(source)
    subscribed[source] = true
end
function telemetry:observe() end
function telemetry:thresholdMap()
    return thresholds
end

local runtime, control, history
local function boot()
    runtime = support.runtime(env)
    runtime.modelArmed = "L01"
    runtime.chartColumns = assert(loadfile(base .. "chart_columns.lua"))()
    runtime.byId.flight = flight
    runtime.byId.telemetry = telemetry
    control = controlModule.new(env, support, runtime)
    runtime.byId.control = control
    runtime.byId.armed = armedModule.new(env, support, runtime)
    history = historyModule.new(env, support, runtime)
    runtime.byId.history = history
    local debrief = debriefModule.new(env, support, runtime)
    runtime.byId.debrief = debrief
    return debrief
end

--- One telemetry poll; `curves` maps source to a function of time
--- returning its reading, or nil for a missing reading.
local function poll(now, armed, curves)
    values[1] = armed
    control:update(now)
    history:advance(now)
    for name, curve in pairs(curves or {}) do
        local value = curve(now)
        history:sample({
            name = name,
            value = value,
            kind = "number",
            fresh = value ~= nil,
            updatedAt = now,
            precision = 2,
            unitText = name == "V" and "V" or "",
        }, now)
    end
    history:update(now)
end

local worst = 0
--- Run the recorder until it is idle; returns the number of busy callbacks.
local function drain(debrief, now, slots)
    slots = slots or 1
    local calls = 0
    while true do
        local count = 0
        debug.sethook(function()
            count = count + 1
        end, "", 1)
        local used, busy = debrief:update(now, slots)
        debug.sethook()
        assert(used >= 1 and used <= slots, "used slots must stay within the grant")
        worst = math.max(worst, count / slots)
        if not busy then
            return calls
        end
        calls = calls + 1
        assert(calls < 10000, "capture must finish")
    end
end

local function tile(series, colSpan)
    return { colSpan = colSpan or 2, rowSpan = 1, series = series }
end

--- Arm at `from`, start the flight at `from + lead`, sample until `to`, disarm,
--- keep sampling for `grace` ticks, then confirm the end.
local function fly(from, to, curves, lead, grace)
    lead, grace = lead or 0, grace or 0
    poll(from - 100, false, {})
    for now = from, to, 10 do
        if now == from + lead + 20 then
            event("start", from + lead)
        end
        poll(now, true, curves)
    end
    for now = to + 10, to + 10 + grace, 10 do
        poll(now, false, curves)
    end
    event("end", to + 10, to + 10 + grace)
    for now = to + 20 + grace, to + 100 + grace, 10 do
        poll(now, false, {})
    end
end

--- A debrief's marker keys for the plot width of `store`.
local function markerKeys(result, store)
    return result.marks[store.width]
end

local function near(actual, expected, message)
    assert(math.abs(actual - expected) < 1e-3, message .. ": " .. tostring(actual) .. " ~= " .. tostring(expected))
end

local function ramp(t)
    return (t - 1000) / 100
end

-- A completed flight records statistics over the flight slice, one sample
-- per pixel column.
local debrief = boot()
debrief:configure({
    tiles = {
        tile({
            { source = "V", statistic = "max" },
            { source = "A", statistic = "avg" },
        }),
        tile({
            { source = "V", statistic = "min" },
            { source = "A", statistic = "delta" },
        }),
    },
}, { 40, 20 })
equal(debrief.count, 4, "every series counts toward the task")
assert(subscribed.V and subscribed.A, "series must be subscribed before the flight")
poll(0, false, {})
drain(debrief, 0)
equal(debrief:result(), nil, "no flight means no debrief")
local steps = function(t)
    return 10 + (t - 1000) // 100
end
fly(1000, 2000, { V = steps, A = ramp })
local start, finish = history:flight(debrief.session, 1)
local result = assert(debrief:result() == nil and drain(debrief, 3000) > 0 and debrief:result())
equal(result.duration, finish - start)
local first, second = result.tiles[1].series, result.tiles[2].series
equal(first[1].value, 20, "max")
near(first[2].value, (finish - start - 10) / 200, "time-weighted average of a ramp, each reading held")
equal(second[1].value, 10, "min")
near(second[2].value, (finish - start) / 100, "delta is end minus start")
equal(first[1].config.source, "V")
equal(first[1].unit, "V", "capture the history source's unit alongside its statistic")
equal(first[1].precision, 2, "min and max keep the sensor precision")
equal(first[2].precision, nil, "an average falls between readings")
equal(first[2].unit, "", "unknown units stay empty")
history:sample(
    { name = "V", value = 30, kind = "number", fresh = true, updatedAt = 4000, precision = 2, unitText = "mV" },
    4000
)
equal(first[1].unit, "V", "later telemetry metadata cannot restyle a recorded debrief")
equal(result.tiles[2].config, debrief.tiles[2])
local columns = first[2].columns
equal(columns.width, 40)
for slot = 1, 40 do
    equal(columns.kinds[slot], "data", "readings in every column fill it")
    -- Each reading holds until the next, 10 ticks later.
    local at = ((slot - 1) * (finish - start + 1) + 39) // 40
    assert(math.abs(columns.low[slot] - at / 100) <= 0.1, "column " .. slot)
end
equal(first[1].level, "normal", "no thresholds means normal")
equal(next(first[1].levels), nil)
equal(first[1].thresholds, nil)
-- Header metadata comes from completion; the flight began more than 5 s
-- before the clock read 2025-01-01 00:00:05.
equal(result.flight, 42)
equal(result.model, "Edge 540")
equal(result.started.year, 2024)
equal(result.started.mon, 12)
equal(result.started.day, 31)
equal(result.identity.epoch, state.epoch)
equal(result.identity.sequence, 2)

-- Start dates step back across midnight, month and leap-year boundaries.
local function date(now, age, year, mon, day, hour, min, sec)
    local value = debriefModule.dateBefore(now, age)
    local text = string.format("%d-%d-%d %d:%d:%d", value.year, value.mon, value.day, value.hour, value.min, value.sec)
    equal(text, string.format("%d-%d-%d %d:%d:%d", year, mon, day, hour, min, sec))
end
date({ year = 2025, mon = 11, day = 17, hour = 14, min = 30, sec = 0 }, 360, 2025, 11, 17, 14, 24, 0)
date({ year = 2025, mon = 3, day = 1, hour = 0, min = 2, sec = 0 }, 180, 2025, 2, 28, 23, 59, 0)
date({ year = 2024, mon = 3, day = 1, hour = 0, min = 0, sec = 30 }, 60, 2024, 2, 29, 23, 59, 30)
date({ year = 2025, mon = 1, day = 1, hour = 0, min = 0, sec = 0 }, 1, 2024, 12, 31, 23, 59, 59)
equal(debriefModule.dateBefore(nil, 10), nil, "no clock means no date")
equal(debriefModule.dateBefore({ year = 2000, mon = 1, day = 1, hour = 0, min = 5, sec = 0 }, 60), nil, "unset clock")

-- A flight starting after arming and confirmed after a grace period is
-- clipped to its own bounds; a missing reading breaks the line; threshold
-- levels are judged on the recorded values.
debrief:configure({
    tiles = {
        tile({
            { source = "V", statistic = "max" },
            { source = "A", statistic = "min" },
        }),
        tile({ { source = "A", statistic = "avg" } }),
    },
}, { 40, 20 })
thresholds.V = { sensor = "V", warning = 15, critical = 18, falling = false }
local function climb(t)
    return (t - 3000) / 50
end
local function gappy(t)
    if t >= 3500 and t < 3600 then
        return nil
    end
    return (t - 3000) / 100
end
local previous = result
local function during()
    equal(drain(debrief, 3900), 0, "an in-progress flight is not captured")
    equal(debrief:result(), nil, "arming with no flight in progress clears the debrief")
end
poll(2900, false, {})
for now = 3000, 4000, 10 do
    if now == 3220 then
        event("start", 3200)
    end
    if now == 3900 then
        during()
    end
    poll(now, true, { V = climb, A = gappy })
end
for now = 4010, 4060, 10 do
    poll(now, false, { V = climb, A = gappy })
end
event("end", 4010)
for now = 4070, 4150, 10 do
    poll(now, false, {})
end
start, finish = history:flight(debrief.session, 2)
equal(finish - start, 810, "the flight runs from its start to the final disarm")
drain(debrief, 4200)
result = debrief:result()
assert(result ~= previous, "a new flight replaces the debrief")
equal(result.duration, 810)
first = result.tiles[1].series
near(first[1].value, 20.2, "max ignores samples after the flight")
near(first[2].value, 2, "min starts at the value held at the flight start")
near(first[2].columns.low[1], 2, "the first column starts at the flight start")
equal(first[1].level, "critical", "the worst level is kept")
equal(first[1].thresholds.warning, 15, "series carry their threshold spec")
equal(first[1].thresholds.critical, 18)
equal(first[1].thresholds.falling, false)
equal(first[2].level, "normal", "a source without thresholds stays normal")
local levels = first[1].levels
equal(levels[1], nil)
equal(levels[40], 2)
local warned = 0
for slot = 1, 40 do
    local value = first[1].columns.high[slot]
    local expected = value >= 18 and 2 or value >= 15 and 1 or nil
    equal(levels[slot], expected, "column " .. slot .. " level")
    warned = warned + (levels[slot] == 1 and 1 or 0)
end
assert(warned > 0, "warning columns are shaded")
local gap = result.tiles[2].series[1]
equal(gap.columns.breakLast, 1, "a missing reading breaks the line")
local empty = 0
for slot = 1, 20 do
    empty = empty + (gap.columns.kinds[slot] == nil and 1 or 0)
end
assert(empty > 0, "nothing is drawn across the gap")
-- Average over the recorded time only: the ramp from 2 to 10.1 with
-- 3500..3600 missing (the line resumes at 3600, value 6).
local area = (2 + 4.9) / 2 * 290 + (6 + 10.1) / 2 * 410
-- Each reading holds for 10 ticks, 5 behind the line on average.
near(gap.value, area / 700 - 0.05, "the average skips the gap")

-- Arming on the bench, with no flight in progress, clears the debrief.
poll(4210, true, {})
poll(4220, false, {})
drain(debrief, 4230)
equal(debrief:result(), nil, "arming clears the debrief")

-- Session reset clears the debrief; the next flight is recorded afresh.
debrief:resetSession()
for index = 1, 8 do
    history:resetSession(4300, index)
end
equal(debrief:result(), nil, "reset clears the debrief")
equal(drain(debrief, 4300), 0)
fly(5000, 5500, { V = climb, A = gappy })
drain(debrief, 5700)
equal(debrief:result().duration, 510, "the first flight after a reset is recorded")

-- A Save during a capture restarts it with the saved debrief.
fly(6000, 6500, { V = climb, A = gappy })
local used, busy = debrief:update(6700, 1)
assert(busy and debrief.job, "the capture is under way")
local frozenHeader = debrief.job.header
state.displayCount, modelName, wall = 99, "Renamed", 60000
equal(debrief:result(), nil, "the old debrief is released when a capture starts")
local saved = { tiles = { tile({ { source = "V", statistic = "avg" } }) } }
debrief:configure(saved, { 30 })
equal(debrief.job, nil)
drain(debrief, 6700)
result = assert(debrief:result(), "the interrupted flight is captured again")
equal(result.tiles[1].config, saved.tiles[1])
equal(result.tiles[1].series[1].columns.width, 30)
equal(#result.tiles, 1)
equal(result.flight, frozenHeader.flight, "a restarted capture keeps the completed flight's number")
equal(result.model, frozenHeader.model, "a restarted capture keeps the completed flight's model")
equal(result.identity, frozenHeader.identity)
equal(result.started.min, frozenHeader.started.min, "a clock change cannot alter a restarted capture")
state.displayCount, modelName, wall = 42, "Edge 540", nil

-- Saving after a flight does not capture it again.
debrief:configure(saved, { 30 })
equal(drain(debrief, 6800), 0)
equal(debrief:result(), result)

-- A Save between a flight's end and its capture still captures the flight.
fly(7000, 7500, { V = climb, A = gappy })
debrief:configure(saved, { 30 })
drain(debrief, 7700)
assert(debrief:result() ~= result, "a Save must not skip a finished flight")
equal(debrief:result().duration, 510)

-- A session reset during a capture drops it; flights the history has not reset
-- yet are not captured, and the next flight is.
fly(8000, 8500, { V = climb, A = gappy })
used, busy = debrief:update(8700, 1)
assert(busy and debrief.job, "the capture is under way")
debrief:resetSession()
equal(debrief.job, nil)
equal(debrief:result(), nil)
equal(drain(debrief, 8700), 0, "flights before the reset are not captured")
for index = 1, 8 do
    history:resetSession(8800, index)
end
equal(drain(debrief, 8800), 0)
equal(debrief:result(), nil)
fly(9000, 9500, { V = climb, A = gappy })
drain(debrief, 9700)
equal(debrief:result().duration, 510, "the first flight after a reset is captured")

-- Re-arming while a flight is ending continues it, and it is still captured.
poll(9800, false, {})
for now = 9900, 10600, 10 do
    if now == 9920 then
        event("start", 9900)
    end
    poll(now, now < 10200 or now >= 10300, { V = climb })
    if now == 10400 then
        equal(drain(debrief, now), 0, "an in-progress flight is not captured")
    end
end
for now = 10610, 10700, 10 do
    poll(now, false, { V = climb })
end
event("end", 10610)
for now = 10710, 10800, 10 do
    poll(now, false, {})
end
drain(debrief, 10900)
equal(assert(debrief:result(), "a re-armed flight is captured").duration, 710)

-- An empty flight slice after a long history is searched within budget.
debrief:configure({
    tiles = {
        tile({
            { source = "Z", statistic = "min" },
            { source = "Z", statistic = "max" },
            { source = "Z", statistic = "avg" },
            { source = "Z", statistic = "delta" },
        }),
    },
}, { 40 })
local function zigzag(t)
    return t // 10 % 2
end
poll(9900, false, {})
for now = 10000, 71000, 10 do
    poll(now, true, { Z = zigzag })
end
fly(71100, 71600, {})
drain(debrief, 71800)
equal(#debrief:result().tiles, 0, "series without samples and their tile are hidden")
debrief:configure(saved, { 30 })

-- A series that reports nothing but zero is hidden, and so is a tile left
-- without series.
local zeroTile = tile({ { source = "Q", statistic = "max" } })
debrief:configure({
    tiles = { tile({ { source = "V", statistic = "avg" }, { source = "Q", statistic = "min" } }), zeroTile },
}, { 30, 30 })
local function zero()
    return 0
end
fly(72000, 72500, { V = climb, Q = zero })
drain(debrief, 72700)
local shown = debrief:result().tiles
equal(#shown, 1, "a tile without reported series is hidden")
equal(#shown[1].series, 1)
equal(shown[1].series[1].config.source, "V")

-- A zero that reaches a threshold is a reading, not a missing sensor.
thresholds.Q = { sensor = "Q", warning = 8, critical = 4, falling = true }
debrief:configure({ tiles = { zeroTile } }, { 30 })
fly(72800, 73300, { Q = zero })
drain(debrief, 73500)
shown = debrief:result().tiles
equal(#shown, 1, "a critical zero is shown")
equal(shown[1].series[1].level, "critical")
equal(shown[1].series[1].value, 0)
thresholds.Q = nil
debrief:configure(saved, { 30 })

-- A rebind replaces the history; the old one is ignored until reconfigured.
local old = history
history = historyModule.new(env, support, runtime)
runtime.byId.history = history
used, busy = debrief:update(6900, 4)
equal(used, 1)
equal(busy, nil)
debrief:configure(saved, { 30 })
equal(debrief.history, history)
assert(debrief.history ~= old)
equal(debrief.session, history:session())

-- No tiles: nothing to subscribe, no task.
debrief:configure(nil, {})
equal(debrief.count, 0)
debrief:configure({ tiles = {} }, {})
equal(debrief.count, 0)
equal(debrief:update(7000, 4), 1)

-- Disabling drops debrief-only recordings and results, but not shared charts.
do
    local shared = history:subscribe("shared")
    local section = { tiles = { tile({ { source = "shared" }, { source = "only-debrief" } }) } }
    debrief:configure(section, { 30 })
    assert(history:subscribe("shared") == shared)
    local only = debrief.feeds[1][2]
    debrief.latest, debrief.job = {}, {}
    debrief:configure(nil, {})
    assert(not debrief:result() and not debrief.job and debrief.count == 0)
    assert(history.views[shared] and not history.views[only])
    assert(history:subscribe("shared") == shared, "disabling keeps shared chart history")
    debrief:configure(section, { 30 })
    assert(debrief.feeds[1][1] == shared and debrief.feeds[1][2] ~= only)
    -- A chart may subscribe after the debrief has already created its feed.
    local later = history:subscribe("only-debrief")
    debrief:configure(nil, {})
    assert(history.views[later] and history:subscribe("only-debrief") == later)
    debrief:configure({ tiles = { tile({ { source = "preview" } }) } }, { 30 })
    local preview = history:preview():subscribe("preview")
    history:retain(preview)
    debrief:configure(nil, {})
    assert(history.views[preview], "adopted chart preview retains its recording")
end

--- Capture one flight from a fake history of `knots` ({ at, value, broken }).
--- `pauses` lists recording break times and `arms` { at, armed } boundaries.
local function fake(knots, from, to, series, width, pauses, arms)
    local feed = { first = 1, last = #knots, count = #knots }
    local source = {}
    pauses, arms = pauses or {}, arms or {}
    function source:session()
        return { flightLast = 1, resumeFirst = 1, resumeLast = #pauses, armFirst = 1, armLast = #arms }
    end
    function source:recordingBreak(_, index)
        return pauses[index]
    end
    function source:armBoundary(_, index)
        local arm = arms[index]
        if arm then
            return arm[1], arm[2]
        end
    end
    function source:subscribe()
        return feed
    end
    function source:flight()
        return from, to
    end
    function source:point(_, index)
        local knot = knots[index]
        if knot then
            return knot[1], knot[2], knot[3] == true
        end
    end
    local recorder = debriefModule.new(env, support, runtime)
    runtime.byId.history = source
    -- A list of widths makes one tile per width.
    local widths = type(width) == "table" and width or { width or 40 }
    local tiles = {}
    for index = 1, #widths do
        tiles[index] = tile(series)
    end
    recorder:configure({ tiles = tiles }, widths)
    recorder.handled = 0
    drain(recorder, 0)
    runtime.byId.history = history
    return recorder:result().tiles[1].series, recorder:result()
end
local all = {
    { source = "X", statistic = "min" },
    { source = "X", statistic = "max" },
    { source = "X", statistic = "avg" },
    { source = "X", statistic = "delta" },
}

-- Flight time is scaled so column arithmetic stays within int32.
do
    local series = fake({ { 0, 0 }, { 400000000, 100 } }, 0, 400000000, { { source = "X", statistic = "avg" } }, 400)[1]
    local store = series.columns
    assert(store.window * store.width < 0x7fffffff, "column times must fit int32")
    equal(store.kinds[1], "data", "the first value is drawn")
    equal(store.kinds[2], "hold", "the value holds across the rest")
    near(series.value, 0, "the value holds until the next change")
end

-- Whole-number readings stay whole: the minimum is a value that was read and
-- every column holds one, never a slope between two.
do
    local steps = fake({ { 0, 11 }, { 100, 10 }, { 300, 12 }, { 400, 12 } }, 0, 400, all, 40)
    equal(steps[1].value, 10, "min is a reading")
    equal(steps[2].value, 12, "max is a reading")
    near(steps[3].value, (11 * 100 + 10 * 200 + 12 * 100) / 400, "avg weights each value by how long it held")
    local store = steps[1].columns
    for slot = 1, 40 do
        if store.kinds[slot] then
            assert(store.low[slot] == math.floor(store.low[slot]), "column " .. slot .. " is whole")
        end
    end
end

-- A critical value holds, so it shades every column until the next entry.
do
    thresholds.X = { sensor = "X", warning = 15, critical = 18, falling = false }
    local held = fake({ { 0, 20 }, { 1000, 20 } }, 0, 1000, { { source = "X", statistic = "max" } }, 20)[1]
    for slot = 1, 20 do
        equal(held.levels[slot], 2, "critical shading at column " .. slot)
    end
    thresholds.X = nil
end

-- Readings that stop before the flight ends are not extended to its end.
do
    local dropped = fake({ { 0, 10 }, { 400, 10 } }, 0, 1000, { { source = "X", statistic = "avg" } }, 20)[1]
    near(dropped.value, 10, "avg of a held value")
    local drawn = 0
    for slot = 1, 20 do
        drawn = drawn + (dropped.columns.kinds[slot] and 1 or 0)
    end
    assert(drawn < 20, "nothing is drawn after the signal was last seen")
end

-- Markers are placed in each plot's own columns, pause gaps included, before
-- duplicates are dropped: two disarms either side of a pause stay apart. A
-- boundary late in the flight stays on the last column.
do
    local knots = { { 0, 1 }, { 505, 2, true }, { 1000, 3 } }
    local arms = { { 501, false }, { 510, false }, { 999, true } }
    local series, result = fake(knots, 0, 1000, { { source = "X", statistic = "max" } }, 80, { 505 }, arms)
    local store = series[1].columns
    local keys = markerKeys(result, store)
    equal(#keys, 3, "every boundary is marked")
    equal(keys[1], -(math.floor(store:pixel(501, true) + 0.5) + 1), "a disarm before the pause")
    equal(keys[2], -(math.floor(store:pixel(510, true) + 0.5) + 1), "a disarm after the pause")
    assert(keys[1] - keys[2] > store.breakWidth, "the pause gap separates them")
    equal(keys[3], 80, "the arming at the flight's end stays on the plot")
end

-- Markers are de-duplicated per plot width: two armings sharing a column of
-- a wide tile still get one each on a narrow tile.
do
    local knots = { { 0, 1 }, { 60000, 2 } }
    local arms = { { 120, true }, { 140, true } }
    local _, result = fake(knots, 0, 60000, { { source = "X", statistic = "max" } }, { 450, 220 }, {}, arms)
    equal(table.concat(result.marks[450], " "), "2", "one column on the wide tile")
    equal(table.concat(result.marks[220], " "), "1 2", "two columns on the narrow tile")
end

-- A flight with a single sample.
local single, unknown = fake({ { 50, 7 } }, 0, 100, all)
equal(single[1].value, 7, "min of one sample")
equal(single[2].value, 7, "max of one sample")
near(single[3].value, 7, "avg of one sample")
near(single[4].value, 0, "delta of one sample")
equal(unknown.flight, nil, "without a confirmed snapshot the flight number stays unknown")
equal(unknown.model, nil)
equal(unknown.started, nil, "missing metadata must not fall back to the current clock")
equal(unknown.identity, nil, "a missing broker end cannot supply a confirmed identity")

-- Integer readings at int32 scale: clipping and averaging must not overflow.
local clipped = fake({ { 0, 0 }, { 60000, 100000 } }, 30000, 60000, all)
near(clipped[1].value, 0, "min is the value held at the flight start")
near(clipped[2].value, 100000, "max")
near(clipped[3].value, 0, "avg")
near(clipped[4].value, 100000, "delta")
local wide = fake({ { 0, 2000000000 }, { 1000, 2000000000 }, { 2000, -2000000000 } }, 0, 2000, all)
near(wide[1].value, -2e9, "min")
near(wide[2].value, 2e9, "max")
near(wide[3].value, 2e9, "avg")
near(wide[4].value, -4e9, "delta")

-- The start date counts back by the time since the flight started, not by
-- recorded time: recording pauses while disarmed mid-flight, and the capture
-- may run long after the flight ended.
do
    local recorder = boot()
    recorder:configure({ tiles = { tile({ { source = "V", statistic = "max" } }) } }, { 20 })
    for now = 99000, 100000, 10 do
        poll(now, false, {})
    end
    local level = {
        V = function()
            return 4
        end,
    }
    for now = 200000, 203000, 10 do
        if now == 200020 then
            event("start", 200000)
        end
        poll(now, true, level)
    end
    for now = 203010, 230000, 10 do
        poll(now, false, level)
    end
    for now = 230010, 233000, 10 do
        poll(now, true, level)
    end
    wall = 39010
    event("end", 233010, 233110)
    local ended = events[#events]
    for now = 233020, 293000, 100 do
        poll(now, false, {})
    end
    state.displayCount, modelName, wall = 314, "Later model name", 900000
    event("start", 293000)
    drain(recorder, 293000)
    local result = assert(recorder:result(), "the delayed flight is captured")
    local started = result.started
    equal(
        string.format("%02d:%02d", started.hour, started.min),
        "00:00",
        "start is 00:00:59; using disarm time instead of completion would give 00:01:00"
    )
    equal(result.flight, 42, "a later flight's display count must not label the earlier one")
    equal(result.model, "Edge 540")
    equal(result.identity.epoch, ended.epoch)
    equal(result.identity.sequence, ended.sequence)
    event("end", 293100)
    state.displayCount, modelName, wall = 42, "Edge 540", nil
end

--- Fly from `origin + 1000` to `origin + finish` with the editor open while
--- `editing(t)` and disarmed while `disarmed(t)`, `t` counting from `origin`,
--- recording one debrief series of `curve` on a `width` pixel plot and,
--- beside it, a Chart panel column consumer with the same window and gap fed
--- the same samples. Returns the debrief result and both column stores.
local function compare(origin, finish, width, editing, curve, disarmed)
    local recorder = boot()
    recorder:configure({ tiles = { tile({ { source = "V", statistic = "max" } }) } }, { width })
    local feed = recorder.feeds[1][1]
    local seen = {}
    local observer = {
        sample = function(_, at, value, broken, resumed)
            seen[#seen + 1] = { at, value, broken, resumed }
        end,
        reset = function() end,
    }
    history:observeSamples(feed, observer)
    poll(origin + 900, false, {})
    for now = origin + 1000, origin + finish, 10 do
        if now == origin + 1020 then
            event("start", origin + 1000)
        end
        runtime.host = editing(now - origin) and { editorUi = true } or nil
        poll(now, not (disarmed and disarmed(now - origin)), { V = curve })
    end
    runtime.host = nil
    poll(origin + finish + 10, false, { V = curve })
    event("end", origin + finish + 10)
    for now = origin + finish + 20, origin + finish + 100, 10 do
        poll(now, false, {})
    end
    drain(recorder, origin + finish + 200)
    history:unobserveSamples(feed, observer)
    local result = assert(recorder:result(), "the paused flight is captured")
    local store = result.tiles[1].series[1].columns
    local chart = runtime.chartColumns.attach(history, feed, width, {
        window = store.window,
        breakWidth = store.breakWidth,
        recording = { history = history, session = history:session() },
    })
    for _, entry in ipairs(seen) do
        chart:sample(entry[1], entry[2], entry[3], entry[4])
    end
    while chart:append() > 0 do
    end
    local map = chart.map
    chart:destroy()
    return result, store, map
end

--- Drawn columns and connectors must match; with `exact`, every column kind.
local function same(store, map, exact)
    local function drawn(kind)
        return (exact or kind == "data" or kind == "hold") and kind or nil
    end
    for slot = 1, store.width do
        local kind = drawn(store.kinds[slot])
        equal(kind, drawn(map.kinds[slot]), "column " .. slot .. " kind")
        if kind then
            equal(store.low[slot], map.low[slot], "column " .. slot .. " low")
            equal(store.high[slot], map.high[slot], "column " .. slot .. " high")
            equal(store.froms[slot], map.froms[slot], "column " .. slot .. " incoming value")
        end
    end
    equal(#store.seams, #map.seams, "connectors")
    for index, seam in ipairs(store.seams) do
        equal(table.concat(seam, ","), table.concat(map.seams[index], ","), "connector " .. index)
    end
    equal(store.breakLast, map.breakLast, "dropout markers")
end

-- A new value every poll, so each poll is a history entry.
local function wave(t)
    return 10 + t % 700 / 10
end

-- Debrief columns match the Chart panel's for the same history: a pause in
-- the flight leaves a gap with a connector across it, and no marker shows at
-- the flight's start or end. Flight events of earlier tests lie before these
-- histories attached, so each flight starts later.
do
    local result, store, map = compare(400000, 3000, 60, function(t)
        return t >= 1800 and t < 2300
    end, wave)
    equal(result.duration, 1510, "the pause takes no flight time")
    equal(#result.marks[60], 0, "the flight's own arming and final disarm are not marked")
    equal(store.breakWidth, 24, "a short flight has the Chart panel's widest gap")
    same(store, map, true)
    local paused = 0
    for slot = 1, 60 do
        paused = paused + (store.kinds[slot] == "pause" and store.widths[slot] or 0)
    end
    assert(paused >= store.breakWidth - 1, "the pause leaves a gap")
    equal(#store.seams, 1, "a connector joins the values either side of the pause")
    equal(store.kinds[60], "data", "the flight fills the plot")
end

-- Missing telemetry next to a pause draws no connector, as on the Chart
-- panel, and the pause still leaves its gap.
do
    local result, store, map = compare(450000, 3000, 60, function(t)
        return t >= 1800 and t < 2300
    end, function(t)
        local flight = t % 10000
        if flight >= 1770 and flight < 1800 or flight >= 2300 and flight < 2330 then
            return nil
        end
        return wave(t)
    end)
    equal(result.duration, 1510)
    same(store, map)
    equal(#store.seams, 0, "no connector across missing telemetry")
    -- Recording resumes 800 ticks into the flight; the line 30 ticks later.
    local resumedAt = store:bucketOf(830, 1) + 1
    equal(store.kinds[resumedAt], "data", "the line resumes after the gap")
    assert(resumedAt - store:bucketOf(790, 0) - 1 > store.breakWidth, "the pause still leaves its gap")
end

-- Many pauses: gaps narrow as the Chart panel's automatic window steps up
-- until the flight and its gaps fit, and connectors stay within its bound.
do
    local result, store, map = compare(470000, 4000, 100, function(t)
        return t % 250 >= 200 and t % 250 < 230
    end, wave)
    equal(store.breakWidth, 6, "eleven pauses fit a four-minute window's 6 px gaps")
    same(store, map, true)
    equal(#store.seams, 100 // 48, "connectors stay within the Chart panel's bound")
    equal(store.overflowed, nil, "the flight and its gaps fit the plot")
    equal(store.kinds[100], "data", "the flight fills the plot")
end

--- Fly from `origin + 1000` with the arm state `armed(t)` and the editor
--- open while `editing(t)`, starting the flight at `origin + 1000` and ending
--- it at `origin + finish`; returns the captured debrief at 80 px.
local function cycles(origin, finish, armed, editing)
    local recorder = boot()
    recorder:configure({ tiles = { tile({ { source = "V", statistic = "max" } }) } }, { 80 })
    poll(origin + 500, false, {})
    for now = origin + 600, origin + finish + 400, 10 do
        local t = now - origin
        if t == 1020 then
            event("start", origin + 1000)
        elseif t == finish + 20 then
            event("end", origin + finish)
        end
        runtime.host = editing(t) and { editorUi = true } or nil
        poll(now, armed(t), { V = wave })
    end
    runtime.host = nil
    drain(recorder, origin + finish + 500)
    return assert(recorder:result(), "the flight is captured")
end

-- Known limitation: a disarm and re-arm while the editor is open at the
-- flight's start or end share its recording time and are not marked.
do
    local result = cycles(560000, 3000, function(t)
        return t >= 1000 and (t < 2700 or t >= 2800 and t < 3000)
    end, function(t)
        return t >= 2500 and t < 3300
    end)
    equal(#result.marks[80], 0, "a cycle in a pause at the flight's end")
    result = cycles(570000, 2000, function(t)
        return t >= 600 and t < 700 or t >= 1000 and t < 2000 and not (t >= 1100 and t < 1200)
    end, function(t)
        return t >= 950 and t < 1300
    end)
    equal(#result.marks[80], 0, "a cycle in a pause at the flight's start")
end

-- Disarm and arm cycles inside one flight, kept open as Require receiver
-- does, are marked; a disarm while editing pauses recording. Missing
-- telemetry breaks the line without a pause gap.
do
    local origin = 500000
    local recorder = boot()
    recorder:configure({
        tiles = { tile({ { source = "V", statistic = "max" }, { source = "A", statistic = "min" } }) },
    }, { 80 })
    local curves = {
        V = function(t)
            return (t - origin) / 100
        end,
        A = function(t)
            if t >= origin + 3000 and t < origin + 3200 then
                return nil
            end
            return (t - origin) / 50
        end,
    }
    poll(origin + 900, false, {})
    for now = origin + 1000, origin + 4000, 10 do
        if now == origin + 1020 then
            event("start", origin + 1000)
        end
        local editing = now >= origin + 1500 and now < origin + 1700
        runtime.host = editing and { editorUi = true } or nil
        poll(now, not editing and not (now >= origin + 2500 and now < origin + 2600), curves)
    end
    runtime.host = nil
    poll(origin + 4010, false, curves)
    event("end", origin + 4010)
    for now = origin + 4020, origin + 4100, 10 do
        poll(now, false, {})
    end
    drain(recorder, origin + 4200)
    local result = assert(recorder:result(), "the flight with disarm cycles is captured")
    equal(result.duration, 2810, "only the editing pause stops flight time")
    local voltage, current = result.tiles[1].series[1].columns, result.tiles[1].series[2].columns
    local expected = {}
    for index, mark in ipairs({ { 500, false }, { 500, true }, { 1300, false }, { 1400, true } }) do
        expected[index] = runtime.chartColumns.markerKey(voltage:pixel(mark[1], not mark[2]), 80, mark[2], true)
    end
    equal(
        table.concat(markerKeys(result, voltage), " "),
        table.concat(expected, " "),
        "every cycle in the flight is marked"
    )
    local before = math.floor(voltage:pixel(500, true) + 0.5)
    local after = math.floor(voltage:pixel(500, false) + 0.5)
    equal(after - before, voltage.breakWidth, "disarming falls before the pause gap, arming after it")
    equal(#voltage.seams, 1, "only the editing pause leaves a gap")
    equal(#current.seams, 1)
    equal(current.breakLast, 1, "missing telemetry breaks the line")
    local missing = math.floor(current:pixel(1900) + 0.5)
    equal(current.kinds[missing + 1], nil, "nothing is drawn across missing telemetry")
end

-- A paused recording axis must not make a bench re-arm look like a flight
-- continuation, whether capture is ready, pending or already in progress.
do
    local origin = 2000000
    for _, page in ipairs({ "editorUi", "modelSettingsUi" }) do
        for _, stage in ipairs({ "ready", "pending", "capturing" }) do
            origin = origin + 10000
            events = {}
            local recorder = boot()
            recorder:configure({ tiles = { tile({ { source = "V", statistic = "max" } }) } }, { 20 })
            poll(origin, false, {})
            drain(recorder, origin)
            local curves = {
                V = function()
                    return 4
                end,
            }
            for now = origin + 100, origin + 500, 10 do
                if now == origin + 120 then
                    event("start", origin + 100)
                end
                poll(now, true, curves)
            end
            drain(recorder, origin + 500)
            runtime.host = { [page] = {} }
            poll(origin + 510, true, curves)
            poll(origin + 520, false, curves)
            event("end", origin + 520, origin + 600)
            poll(origin + 600, false, curves)
            local _, finish = history:flight(recorder.session, 1)
            equal(finish, recorder.session.elapsed, "the paused flight ends at the frozen recording tick")
            if stage == "ready" then
                drain(recorder, origin + 600)
                assert(recorder:result(), "the completed debrief is available before the bench re-arm")
            elseif stage == "capturing" then
                local _, busy = recorder:update(origin + 600, 1)
                assert(busy and recorder.job, "capture is in progress before the bench re-arm")
            end
            poll(origin + 1900, false, curves)
            poll(origin + 2000, true, curves)
            equal(recorder.session.elapsed, finish, "bench re-arming while editing cannot advance recording time")
            drain(recorder, origin + 2000)
            equal(recorder:result(), nil, page .. " " .. stage .. ": paused bench re-arm clears the debrief")
            equal(recorder.job, nil, "the old capture cannot survive the bench re-arm")
            equal(recorder.handled, recorder.session.flightLast, "the old flight cannot be recaptured")
            runtime.host = nil
        end
    end
end

-- Delayed processing must classify the arm event, not the later update tick.
-- Re-arms before completion or in its tick still belong to that flight.
do
    for _, offset in ipairs({ 590, 600, 601 }) do
        local origin = 3000000 + offset * 10000
        events = {}
        local recorder = boot()
        recorder:configure({ tiles = { tile({ { source = "V", statistic = "max" } }) } }, { 20 })
        local curves = {
            V = function()
                return 4
            end,
        }
        poll(origin, false, {})
        drain(recorder, origin)
        for now = origin + 100, origin + 500, 10 do
            if now == origin + 120 then
                event("start", origin + 100)
            end
            poll(now, true, curves)
        end
        drain(recorder, origin + 500)
        runtime.host = { editorUi = {} }
        poll(origin + 510, true, curves)
        poll(origin + 520, false, curves)
        if offset < 600 then
            poll(origin + offset, true, curves)
            equal(drain(recorder, origin + offset), 0, "the re-arm is first classified while the flight is open")
        end
        event("end", origin + 520, origin + 600)
        poll(origin + 600, offset <= 600, curves)
        if offset > 600 then
            poll(origin + offset, true, curves)
        end
        drain(recorder, origin + 900)
        if offset <= 600 then
            assert(recorder:result(), "a delayed pre-completion or same-tick re-arm must retain the debrief")
        else
            equal(recorder:result(), nil, "even an immediate post-completion re-arm clears the debrief")
        end
        runtime.host = nil
        event("end", origin + 1000)
    end
end

-- Telemetry can observe a post-completion arm before history drains the end.
-- Recheck that arm before the now-finished flight can begin capture.
do
    local origin = 10000000
    events = {}
    local recorder = boot()
    recorder:configure({ tiles = { tile({ { source = "V", statistic = "max" } }) } }, { 20 })
    local curves = {
        V = function()
            return 4
        end,
    }
    poll(origin, false, {})
    drain(recorder, origin)
    for now = origin + 100, origin + 500, 10 do
        if now == origin + 120 then
            event("start", origin + 100)
        end
        poll(now, true, curves)
    end
    drain(recorder, origin + 500)
    runtime.host = { editorUi = {} }
    poll(origin + 510, true, curves)
    poll(origin + 520, false, curves)
    event("end", origin + 520, origin + 600)
    values[1] = true
    control:update(origin + 615)
    history:sample({ name = "V", value = 4, fresh = true, kind = "number", updatedAt = origin + 615 }, origin + 615)
    equal(select(2, history:flight(recorder.session, 1)), nil, "the confirmed end is still queued")
    drain(recorder, origin + 615)
    history:update(origin + 620)
    assert(select(2, history:flight(recorder.session, 1)), "history has now drained the confirmed end")
    drain(recorder, origin + 620)
    equal(recorder:result(), nil, "a queued end must not consume the later bench re-arm")
    equal(recorder.job, nil, "the ended flight must not be captured after the bench re-arm")
    equal(recorder.handled, recorder.session.flightLast)
    runtime.host = nil
end

-- One slot is a nominal 2000 instructions, setup included.
assert(worst <= 2000, "capture work must fit its slots: " .. worst)
