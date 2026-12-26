-- SPDX-License-Identifier: GPL-2.0-only

--- Saved flight file names: YYYY-MM-DD-HHMMSS.bin, then -2, -3, ... on clashes.
local archive = {}

local STAMP = "(%d%d%d%d%-%d%d%-%d%d%-%d%d%d%d%d%d)"

--- The flight's start, or all zeros without one (debrief.dateBefore leaves an unset clock out).
function archive.stamp(started)
    if type(started) ~= "table" or type(started.year) ~= "number" or started.year < 2024 then
        return "0000-00-00-000000"
    end
    return string.format(
        "%04d-%02d-%02d-%02d%02d%02d",
        started.year,
        started.mon or 0,
        started.day or 0,
        started.hour or 0,
        started.min or 0,
        started.sec or 0
    )
end

function archive.name(stamp, n)
    return stamp .. (n == 1 and "" or "-" .. n) .. ".bin"
end

--- The first name in `folder` that `stat` doesn't find.
function archive.freeName(folder, started, stat)
    local base = archive.stamp(started)
    local name, n = archive.name(base, 1), 2
    while stat(folder .. "/" .. name) do
        name, n = archive.name(base, n), n + 1
    end
    return name
end

---@return string? stamp
---@return integer? n 1 without a suffix; nil for names that aren't saved flights.
function archive.parse(name)
    local stamp = string.match(name, "^" .. STAMP .. "%.bin$")
    if stamp then
        return stamp, 1
    end
    local suffix
    stamp, suffix = string.match(name, "^" .. STAMP .. "%-([1-9]%d*)%.bin$")
    local n = tonumber(suffix)
    if n and n >= 2 and n <= 999999999 then
        return stamp, n
    end
end

-- Rough relative costs of one dir() entry and one fstat, standing in for the
-- time they take on the SD card rather than Lua instructions. Phase 8 tunes
-- them on the radio.
local ENTRY_COST, STAT_COST = 100, 400
-- Sort keys are the stamp and a zero-padded N ahead of the name, so a plain
-- string sort orders them without a Lua comparator.
local KEY_PREFIX = 17 + 9

local lister = {}
lister.__index = lister

--- List saved flights in `folder` over several step() calls.
function archive.lister(folder, ops)
    return setmetatable({ folder = folder, ops = ops or { dir = dir, stat = fstat }, keys = {} }, lister)
end

--- Do about `allowance` of listing work.
---@return boolean? done true with the names newest first; false while
--- listing; nil and an error if the folder exists but can't be read (a
--- later step tries again).
---@return string[]|string|nil names or error
function lister:step(allowance)
    if self.names then
        return true, self.names
    end
    local ops, folder = self.ops, self.folder
    if not self.iterator then
        -- EdgeTX dir() returns nothing when it can't open the folder.
        self.iterator = ops.dir(folder)
        if type(self.iterator) ~= "function" then
            if ops.stat(folder) == nil then
                self.names = {}
                return true, self.names
            end
            return nil, "cannot read folder: " .. folder
        end
    end
    local spent, keys = 0, self.keys
    while spent == 0 or spent + ENTRY_COST + STAT_COST <= allowance do
        local name = self.iterator()
        if not name then
            table.sort(keys)
            local names, count = {}, #keys
            for index = 1, count do
                names[index] = string.sub(keys[count + 1 - index], KEY_PREFIX + 1)
            end
            self.names, self.keys = names, nil
            return true, names
        end
        spent = spent + ENTRY_COST
        local stamp, n = archive.parse(name)
        if stamp then
            local info = ops.stat(folder .. "/" .. name)
            spent = spent + STAT_COST
            -- FatFs AM_DIR is bit 0x10 of attrib.
            if type(info) == "table" and (info.attrib or 0) // 16 % 2 == 0 then
                keys[#keys + 1] = stamp .. string.format("%09d", n) .. name
            end
        end
    end
    return false
end

return archive
