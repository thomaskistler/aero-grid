-- SPDX-License-Identifier: GPL-2.0-only

local base = (... or ".") .. "/src/WIDGETS/AeroGrid/lib/"
local columns = assert(loadfile(base .. "chart_columns.lua"))()
local view = assert(loadfile(base .. "debrief_view.lua"))()
local renderer = assert(loadfile(base .. "chart_columns_renderer.lua"))()
local file = assert(loadfile(base .. "debrief_file.lua"))(columns, view.range)
local pack, unpack = string.pack, string.unpack

local sub = string.sub
local ALLOWANCE = 2000

local files = assert(loadfile((... or ".") .. "/tests/support/debrief_files.lua"))()(file, ALLOWANCE)
local encode, decode = files.encode, files.decode

local function store(width)
    return columns.new(width, width, nil, { passive = true, breakWidth = 2 })
end

local plot = store(100)
plot:sample(1, 0.5, true, false, 0)
plot:sample(4, 0.25, false, false, 0)
plot:sample(4, 0.75, false, false, 0)
plot:sample(5, 1000000, false, false, 0)
plot:sample(7, -2147483648, false, true, 1)
plot:sample(8, nil, true, false, 1)
plot:sample(9, 0.5, false, true, 2)
local wide = store(200)
wide:sample(0, -2147483648)
wide:sample(1, 2147483647)
local fixture = {
    flight = 42,
    model = "Ranger",
    duration = 12345,
    started = { year = 2024, mon = 2, day = 29, hour = 14, min = 27, sec = 15 },
    marks = { [100] = { -6, 8, -12, 14 }, [200] = { -4, 6 } },
    tiles = {
        {
            config = { title = "Motor", colSpan = 2, rowSpan = 1 },
            series = {
                {
                    config = { statistic = "delta", source = "Capa", label = "Used", unit = "mAh", precision = 2 },
                    unit = "mA",
                    precision = 3,
                    value = -2147483648,
                    level = "critical",
                    columns = plot,
                    levels = { [2] = 1, [3] = 1, [7] = 2, [8] = 2, [10] = 2 },
                    thresholds = { warning = 0.000001, critical = 1.01 },
                },
                {
                    config = { statistic = "avg", source = "Curr", accent = "orange" },
                    unit = "A",
                    value = 2.25,
                    level = "normal",
                    columns = store(100),
                    levels = {},
                },
            },
        },
        {
            config = { title = "Altitude", colSpan = 4, rowSpan = 2 },
            series = {
                {
                    config = { statistic = "min", source = "Alt", accent = "cyan" },
                    value = -5,
                    level = "warning",
                    columns = wide,
                    levels = {},
                    precision = 1,
                },
                {
                    config = { statistic = "max", source = "Alt", accent = "amber" },
                    value = 22,
                    level = "normal",
                    columns = wide,
                    levels = {},
                },
                {
                    config = { statistic = "max", source = "Alt", accent = "green" },
                    value = 22,
                    level = "normal",
                    columns = wide,
                    levels = {},
                },
            },
        },
    },
}
fixture.tiles[1].series[1].config.rangeMin, fixture.tiles[1].series[1].config.rangeMax = 0, 1

local bytes = encode(fixture)
assert(string.sub(bytes, 1, 8) == "AGDB\1\0\0\0")
local restored, why, detail = decode(bytes, 1)
assert(restored, tostring(why) .. ": " .. tostring(detail))
assert(restored.flight == 42 and restored.model == "Ranger" and restored.duration == 12345)
assert(restored.started.day == 29 and restored.started.sec == 15 and restored.level == "critical")
assert(restored.tiles[1].config.rowSpan == 1 and restored.tiles[2].config.colSpan == 4)
local series = restored.tiles[1].series
local entry, second = series[1], series[2]
assert(entry.config.statistic == "delta" and entry.config.source == "Capa" and entry.config.label == "Used")
assert(entry.config.accent == nil and entry.unit == "mAh" and entry.precision == 2 and entry.value == -2147483648)
assert(entry.axis[1] == 0 and entry.axis[2] == 1 and entry.level == "critical")
assert(
    entry.thresholds.warningPosition == 0 and entry.thresholds.critical > 1 and not entry.thresholds.criticalPosition
)
assert(entry.levels[2] == 1 and entry.levels[3] == 1 and not entry.levels[4] and entry.levels[10] == 2)
assert(second.config.statistic == "avg" and second.config.accent == "orange" and second.precision == nil)
assert(second.unit == "A" and second.value == 2.25 and second.columns.last == nil)
assert(second.columns.minimum == 0 and second.columns.maximum == 0)
local other = restored.tiles[2].series
assert(other[1].config.statistic == "min" and other[1].config.accent == "cyan" and other[1].precision == 1)
assert(other[2].config.statistic == "max" and other[2].config.accent == "amber" and other[3].config.accent == "green")
assert(other[1].columns.low[1] < other[1].columns.high[2])
assert(table.concat(restored.marks[100], ",") == "-6,8,-12,14")
assert(table.concat(restored.marks[200], ",") == "-4,6")

local map = entry.columns
assert(map.last == plot.last and map.width == plot.width and map.kinds[map.width] == nil)
assert(not map.kinds[1] and map.kinds[3] == "hold" and map.widths[3] == 2)
assert(map.kinds[8] == "pause" and map.widths[8] == 2 and map.kinds[11] == "missing")
assert(map.froms[5] and not map.froms[14])
assert(#map:seamConnectors() == 1 and #plot:seamConnectors() == 1)
local area = { x = 10, y = 20, h = 105 }
local function pixel(value, limit)
    return math.floor((1 - math.min(1, math.max(0, value / limit))) * area.h + 0.5)
end
for slot = 1, map.width do
    assert(map.kinds[slot] == plot.kinds[slot])
    for _, field in ipairs({ "low", "high", "froms" }) do
        local live, saved = plot[field][slot], map[field][slot]
        assert((live == nil) == (saved == nil))
        if live then
            assert(math.abs(pixel(live, 1) - pixel(saved, 65535)) <= 1)
        end
    end
end
local liveSeam = renderer.connectorPoints(area, 0, 1, plot:seamConnectors()[1])
local savedSeam = renderer.connectorPoints(area, 0, 65535, map:seamConnectors()[1])
for endpoint = 1, 2 do
    assert(liveSeam[endpoint][1] == savedSeam[endpoint][1])
    assert(math.abs(liveSeam[endpoint][2] - savedSeam[endpoint][2]) <= 1)
end

-- Realistic flights: two readings per column, a pause with its connector, a
-- telemetry dropout, warning and critical runs, and arm markers.
local function flight(width, phase)
    local recorded = columns.new(width, width, nil, { passive = true })
    local pauseAt, gaps = width // 2, 0
    for at = 0, width - 30 do
        if at == pauseAt then
            gaps = 1
        end
        local value = 7.4 + math.sin(at / 17 + phase) * 0.6
        if at >= width // 4 and at < width // 4 + 6 then
            value = nil
        end
        recorded:sample(at, value, false, at == pauseAt, gaps)
        if value then
            recorded:sample(at, value + 0.05, false, false, gaps)
        end
    end
    local levels = {}
    for slot = width // 3, width // 3 + 20 do
        levels[slot] = 1
    end
    for slot = width - 60, width - 40 do
        levels[slot] = 2
    end
    return recorded, levels
end

local function debrief(tileCount, width, seriesCounts)
    local result = {
        flight = 7,
        model = "Ranger",
        duration = 90000,
        started = { year = 2026, mon = 12, day = 24, hour = 9, min = 30, sec = 5 },
        marks = { [width] = { 2, -(width // 2), width // 2 + 26, -(width - 31) } },
        tiles = {},
    }
    for index = 1, tileCount do
        local tile =
            { config = { title = "Tile " .. index, colSpan = width > 240 and 4 or 2, rowSpan = 2 }, series = {} }
        for position = 1, seriesCounts[(index - 1) % #seriesCounts + 1] do
            local recorded, levels = flight(width, index + position)
            tile.series[position] = {
                config = { statistic = "min", source = "RxBt", label = "Pack", rangeMin = 6.6, rangeMax = 8.4 },
                unit = "V",
                precision = 2,
                value = 6.81,
                level = "critical",
                columns = recorded,
                levels = levels,
                thresholds = { warning = 7.2, critical = 6.9 },
            }
        end
        result.tiles[index] = tile
    end
    return result
end

local realistic = debrief(8, 226, { 1, 2, 1, 3, 2, 1, 2, 1 })
-- A pack at warning for the whole flight: one level run across every column.
local warned = realistic.tiles[8].series[1]
warned.levels, warned.level = {}, "warning"
for slot = 1, 226 do
    warned.levels[slot] = 1
end
local realisticBytes, realisticWrite = encode(realistic)
local realisticResult, _, _, realisticRead = decode(realisticBytes)
assert(realisticResult and #realisticResult.tiles == 8)
local first = realisticResult.tiles[1].series[1].columns
assert(#first:seamConnectors() == 1 and first.kinds[226 // 4 + 1] == "missing")
assert(realisticResult.tiles[1].series[1].levels[226 - 50] == 2)
local warnedLevels = realisticResult.tiles[8].series[1].levels
assert(warnedLevels[1] == 1 and warnedLevels[226] == 1, "a whole-flight warning run round-trips")
local largest = debrief(12, 800, { 3 })
local largestBytes, largestWrite = encode(largest)
local _, _, _, largestRead = decode(largestBytes)
local corrupt = sub(largestBytes, 1, 99)
    .. string.char((string.byte(largestBytes, 100) + 1) % 256)
    .. sub(largestBytes, 101)
local rejected, rejectedReason, _, rejectedRead = decode(corrupt)
assert(rejected == nil and rejectedReason == "Damaged")
local worst = math.max(realisticWrite, realisticRead, largestWrite, largestRead, rejectedRead)
print(
    string.format(
        "  debrief file: 8 tiles %d bytes, worst step write %d read %d; 12x3x800 %d bytes, write %d read %d, damaged %d",
        #realisticBytes,
        realisticWrite,
        realisticRead,
        #largestBytes,
        largestWrite,
        largestRead,
        rejectedRead
    )
)
assert(worst <= ALLOWANCE, "each step stays within its allowance: " .. worst)

-- No chart is built before the size and checksum are verified.
local built = 0
local counting = setmetatable({
    new = function(...)
        built = built + 1
        return columns.new(...)
    end,
}, { __index = columns })
local checked = assert(loadfile(base .. "debrief_file.lua"))(counting, view.range)
assert(decode(corrupt, nil, nil, checked) == nil and built == 0)
assert(decode(largestBytes, nil, nil, checked) and built == 36)

local function section(tag, payload)
    return pack("<c4I4", tag, #payload) .. payload
end

local function endFile(prefix)
    local a, b = 1, 0
    for offset = 1, #prefix do
        a = (a + string.byte(prefix, offset)) % 65521
        b = (b + a) % 65521
    end
    return prefix .. section("END ", pack("<I4I2I2", #prefix + 16, a, b))
end

-- Replace the payload of the nth section with `tag`, then append `after`.
local function patch(tag, mutate, after, nth)
    local offset = 8
    for _ = 1, nth or 1 do
        offset = assert(string.find(bytes, tag, offset + 1, true))
    end
    local size, start = unpack("<I4", bytes, offset + 4)
    local payload = sub(bytes, start, start + size - 1)
    return endFile(
        sub(bytes, 1, offset - 1)
            .. section(tag, mutate(payload))
            .. (after or "")
            .. sub(bytes, start + size, #bytes - 16)
    )
end

local longest = encode({ tiles = {}, duration = 2147483647 })
local longestDecoded = assert(decode(longest, 5))
assert(longestDecoded.flight == nil and longestDecoded.started == nil and not next(longestDecoded.tiles))
assert(longestDecoded.duration == 2147483647 and not string.find(longest, "TILE", 1, true))
local tooLong = file.encoder({ tiles = {}, duration = 2147483648 }, function()
    return true
end)
local tooLongResult, _, tooLongDetail = tooLong:step(ALLOWANCE)
assert(tooLongResult == nil and tooLongDetail == "flight time")

-- Unknown sections are skipped; further resolutions are checked, then discarded.
local further = section("NEXT", string.rep("x", 2400))
    .. section("COLS", pack("<I2BI2BI2", 240, 4, 2, 17, 0))
    .. section("LEVL", pack("<I2I2B", 0, 240, 1))
    .. section("SEAM", "\0\0")
    .. section("MARK", pack("<I2I2B", 1, 239, 1))
local skipped = assert(decode(
    patch("MARK", function(payload)
        return payload
    end, further),
    257
))
local skippedMap = skipped.tiles[1].series[1].columns
assert(skippedMap.width == 100 and skippedMap.kinds[3] == "hold")
assert(table.concat(skipped.marks[100], ",") == "-6,8,-12,14")

local function damaged(input, expected)
    local result, reason, diagnostic = decode(input, 17)
    assert(result == nil and reason == "Damaged", tostring(reason) .. ": " .. tostring(diagnostic))
    assert(string.find(diagnostic, expected, 1, true), expected .. ": " .. diagnostic)
end

local function extra(payloads)
    return patch(
        "MARK",
        function(payload)
            return payload
        end,
        section("COLS", payloads[1])
            .. section("LEVL", payloads[2] or "")
            .. section("SEAM", payloads[3] or "\0\0")
            .. section("MARK", payloads[4] or "\0\0")
    )
end

damaged(sub(bytes, 1, -2), "does not end with END")
damaged("XXXX" .. sub(bytes, 5), "magic")
damaged(bytes .. "x", "does not end with END")
damaged(sub(bytes, 1, -2) .. string.char((string.byte(bytes, -1) + 1) % 256), "checksum")
damaged(sub(bytes, 1, -9) .. pack("<I4", #bytes + 1) .. sub(bytes, -4), "file length")
damaged(endFile(sub(bytes, 1, 8) .. "HEAD" .. pack("<I4", 255) .. "\0"), "section length")
damaged(endFile(sub(bytes, 1, 8) .. section("HEAD", "\0")), "truncated section")
damaged(endFile(sub(bytes, 1, 8) .. section("TILE", "")), "expected HEAD")
damaged(sub(bytes, 1, #bytes - 16) .. section("MORE", string.rep("x", 1048576)), "exceeds 1 MB")
damaged(
    patch("HEAD", function(p)
        return sub(p, 1, -3) .. "\13\0"
    end),
    "tile count"
)
damaged(
    patch("HEAD", function(p)
        return sub(p, 1, 11) .. pack("<I2B", 0, 255) .. sub(p, 15)
    end),
    "flight start"
)
for _, ticks in ipairs({ 0x80000000, 0xffffffff }) do
    damaged(
        patch("HEAD", function(p)
            return sub(p, 1, -7) .. pack("<I4", ticks) .. sub(p, -2)
        end),
        "flight time"
    )
end
damaged(
    patch("TILE", function(p)
        return sub(p, 1, -2) .. "\4"
    end),
    "series count"
)
damaged(
    patch("SERI", function(p)
        return "\4" .. sub(p, 2)
    end),
    "statistic"
)
local seriesStart = 2 + 5 + 5 + 4
damaged(
    patch("SERI", function(p)
        return sub(p, 1, seriesStart + 1) .. pack("<f", math.huge) .. sub(p, seriesStart + 6)
    end),
    "axis bounds"
)
local flags = seriesStart + 16
damaged(
    patch("SERI", function(p)
        return sub(p, 1, flags - 1) .. "\4" .. sub(p, flags + 1)
    end),
    "line outside the axis"
)
damaged(
    patch("SERI", function(p)
        return sub(p, 1, flags) .. pack("<f", -100) .. sub(p, flags + 5)
    end),
    "warning line outside the axis"
)
damaged(
    patch("COLS", function()
        return pack("<I2B", 100, 5)
    end),
    "column kind"
)
damaged(
    patch("COLS", function()
        return pack("<I2BI2", 100, 0, 0)
    end),
    "column run"
)
damaged(
    patch("COLS", function()
        return pack("<I2BI2", 100, 0, 101)
    end),
    "column run"
)
damaged(
    patch("COLS", function()
        return pack("<I2", 801)
    end),
    "column count"
)
damaged(
    patch("COLS", function()
        return pack("<I2", 105)
    end, nil, 2),
    "series widths differ"
)
damaged(
    patch("LEVL", function()
        return pack("<I2I2B", 99, 2, 1)
    end),
    "level run"
)
damaged(
    patch("SEAM", function()
        return pack("<I2I2I2I2I2", 1, 5, 100, 100, 0)
    end),
    "seam columns"
)
local adjacent
for slot = 1, map.width - 1 do
    if not adjacent and map.kinds[slot] == "data" and map.kinds[slot + 1] == "data" then
        adjacent = slot - 1
    end
end
damaged(
    patch("SEAM", function()
        return pack("<I2I2I2I2I2", 1, adjacent, 0, adjacent + 1, 0)
    end),
    "connector without a pause"
)
damaged(
    patch("SEAM", function()
        return pack("<I2I2I2I2I2", 1, adjacent, 0, plot.last, 0)
    end),
    "connector crosses data"
)
damaged(
    patch("MARK", function()
        return pack("<I2I2B", 1, 100, 0)
    end),
    "marker column"
)
damaged(extra({ pack("<I2BI2", 101, 0, 0) }), "column run")
damaged(extra({ pack("<I2", 100) }), "further resolution width")
damaged(extra({ pack("<I2", 101), "", "", "" }), "truncated section")
damaged(extra({ pack("<I2", 4097) }), "further resolution width")
-- A short read once the length is known is a truncated file.
local shortResult, shortReason, shortDetail = decode(realisticBytes, nil, nil, nil, 100)
assert(shortResult == nil and shortReason == "Damaged" and shortDetail == "truncated file")

local newer, status = decode(sub(bytes, 1, 4) .. "\2" .. sub(bytes, 6))
assert(newer == nil and status == "Saved by a newer AeroGrid")

-- A history row reads only the start of a file.
local head = assert(file.header(sub(bytes, 1, file.HEADER_SIZE)))
assert(head.flight == 42 and head.model == "Ranger" and head.duration == 12345 and head.level == "critical")
assert(head.started.year == 2024 and head.started.sec == 15 and not head.tiles)
assert(
    select(2, file.header(sub(bytes, 1, 4) .. "\2" .. sub(bytes, 6, file.HEADER_SIZE))) == "Saved by a newer AeroGrid"
)
for _, broken in ipairs({ sub(bytes, 1, 20), "XGDB" .. sub(bytes, 5, file.HEADER_SIZE), sub(bytes, 1, 8) .. "TILE" }) do
    local none, why = file.header(broken)
    assert(none == nil and why == "Damaged")
end

-- Series of one tile share the column count shown.
local mixed = debrief(1, 100, { 2 })
mixed.tiles[1].series[2].columns = store(105)
local rejectedJob = file.encoder(mixed, function()
    return true
end)
local stepped, why2, detail2 = false, nil, nil
while stepped == false do
    stepped, why2, detail2 = rejectedJob:step(ALLOWANCE)
end
assert(stepped == nil and why2 == "Invalid debrief" and detail2 == "series widths differ")

local failing = file.encoder(fixture, function()
    return nil, "card is full"
end)
local failed, reason, diagnostic = failing:step(ALLOWANCE)
assert(not failed and reason == "Write failed" and diagnostic == "card is full")
assert(select(2, failing:step(ALLOWANCE)) == "Write failed")
failed, reason, diagnostic = file.decoder(function()
    return nil, "card removed"
end):step(ALLOWANCE)
assert(not failed and reason == "Read failed" and diagnostic == "card removed")
