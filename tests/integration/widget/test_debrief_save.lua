-- SPDX-License-Identifier: GPL-2.0-only

local root = assert(...)
local fixture = assert(loadfile(root .. "/tests/support/widget_fixture.lua"))(root).new()
fixture.reset()
fixture.lvglMock.setAppMode(true)
fixture.lvglMock.setFullScreen(true)
fixture.radio.fields.ch3 = { id = 306, name = "ch3" }
fixture.radio.values[306] = 0
fixture.radio.logicalSwitches[1] = false

local layout = [[
version: 5
grid:
  columns: 4
  rows: 4
panels: []
debrief:
  size: wide
  tiles:
    - title: Pack
      series:
        - source: RxBt
          statistic: min
]]
local path = fixture.makeWidget("debrief-save-peers", layout)
local header, tile = string.match(layout, "^(.-)(    %- title:.*)$")
local wide = tile
    .. [[
        - source: Alt
          statistic: max
        - source: Curr
          statistic: max
]]
fixture.writeFile(path .. "layouts/Other.yaml", header .. string.rep(wide, 12))
local flightConfig = fixture.module("lib/flight_config.lua")
fixture.modelSettings({
    modelFilename = "original.yml",
    armed = "L01",
    flightCount = 0,
    flight = flightConfig.resolve({ minFlightDuration = 1, disarmDuration = 1, countSource = "gv9" }),
}, path)
local definition = fixture.module("main.lua")
local contexts = {}
for _, name in ipairs({ "Default", "Default" }) do
    contexts[#contexts + 1] = fixture.createLoaded(nil, { Layout = name, Theme = "modern-dark" }, path, definition)
end

-- Loading the 36-series debrief validates it a tile at a time: in one
-- callback, validating all of it would cost thousands of instructions more.
local count, validating = 0, 0
local function measured(callback, ...)
    count, validating = 0, 0
    fixture.lvglMock.setPropertyValidation(false)
    fixture.lvglMock.setCallCounting(false)
    fixture.lcdMock.setTextMeasurement(false)
    debug.sethook(function()
        count = count + 1
    end, "", 1)
    local result = callback(...)
    debug.sethook()
    fixture.lvglMock.setPropertyValidation(true)
    fixture.lvglMock.setCallCounting(true)
    fixture.lcdMock.setTextMeasurement(true)
    return result, count
end
local zone = { x = 0, y = 0, w = 480, h = 272 }
local other, loadWorst = measured(definition.create, zone, { Layout = "Other", Theme = "modern-dark" }, path)
local wrapped, validationWorst = nil, 0
while other.stage do
    local validator = other.layoutValidator
    if validator and validator ~= wrapped then
        local stepDebrief = validator.stepDebrief
        function validator.stepDebrief(...)
            local before = count
            local done, errors, warnings = stepDebrief(...)
            validating = validating + count - before
            return done, errors, warnings
        end
        wrapped = validator
    end
    local _, cost = measured(definition.refresh, other)
    loadWorst, validationWorst = math.max(loadWorst, cost), math.max(validationWorst, validating)
end
assert(validationWorst > 0, "the debrief was validated while loading")
assert(validationWorst <= 2500, "one load callback validated " .. validationWorst .. " instructions of debrief")
assert(loadWorst <= 17000, "a load callback used " .. loadWorst .. " instructions")
contexts[#contexts + 1] = other
local owner = assert(contexts[1].flightBroker)
local recorders = {}
local jobs = {}
local function pumpUntil(predicate)
    for _ = 1, 500 do
        if predicate() then
            return
        end
        fixture.tick(5)
        for index, context in ipairs(contexts) do
            if index == 1 then
                definition.refresh(context)
            else
                definition.background(context)
            end
            local recorder = context.serviceRuntime and context.serviceRuntime.byId.debrief
            recorders[index] = recorder
            if recorder and recorder.saving and not jobs[index] then
                jobs[index] = recorder.saving.job
                assert(not recorder:result())
                if index == 1 then
                    assert(not jobs[index].done)
                    recorder:resetSession()
                end
            end
        end
    end
    assert(predicate(), "The shared flight did not settle")
end

pumpUntil(function()
    for index, context in ipairs(contexts) do
        if not recorders[index] or context.stage or context.reloadState then
            return false
        end
        assert(context.flightBroker == owner)
    end
    return owner:debriefOwner() == "owned" and owner.state.status == "ready" and not owner.readyAfterDisarm
end)
local _, id = owner:debriefOwner()
assert(id ~= "AGTEST", "a copied model gets a different archive ID")
fixture.radio.logicalSwitches[1] = true
pumpUntil(function()
    return owner.state.active
end)
for _ = 1, 30 do
    fixture.tick(5)
    for _, context in ipairs(contexts) do
        definition.refresh(context)
    end
end
fixture.radio.logicalSwitches[1], fixture.radio.rssi = false, 0
pumpUntil(function()
    return recorders[2]:result() and recorders[3]:result()
end)

assert(not recorders[1]:result(), "reset must not resurrect the pill after an in-flight write")
assert(jobs[1] == jobs[2] and jobs[1] ~= jobs[3], "one archive job per layout for the shared flight")
local tiles = recorders[3]:result().tiles
assert(#tiles == 12 and #tiles[12].series == 3, "the full 36-series wide debrief was captured")
for _, index in ipairs({ 2, 3 }) do
    local job = jobs[index]
    assert(job.done and not job.error and not recorders[index]:result().saveError, job.error)
    local latest = recorders[index]:result()
    assert(
        latest.savedPath == job.filename and latest.savedSize == fstat(job.filename).size,
        "retain the verified save"
    )
    assert(string.find(job.filename, "/debriefs/" .. id .. "/" .. contexts[index].layoutName .. "/", 1, true))
    assert(fstat(job.filename) and not fstat(job.filename .. ".tmp"))
end
assert(not fstat(path .. "AEROGRID/debriefs/AGTEST/Default"), "the original model's archive was untouched")

-- A CH32 ID that no longer matches the loaded settings is not this model's archive.
fixture.radio.outputs[31].name = "AGOTHR"
local status, reason = owner:debriefOwner()
assert(status == "error" and reason == "Model settings are not linked to this model.", tostring(reason))
