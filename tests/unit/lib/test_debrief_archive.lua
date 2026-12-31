-- SPDX-License-Identifier: GPL-2.0-only

local base = (... or ".") .. "/src/WIDGETS/AeroGrid/lib/"
local archive = assert(loadfile(base .. "debrief_archive.lua"))()
local verifiedFile = assert(loadfile(base .. "verified_file.lua"))()

local FOLDER = "/AEROGRID/debriefs/AGTEST/Glider"

--- A card where `entries` maps names in FOLDER to "file" or "folder".
--- Like EdgeTX, dir() returns nothing for a missing or unreadable folder.
local function card(entries, unreadable)
    local ops = {}
    function ops.stat(path)
        if path == FOLDER then
            return entries and { size = 0, attrib = 16 } or nil
        end
        local kind = entries and entries[string.match(path, "^" .. FOLDER .. "/(.+)$") or ""]
        return kind and { size = 0, attrib = kind == "folder" and 16 or 32 } or nil
    end
    function ops.dir(folder)
        assert(folder == FOLDER)
        if not entries or unreadable then
            return nil
        end
        local names = {}
        for name in pairs(entries) do
            names[#names + 1] = name
        end
        local index = 0
        return function()
            index = index + 1
            return names[index]
        end
    end
    return ops
end

--- Run a lister to completion; returns its result, step count, the most Lua
--- instructions any step took, and the lister.
local function list(ops, allowance)
    local lister, steps, worst = archive.lister(FOLDER, ops), 0, 0
    while true do
        steps = steps + 1
        local instructions = 0
        debug.sethook(function()
            instructions = instructions + 1
        end, "", 1)
        local done, result = lister:step(allowance or 600)
        debug.sethook()
        worst = math.max(worst, instructions)
        if done ~= false then
            return done, result, steps, worst, lister
        end
    end
end

local started = { year = 2026, mon = 12, day = 3, hour = 9, min = 5, sec = 7 }
assert(archive.stamp(started) == "2026-12-03-090507")
-- No start time (an unset clock) names the flight all zeros.
assert(archive.stamp(nil) == "0000-00-00-000000")
local back = archive.started("2026-12-03-090507-2.bin")
assert(back.year == 2026 and back.mon == 12 and back.day == 3 and back.hour == 9 and back.min == 5 and back.sec == 7)
assert(archive.started("0000-00-00-000000.bin") == nil, "an unknown start reads back as nil")

-- Name clashes add -2, -3, ...; -10 follows -9.
do
    local entries = { ["2026-12-03-090507.bin"] = "file" }
    local ops = card(entries)
    assert(archive.freeName(FOLDER, started, ops.stat) == "2026-12-03-090507-2.bin")
    for n = 2, 9 do
        entries["2026-12-03-090507-" .. n .. ".bin"] = "file"
    end
    assert(archive.freeName(FOLDER, started, ops.stat) == "2026-12-03-090507-10.bin")
end

-- Listing: newest first, N numerically, unset clock oldest; other names and folders ignored.
do
    local done, names, steps, _, lister = list(card({
        ["2026-12-03-090507.bin"] = "file",
        ["2026-12-03-090507-9.bin"] = "file",
        ["2026-12-03-090507-10.bin"] = "file",
        ["2026-12-04-080000.bin"] = "file",
        ["0000-00-00-000000.bin"] = "file",
        ["2026-12-05-080000.bin.tmp"] = "file",
        ["2026-12-05-090000.bin"] = "folder",
        ["notes.txt"] = "file",
        ["2026-12-05-1000.bin"] = "file",
        ["2026-12-05-090000-02.bin"] = "file",
    }))
    assert(done == true and steps > 1, "listing takes bounded steps")
    local again, same = lister:step(600)
    assert(again == true and same == names, "a finished lister keeps its names")
    local expected = {
        "2026-12-04-080000.bin",
        "2026-12-03-090507-10.bin",
        "2026-12-03-090507-9.bin",
        "2026-12-03-090507.bin",
        "0000-00-00-000000.bin",
    }
    assert(#names == #expected, "listed " .. #names)
    for index, name in ipairs(expected) do
        assert(names[index] == name, index .. ": " .. tostring(names[index]))
    end
    assert(archive.position(names, "2026-12-03-090507-10.bin") == 2, "navigation uses numeric suffix order")
    table.remove(names, 2)
    assert(archive.position(names, "2026-12-03-090507-10.bin") == 2, "a removed flight still anchors its neighbors")
    assert(#lister.temporary == 1 and lister.temporary[1] == FOLDER .. "/2026-12-05-080000.bin.tmp")
end

-- A missing folder is an empty history; an unreadable one is an error.
do
    local done, names = list(card(nil))
    assert(done == true and #names == 0)
    local ops, lister = card({ ["2026-12-03-090507.bin"] = "file" }, true), nil
    local message
    done, message, _, _, lister = list(ops)
    assert(done == nil and string.find(message, FOLDER, 1, true))
    ops.dir = card({ ["2026-12-03-090507.bin"] = "file" }).dir
    repeat
        done, names = lister:step(600)
    until done ~= false
    assert(done == true and names[1] == "2026-12-03-090507.bin", "a later step lists the folder again")
end

-- 500 flights list in steps that each stay well inside a callback.
do
    local entries = {}
    for index = 1, 500 do
        local suffix = index % 5 == 0 and "-" .. index % 12 + 2 or ""
        entries[string.format("2026-%02d-%02d-%06d%s.bin", index % 12 + 1, index % 28 + 1, index, suffix)] = "file"
    end
    local done, names, _, worst = list(card(entries), 2000)
    assert(done == true and #names == 500 and worst < 2500, "worst step " .. worst)
    -- One name past a full chunk of names (2000 // 12) is still listed.
    entries = {}
    for index = 1, 167 do
        entries[string.format("2026-01-01-%06d.bin", index)] = "file"
    end
    done, names = list(card(entries), 2000)
    assert(done == true and #names == 167 and names[167] == "2026-01-01-000001.bin", "listed " .. #names)
end

-- ensureFolder creates only missing folders and stops at a failed mkdir.
do
    local existing, made = { ["/AEROGRID"] = true }, {}
    local ops = {
        stat = function(path)
            return existing[path] and {} or nil
        end,
        mkdir = function(path)
            if path == "/AEROGRID/debriefs/AGFAIL" then
                return false, "filesystem error 7"
            end
            made[#made + 1] = path
            existing[path] = true
            return true
        end,
    }
    assert(verifiedFile.ensureFolder(FOLDER, ops))
    assert(table.concat(made, " ") == "/AEROGRID/debriefs /AEROGRID/debriefs/AGTEST " .. FOLDER)
    made = {}
    assert(verifiedFile.ensureFolder(FOLDER, ops) and #made == 0)
    local ok, message = verifiedFile.ensureFolder("/AEROGRID/debriefs/AGFAIL/Glider", ops)
    assert(not ok and message == "filesystem error 7" and #made == 0)
end
