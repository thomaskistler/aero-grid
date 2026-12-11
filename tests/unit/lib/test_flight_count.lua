-- SPDX-License-Identifier: GPL-2.0-only

local root = assert(...)
local base = root .. "/src/WIDGETS/AeroGrid/lib/"
local counter = assert(loadfile(base .. "flight_count.lua"))()
local memory = assert(loadfile(root .. "/tests/support/memory_files.lua"))()
local values = { [8] = 123, [7] = 4 }
local precision = {}
local sfDown = 7
local env = {
    charUp = "^",
    charDown = "v",
    getSwitchIndex = function(name)
        return name == "SFv" and sfDown or name == "L01" and 41 or 0
    end,
    getGlobalVariable = function(index, mode)
        assert(mode == 0)
        return values[index]
    end,
    getGlobalVariableDetails = function(index)
        return { prec = precision[index] or 0 }
    end,
}

assert(counter.external(env, false) == 123)
assert(counter.external(env, true) == 4123)
values[8] = 123.0
assert(tostring(counter.external(env, false)) == "123", "integer-valued floats display without decimals")
for _, bad in ipairs({ -1, 1000, 0.1, math.huge, 0 / 0 }) do
    values[8] = bad
    assert(not pcall(counter.external, env, false))
end
values[8] = 123
precision[7] = 1
assert(counter.external(env, false) == 123, "GV9-only mode must not inspect GV8")
assert(not pcall(counter.external, env, true))
precision[7] = nil
assert(counter.valid(0) and counter.valid(999999) and counter.valid(counter.MAX))
assert(not counter.valid(counter.MAX + 1) and not counter.valid(-1) and not counter.valid(1.5))

local function widget(modern, combined, trigger)
    if not modern then
        return [[
       widgetName: Flights
       widgetData:
          options:
             0:
                type: Source
                value:
                   source: SF
             1:
                type: Source
                value:
                   source: CH3
             2:
                type: Signed
                value:
                   signedValue: 30
]]
    end
    return [[
       widgetName: Flights
       widgetData:
          options:
             0:
                type: Unsigned
                value:
                   unsignedValue: ]] .. tostring(trigger or 1) .. [[

             1:
                type: Signed
                value:
                   signedValue: 7
             2:
                type: Source
                value:
                   source: CH5
             4:
                type: Signed
                value:
                   signedValue: 12
]] .. (combined == nil and "" or [[
             7:
                type: Bool
                value:
                   boolValue: ]] .. tostring(combined) .. "\n")
end

local function import(text, legacy, change)
    local files, ops = memory()
    files["/MODELS/test.yml"] = text
    if change then
        change(ops)
    end
    local job = counter.begin(ops, "test.yml", legacy, env)
    for _ = 1, 300 do
        local done, result = counter.step(job)
        if done then
            assert(not job.handle, "migration must close the model file")
            return result
        end
    end
    error("import did not finish")
end

local top = "topbarData:\n   zones:\n    0:\n"
local screens = "screenData:\n   0:\n    layoutData:\n"
local result = import(top .. widget(true, true))
assert(result.count == 4123 and result.armed == "SFv")
assert(result.flight.motorSource == "ch5" and result.flight.minFlightDuration == 12)
assert(result.flight.requireReceiver and result.notice)
result = import(screens .. widget(true, false, 2))
assert(result.count == 123 and result.flight.requireReceiver == false)
result = import(top .. widget(true, nil))
assert(result.count == 123, "standard versions without GV8 support use GV9")
result = import(top .. widget(false))
assert(result.count == 123 and result.armed == "SF^" and result.flight.motorSource == "ch3")
result = import(top .. widget(true, true, 3))
assert(result.count == 4123 and not result.flight and result.notice, "unsupported detection still imports count")
result = import(top .. widget(true, true), true)
assert(result.count == 4123 and not result.flight and not result.armed, "existing AeroGrid settings win")
assert(import("header:\n   name: Model\n", false).count == 0)
assert(import(nil, false).count == 0, "missing model file is not proof of a configured counter")
assert(import(nil, true).count == 123, "existing AeroGrid models retain their old GV9 total")
assert(import("header:\n   name: Flights\n", false).count == 0, "widget names elsewhere do not match")
assert(import(top .. widget(true, true) .. "    1:\n" .. widget(true, true)).count == 4123)
assert(not pcall(import, top .. widget(true, false) .. "    1:\n" .. widget(true, true)))
assert(not pcall(import, top .. string.gsub(widget(true, false), "Unsigned", "String")))
assert(not pcall(import, "", false), "an empty existing model is not silently treated as a fresh model")
assert(not pcall(import, "not a model file\n", false), "unrecognized model content must not silently initialize zero")
assert(not pcall(import, top .. widget(true, true), false, function(ops)
    ops.read = function()
        return ""
    end
end))
-- Verbatim Flights block from a radio-saved EdgeTX 2.12 model (CRLF, trailing spaces):
-- the switch is Unsigned and the motor source is the zero-based ch(N).
local saved = string.gsub(
    [[
topbarData:
   zones:
      2:
         widgetName: "Flights"
         widgetData:
            options:
               0:
                  type: Unsigned
                  value:
                     unsignedValue: 1
               1:
                  type: Unsigned
                  value:
                     unsignedValue: 18
               2:
                  type: Source
                  value:
                     source: ch(2)
               3:
                  type: Color
                  value:
                     color: COLIDX11
               4:
                  type: Signed
                  value:
                     signedValue: 30
               5:
                  type: Bool
                  value:
                     boolValue: 1
               6:
                  type: Bool
                  value:
                     boolValue: 1
               7:
                  type: Bool
                  value:
                     boolValue: 0
]],
    "\n",
    " \r\n"
)
sfDown = 18
result = import(saved)
assert(result.count == 123 and result.armed == "SFv", "radio-saved Flights options import their count and switch")
assert(result.flight.motorSource == "ch3" and result.flight.minFlightDuration == 30 and result.flight.requireReceiver)
local inverted = string.gsub(saved, "unsignedValue: 18", "unsignedValue: 4294967255")
assert(import(inverted).armed == "!L01", "unsigned representation of an inverted switch is decoded")
local signed = string.gsub(
    inverted,
    "type: Unsigned(\r\n +value: \r\n +)unsignedValue: 4294967255",
    "type: Signed%1signedValue: -41"
)
assert(import(signed).armed == "!L01", "signed inverted switches remain supported")
local lastChannel = string.gsub(saved, "source: ch%(2%)", "source: ch(31)")
assert(import(lastChannel).flight.motorSource == "ch32")
local invalidChannel = string.gsub(saved, "source: ch%(2%)", "source: ch(32)")
assert(not import(invalidChannel).flight, "out-of-range channels require manual settings")
local missingKind = string.gsub(saved, "type: Source", "unused: Source")
assert(not pcall(import, missingKind), "options without a type are rejected")

-- Flights 1.6 stores a switch, not a trigger, in option 0; option 7 is Auto debug.
local older = [[
topbarData:
   zones:
      0:
         widgetName: Flights
         widgetData:
            options:
               0:
                  type: Unsigned
                  value:
                     unsignedValue: 18
               1:
                  type: Source
                  value:
                     source: ch(2)
               2:
                  type: Bool
                  value:
                     boolValue: 0
               4:
                  type: Signed
                  value:
                     signedValue: 30
               5:
                  type: Bool
                  value:
                     boolValue: 1
               6:
                  type: Bool
                  value:
                     boolValue: 1
               7:
                  type: Bool
                  value:
                     boolValue: 1
]]
precision[7] = 1
result = import(older)
assert(result.count == 123 and result.armed == "SFv", "older switch options import without trigger validation")
assert(result.flight.motorSource == "ch3" and result.flight.minFlightDuration == 30)
assert(result.flight.requireReceiver and result.notice, "older telemetry requirement is imported")
local noDebug, debugChanges = string.gsub(older, "boolValue: 1\n$", "boolValue: 0\n")
assert(debugChanges == 1)
assert(result.count == import(noDebug).count, "older Auto debug never selects combined GV8:GV9")
local function alongsideOlder(model)
    local zone, changes = string.gsub(model, "^topbarData:\n   zones:\n      0:", "      1:")
    assert(changes == 1)
    return import(older .. zone)
end
assert(alongsideOlder(noDebug).count == 123, "older widgets can differ in Auto debug")
local noSounds, soundChanges = string.gsub(older, "(5:\n +type: Bool\n +value:\n +boolValue:) 1", "%1 0")
assert(soundChanges == 1 and alongsideOlder(noSounds).count == 123, "older widgets can differ in Enable sounds")
precision[7] = nil
local noTelemetry = string.gsub(older, "(6:\n +type: Bool\n +value:\n +boolValue:) 1", "%1 0")
assert(import(noTelemetry).flight.requireReceiver == false, "older telemetry-off settings remain off")
local ok, conflict = pcall(alongsideOlder, noTelemetry)
assert(not ok and string.find(conflict, "Conflicting Flights widgets", 1, true))
local heli = string.gsub(older, "(2:\n +type: Bool\n +value:\n +boolValue:) 0", "%1 1")
result = import(heli)
assert(result.count == 123 and not result.flight and not result.armed and result.notice)
local olderInverted = string.gsub(older, "unsignedValue: 18", "unsignedValue: 4294967255")
assert(import(olderInverted).armed == "!L01", "older unsigned inverted switches are decoded")
local olderSigned =
    string.gsub(older, "type: Unsigned(\n +value:\n +)unsignedValue: 18", "type: Signed%1signedValue: -41")
assert(import(olderSigned).armed == "!L01", "older signed inverted switches are decoded")
result = import(older, true)
assert(result.count == 123 and not result.flight and not result.armed, "older imports preserve AeroGrid settings")
local invalidBoolean = string.gsub(older, "(2:\n +type: Bool\n +value:\n +boolValue:) 0", "%1 2")
assert(not pcall(import, invalidBoolean), "malformed older widget options are rejected")
assert(not pcall(import, top .. widget(true, true, 8)), "unknown modern triggers remain rejected")
sfDown = 7
local matchingSwitch = string.gsub(older, "unsignedValue: 18", "unsignedValue: 7")
result = import(matchingSwitch)
assert(result.count == 123 and result.armed == "SFv", "switch values inside the trigger range remain switches")

local long = string.rep("   unrelated: value\n", 600) .. top .. widget(true, true)
assert(import("header:\n" .. long).count == 4123, "large models are scanned in bounded chunks")

print("Flight count sources and one-time import variants passed")
