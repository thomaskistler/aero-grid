-- SPDX-License-Identifier: GPL-2.0-only

local columns, axisRange = ...
local file = {}
local MAX_SIZE, CHUNK, SHOWN, MAX_COLUMNS, TOP = 1024 * 1024, 256, 800, 4096, 65535
local MAGIC, VERSION = "AGDB", 1
-- Measured Lua instructions per unit of work, so steps stay near their
-- allowance. A step starts no unit with less than FLOOR left.
local BYTE_COST, SLOT_COST, LEVEL_COST, WRITE_COST, READ_COST, IO_COST, FLOOR = 3, 10, 13, 240, 450, 320, 500
local EMPTY_RUN = 64
-- Measured Lua instructions to read and restore one column record.
local COLUMN_COST = 240
local STATISTICS = { [0] = "min", "max", "avg", "delta" }
local ACCENTS = { "cyan", "green", "amber", "orange" }
local LEVELS = { [0] = "normal", "warning", "critical" }
local KINDS = { [0] = "empty", "data", "hold", "missing", "pause" }
local NEXT = { SERI = "COLS", COLS = "LEVL", LEVL = "SEAM", SEAM = "MARK" }
local THRESHOLDS = { { "warning", 1, 4 }, { "critical", 2, 8 } }

--- The section after `tag` in the spec's order, given whether the tile's last
--- series and the last tile have been reached.
local function successor(tag, lastSeries, lastTile)
    if tag == nil then
        return "HEAD"
    elseif tag == "HEAD" or tag == "MARK" and lastSeries then
        return lastTile and "END " or "TILE"
    elseif tag == "TILE" or tag == "MARK" then
        return "SERI"
    end
    return NEXT[tag]
end
local INVALID = {}
local pack, unpack, byte, sub = string.pack, string.unpack, string.byte, string.sub

local function check(ok, detail, reason)
    if not ok then
        error({ token = INVALID, detail = detail, reason = reason }, 0)
    end
end

--- Run one step of a job. A failure sticks: later steps repeat it.
local function run(job, default, fn, allowance)
    if job.failure then
        return nil, job.failure[1], job.failure[2]
    end
    local ok, result = pcall(fn, job, allowance)
    if ok then
        return result
    end
    if type(result) == "table" and result.token == INVALID then
        job.failure = { result.reason or default, result.detail }
        return nil, job.failure[1], job.failure[2]
    end
    error(result, 0)
end

local function finite(value)
    return type(value) == "number" and value > -math.huge and value < math.huge
end

local function code(names, value)
    for index, name in pairs(names) do
        if name == value then
            return index
        end
    end
    check(false, "unknown code: " .. tostring(value))
end

--- Adler-32 style sums, eight bytes per call; sums stay well within int32.
local function checksum(state, bytes, first, last)
    local a, b, index = state.a, state.b, first
    while index + 7 <= last do
        local x1, x2, x3, x4, x5, x6, x7, x8 = byte(bytes, index, index + 7)
        a = a + x1
        b = b + a
        a = a + x2
        b = b + a
        a = a + x3
        b = b + a
        a = a + x4
        b = b + a
        a = a + x5
        b = b + a
        a = a + x6
        b = b + a
        a = a + x7
        b = b + a
        a = a + x8
        b = b + a
        a, b, index = a % 65521, b % 65521, index + 8
    end
    while index <= last do
        a = (a + byte(bytes, index)) % 65521
        b = (b + a) % 65521
        index = index + 1
    end
    state.a, state.b = a, b
end

--- Bytes the remaining allowance can checksum, within one read or write.
local function sliceSize(left)
    return math.max(16, math.min(CHUNK, (left - IO_COST) // BYTE_COST))
end

--- Whether a record loop that has used `spent` of `allowance` can afford one more.
local function affords(spent, cost, allowance)
    return spent == 0 or spent + cost <= allowance
end

local function position(value, low, high)
    check(finite(value), "non-finite chart value")
    if value <= low then
        return 0
    elseif value >= high then
        return TOP
    end
    local span = high - low
    if span == math.huge then
        value, low, high = value * 0.5, low * 0.5, high * 0.5
        span = high - low
    end
    return math.min(TOP, math.max(0, math.floor((value - low) / span * TOP + 0.5)))
end

local function floatBytes(value)
    check(finite(value) and math.abs(value + 0.0) <= 3.4028234663852886e38, "value outside F4 range")
    return pack("<f", value)
end

local function text(value)
    value = value or ""
    check(type(value) == "string" and #value <= 255, "text exceeds 255 bytes")
    return pack("<B", #value) .. value
end

local function tileSize(colSpan, rowSpan)
    return (colSpan == 2 or colSpan == 4)
        and type(rowSpan) == "number"
        and rowSpan >= 1
        and rowSpan <= 4
        and rowSpan % 1 == 0
end

local function dateValid(year, mon, day, hour, min, sec)
    if year == 0 then
        return mon == 0 and day == 0 and hour == 0 and min == 0 and sec == 0
    end
    local leap = year % 4 == 0 and (year % 100 ~= 0 or year % 400 == 0)
    local days = ({ 31, leap and 29 or 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31 })[mon]
    return days and day >= 1 and day <= days and hour < 24 and min < 60 and sec < 60
end

-- Encoder: section builders append records with put() until they return done.

local build = {}

function build.HEAD(job, put)
    local result = job.result
    local started = result.started or {}
    if type(started.year) == "number" and started.year < 2024 then
        started = {}
    end
    local year, month, day = started.year or 0, started.mon or 0, started.day or 0
    local hour, minute, second = started.hour or 0, started.min or 0, started.sec or 0
    local duration, flight = result.duration, result.flight or -1
    check(flight >= -1 and flight <= 2147483647 and flight % 1 == 0, "flight number")
    check(duration >= 0 and duration <= 2147483647 and duration % 1 == 0, "flight time")
    check(year <= 65535 and dateValid(year, month, day, hour, minute, second), "flight start")
    check(#result.tiles <= 12, "tile count")
    local worst = 0
    for _, tile in ipairs(result.tiles) do
        for _, entry in ipairs(tile.series) do
            worst = math.max(worst, code(LEVELS, entry.level))
        end
    end
    put(pack("<i4", flight) .. text(result.model))
    put(pack("<I2BBBBBI4BB", year, month, day, hour, minute, second, duration, #result.tiles, worst))
    return WRITE_COST, true
end

function build.TILE(job, put)
    local tile = job.result.tiles[job.tile]
    local config, series = tile.config, tile.series
    check(tileSize(config.colSpan, config.rowSpan), "tile spans")
    check(#series >= 1 and #series <= 3, "series count")
    local width = series[1].columns.width
    check(width >= 1 and width <= SHOWN, "column count")
    for _, entry in ipairs(series) do
        check(entry.columns.width == width, "series widths differ")
    end
    put(text(config.title) .. pack("<BBB", config.colSpan, config.rowSpan, #series))
    return WRITE_COST, true
end

function build.SERI(job, put)
    local entry = job.entry
    local config, store = entry.config, entry.columns
    local low, high = axisRange(config, store)
    check(finite(low) and finite(high) and high > low, "axis range")
    low, high = low + 0.0, high + 0.0
    job.low, job.high = low, high
    local precision = config.precision or entry.precision or 255
    check(precision >= 0 and precision <= 255 and precision % 1 == 0, "precision")
    put(pack("<B", code(STATISTICS, config.statistic)) .. text(config.source) .. text(config.label))
    put(text(config.unit or entry.unit) .. pack("<BB", precision, config.accent and code(ACCENTS, config.accent) or 0))
    put(floatBytes(low) .. floatBytes(high))
    local value = entry.value
    if math.type(value) == "integer" and value >= -2147483648.0 and value <= 2147483647 then
        put(pack("<Bi4", 1, value))
    else
        put(pack("<B", 0) .. floatBytes(value))
    end
    local thresholds, flags, values, lines = entry.thresholds or {}, 0, "", ""
    for _, threshold in ipairs(THRESHOLDS) do
        local value = thresholds[threshold[1]]
        if value then
            flags, values = flags + threshold[2], values .. floatBytes(value)
            if value > low and value < high then
                flags, lines = flags + threshold[3], lines .. pack("<I2", position(value, low, high))
            end
        end
    end
    put(pack("<BB", code(LEVELS, entry.level), flags) .. values .. lines)
    put(floatBytes(store.minimum or 0) .. floatBytes(store.maximum or 0))
    return WRITE_COST * 2, true
end

function build.COLS(job, put, allowance)
    local store, part = job.entry.columns, job.part
    if not part.cursor then
        put(pack("<I2", store.width))
        part.cursor = 0
    end
    local kinds, widths = store.kinds, store.widths
    local spent, bucket, low, high = 0, part.cursor, job.low, job.high
    while store.last and bucket <= store.last and affords(spent, WRITE_COST + EMPTY_RUN * SLOT_COST, allowance) do
        local slot = bucket + 1
        local kind, count, first, last, from = kinds[slot], widths[slot], nil, nil, nil
        if kind then
            first, last, from = store.low[slot], store.high[slot], store.froms[slot]
        else
            -- An empty run, capped so one record stays within the step.
            local stop, nextBucket = math.min(store.last, bucket + EMPTY_RUN - 1), slot
            while nextBucket <= stop and not kinds[nextBucket + 1] do
                nextBucket = nextBucket + 1
            end
            kind, count = "empty", nextBucket - bucket
        end
        check(count and count >= 1 and count <= store.width - bucket, "column run")
        local flag = code(KINDS, kind)
        if kind == "data" then
            first, last = position(first, low, high), position(last, low, high)
            flag = flag + (from and 8 or 0) + (first == last and 16 or 0)
            put(
                pack("<BI2", flag, first)
                    .. (first ~= last and pack("<I2", last) or "")
                    .. (from and pack("<I2", position(from, low, high)) or "")
            )
        elseif kind == "hold" then
            put(pack("<BI2I2", flag, position(first, low, high), count))
        else
            put(pack("<BI2", flag, count))
        end
        bucket, spent = bucket + count, spent + WRITE_COST + (kind == "empty" and count * SLOT_COST or 0)
    end
    part.cursor = bucket
    return spent, not store.last or bucket > store.last
end

function build.LEVL(job, put, allowance)
    local levels, width, part = job.entry.levels, job.entry.columns.width, job.part
    local slot, first, level = part.cursor or 1, part.runFirst or 1, part.runLevel or (levels[1] or 0)
    local start, spent = slot, 0
    -- Column width + 1 has no level, so it reads as normal and closes the last run.
    local stop = math.min(width + 1, slot + math.max(0, allowance) // SLOT_COST)
    while slot <= stop do
        local current = levels[slot] or 0
        if current ~= level then
            if level ~= 0 then
                check(level == 1 or level == 2, "column level")
                put(pack("<I2I2B", first - 1, slot - first, level))
                spent = spent + WRITE_COST
                stop = math.min(stop, slot + math.max(0, allowance - spent) // SLOT_COST)
            end
            first, level = slot, current
        end
        slot = slot + 1
    end
    part.cursor, part.runFirst, part.runLevel = slot, first, level
    return spent + (slot - start) * SLOT_COST, slot > width + 1
end

--- A U2 count, then one fixed-size record per item, WRITE_COST each.
local function writeRecords(part, put, allowance, items, limit, label, record)
    if not part.cursor then
        check(#items <= limit, label)
        put(pack("<I2", #items))
        part.cursor = 1
    end
    local spent, index = 0, part.cursor
    while index <= #items and affords(spent, WRITE_COST, allowance) do
        put(record(items[index]))
        index, spent = index + 1, spent + WRITE_COST
    end
    part.cursor = index
    return spent, index > #items
end

function build.SEAM(job, put, allowance)
    local store, low, high = job.entry.columns, job.low, job.high
    return writeRecords(job.part, put, allowance, store:seamConnectors(), store.width, "seam count", function(seam)
        return pack("<I2I2I2I2", seam[1], position(seam[2], low, high), seam[3], position(seam[4], low, high))
    end)
end

function build.MARK(job, put, allowance)
    local width, marks = job.entry.columns.width, job.result.marks
    return writeRecords(job.part, put, allowance, marks and marks[width] or {}, width * 2, "marker count", function(key)
        local bucket = math.abs(key) - 1
        check(bucket >= 0 and bucket < width, "marker column")
        return pack("<I2B", bucket, key < 0 and 1 or 0)
    end)
end

local function nextSection(job)
    local tiles = job.result.tiles
    local tile = tiles[job.tile]
    local tag = successor(job.tag, tile and job.series == #tile.series, job.tile >= #tiles)
    if tag == "TILE" then
        job.tile, job.series = job.tile + 1, 0
    elseif tag == "SERI" then
        job.series = job.series + 1
        job.entry = tiles[job.tile].series[job.series]
    end
    return tag
end

local encoder = {}
encoder.__index = encoder

local function encodeStep(job, allowance)
    if job.done then
        return true
    end
    local spent = 0
    repeat
        local out = job.out
        if out then
            local at = job.at
            local last = math.min(#out, at + sliceSize(allowance - spent) - 1)
            check(last - at + 1 <= MAX_SIZE - job.size, "file exceeds 1 MB")
            local bytes = sub(out, at, last)
            if job.tag ~= "END " then
                checksum(job, bytes, 1, #bytes)
            end
            local ok, message = job.write(bytes)
            check(ok, message or "could not write debrief", "Write failed")
            job.size, spent = job.size + #bytes, spent + IO_COST + #bytes * BYTE_COST
            if last < #out then
                job.at = last + 1
            elseif job.tag == "END " then
                job.done, job.out = true, nil
                return true
            else
                job.out = nil
            end
        elseif not job.part then
            job.tag = nextSection(job)
            if job.tag == "END " then
                job.out, job.at = pack("<c4I4I4I2I2", "END ", 8, job.size + 16, job.a, job.b), 1
            else
                job.part = { parts = {} }
            end
            spent = spent + WRITE_COST
        else
            local parts = job.part.parts
            local cost, finished = build[job.tag](job, function(bytes)
                parts[#parts + 1] = bytes
            end, allowance - spent)
            spent = spent + cost
            if finished then
                local payload = table.concat(parts)
                job.out, job.at, job.part = pack("<c4I4", job.tag, #payload) .. payload, 1, nil
            end
        end
    until allowance - spent < FLOOR
    return false
end

--- Write a live debrief result through write(bytes), which returns true on
--- success or nil and a message. Each step() does about `allowance`
--- instructions of work and returns true when the file is complete.
function file.encoder(result, write)
    local job = setmetatable({ result = result, write = write, a = 1, b = 0, size = 0, tile = 0, series = 0 }, encoder)
    job.out, job.at = pack("<c4BBI2", MAGIC, VERSION, 0, 0), 1
    return job
end

function encoder:step(allowance)
    return run(self, "Invalid debrief", encodeStep, allowance)
end

-- Decoder: a first pass checks the size and checksum; the second builds the
-- charts, one record or a few columns per unit of work.

local decoder = {}
decoder.__index = decoder

function decoder:fetch(limit)
    local bytes, message = self.read(limit)
    check(not message, message, "Read failed")
    check(bytes == nil or type(bytes) == "string" and #bytes <= limit, "invalid read chunk", "Read failed")
    return bytes or ""
end

-- After the first pass the file length is known, so each fetch asks for
-- exactly the next chunk, and a take (at most CHUNK bytes) fetches at most once.
function decoder:take(size)
    check(size <= self.total - self.size, "truncated file")
    self.size = self.size + size
    local buffer, offset = self.buffer, self.offset
    if offset + size - 1 <= #buffer then
        self.offset = offset + size
        return sub(buffer, offset, offset + size - 1)
    end
    local rest = sub(buffer, offset)
    local want = math.min(CHUNK, self.total - self.fetched)
    self.buffer = self:fetch(want)
    check(#self.buffer == want, "truncated file")
    self.fetched = self.fetched + want
    local count = size - #rest
    self.offset = count + 1
    return rest .. sub(self.buffer, 1, count)
end

--- The next `size` bytes of the current section.
function decoder:bytes(size)
    check(size <= self.left, "truncated section")
    self.left = self.left - size
    return self:take(size)
end

local SIZES = setmetatable({}, {
    __index = function(sizes, format)
        local size = string.packsize(format)
        sizes[format] = size
        return size
    end,
})

function decoder:get(format)
    return unpack(format, self:bytes(SIZES[format]))
end

function decoder:text()
    return self:bytes(self:get("<B"))
end

local function verifyChunk(job, allowance)
    local bytes = job:fetch(sliceSize(allowance))
    if #bytes > 0 then
        check(#bytes <= MAX_SIZE - job.size, "file exceeds 1 MB")
        job.size = job.size + #bytes
        if #job.head < 8 then
            job.head = job.head .. sub(bytes, 1, 8 - #job.head)
            if #job.head == 8 then
                local magic, version, flags, reserved = unpack("<c4BBI2", job.head)
                check(magic == MAGIC, "invalid magic")
                check(version <= VERSION, nil, "Saved by a newer AeroGrid")
                check(version == VERSION and flags == 0 and reserved == 0, "invalid header")
            end
        end
        -- The last 16 bytes are held back: they should be END.
        local data = job.tail .. bytes
        local keep = math.min(16, #data)
        checksum(job, data, 1, #data - keep)
        job.tail = sub(data, -keep)
        return IO_COST + #data * BYTE_COST
    end
    check(#job.head == 8 and #job.tail == 16 and job.size > 24, "truncated file")
    local tag, length, declared, a, b = unpack("<c4I4I4I2I2", job.tail)
    check(tag == "END " and length == 8, "file does not end with END")
    check(declared == job.size and a == job.a and b == job.b, "file length or checksum")
    job.verified = true
    return IO_COST
end

local function verify(job, allowance)
    local cost = verifyChunk(job, allowance)
    if not job.verified then
        return cost
    end
    local ok, message = job.rewind()
    check(ok, message or "could not reread debrief", "Read failed")
    job.total, job.size, job.buffer, job.offset = job.size, 0, "", 1
    job.fetched = 0
    job:take(8)
    return cost
end

local function verifyStep(job, allowance)
    local spent = 0
    repeat
        spent = spent + verifyChunk(job, allowance - spent)
    until job.verified or allowance - spent < FLOOR
    return job.verified or false
end

function file.verifier(read)
    local job = setmetatable({ read = read, a = 1, b = 0, size = 0, head = "", tail = "" }, decoder)
    function job:step(allowance)
        return run(self, "Damaged", verifyStep, allowance)
    end
    return job
end

local parse = {}

function parse.HEAD(job)
    local flight = job:get("<i4")
    local model = job:text()
    local year, mon, day, hour, min, sec, duration, count, level = job:get("<I2BBBBBI4BB")
    check(flight >= -1, "flight number")
    check(dateValid(year, mon, day, hour, min, sec), "flight start")
    -- 32-bit Lua reads values from 2^31 as negative integers.
    check(duration >= 0 and duration <= 2147483647, "flight time")
    check(count <= 12 and LEVELS[level], "tile count or level")
    job.decoded = {
        flight = flight ~= -1 and flight or nil,
        model = model,
        started = year ~= 0 and { year = year, mon = mon, day = day, hour = hour, min = min, sec = sec } or nil,
        duration = duration,
        level = LEVELS[level],
        tiles = {},
        marks = {},
    }
    job.count, job.tile = count, 0
    return READ_COST, true
end

function parse.TILE(job)
    local title = job:text()
    local colSpan, rowSpan, count = job:get("<BBB")
    check(tileSize(colSpan, rowSpan) and count >= 1 and count <= 3, "tile spans or series count")
    job.tile = job.tile + 1
    job.current = { config = { title = title, colSpan = colSpan, rowSpan = rowSpan }, series = {} }
    job.decoded.tiles[job.tile] = job.current
    job.seriesCount, job.series, job.tileWidth = count, 0, nil
    return READ_COST, true
end

function parse.SERI(job)
    local statistic = STATISTICS[job:get("<B")]
    local source, label, unit = job:text(), job:text(), job:text()
    local precision, accent, low, high, valueType = job:get("<BBffB")
    check(statistic and (accent == 0 or ACCENTS[accent]), "statistic or accent")
    check(finite(low) and finite(high) and low <= high, "axis bounds")
    check(valueType == 0 or valueType == 1, "statistic value type")
    local value = job:get(valueType == 0 and "<f" or "<i4")
    local level, flags = job:get("<BB")
    check(finite(value) and LEVELS[level] and flags <= 15, "statistic value, level, or threshold flags")
    local thresholds = {}
    for _, threshold in ipairs(THRESHOLDS) do
        if flags & threshold[2] ~= 0 then
            local value = job:get("<f")
            check(finite(value), threshold[1] .. " threshold")
            thresholds[threshold[1]] = value
        end
    end
    -- F4 rounding keeps a line's threshold within the axis, perhaps on an end.
    for _, threshold in ipairs(THRESHOLDS) do
        if flags & threshold[3] ~= 0 then
            local value = thresholds[threshold[1]]
            check(value and value >= low and value <= high, threshold[1] .. " line outside the axis")
            thresholds[threshold[1] .. "Position"] = job:get("<I2")
        end
    end
    local minimum, maximum = job:get("<ff")
    check(finite(minimum) and finite(maximum) and minimum <= maximum, "recorded bounds")
    job.series = job.series + 1
    job.entry = {
        config = { statistic = statistic, source = source, label = label, accent = ACCENTS[accent] },
        unit = unit,
        precision = precision ~= 255 and precision or nil,
        axis = { low, high },
        value = value,
        level = LEVELS[level],
        thresholds = flags ~= 0 and thresholds or nil,
    }
    job.current.series[job.series] = job.entry
    job.minimum, job.maximum, job.width = minimum, maximum, nil
    return READ_COST * 2, true
end

function parse.COLS(job, allowance)
    local part = job.part
    if not part.cursor then
        local width = job:get("<I2")
        if job.extra then
            check(width > job.width and width <= MAX_COLUMNS, "further resolution width")
        else
            check(width >= 1 and width <= SHOWN, "column count")
            check(not job.tileWidth or width == job.tileWidth, "series widths differ")
        end
        -- A further resolution is checked like the first, then discarded.
        job.target = columns.new(width, nil, nil, { passive = true })
        if not job.extra then
            job.tileWidth, job.entry.columns = width, job.target
            job.target.minimum, job.target.maximum = job.minimum, job.maximum
        end
        job.width, part.cursor = width, 0
        return READ_COST, job.left == 0
    end
    local target, width, bucket, spent = job.target, job.width, part.cursor, 0
    while job.left > 0 and affords(spent, COLUMN_COST, allowance) do
        local flag = job:get("<B")
        local kind = KINDS[flag & 7]
        check(kind and flag <= 31 and (kind == "data" or flag <= 4), "column kind or flags")
        local count, low, high, from
        if kind == "data" then
            -- One read per record: bit 3 adds the incoming value, bit 4 drops the high.
            local fields = flag >> 3 & 3
            count = 1
            if fields == 0 then
                low, high = job:get("<I2I2")
            elseif fields == 1 then
                low, high, from = job:get("<I2I2I2")
            elseif fields == 2 then
                low = job:get("<I2")
                high = low
            else
                low, from = job:get("<I2I2")
                high = low
            end
            check(low <= high, "data column bounds")
        elseif kind == "hold" then
            low, count = job:get("<I2I2")
        else
            count = job:get("<I2")
        end
        check(count >= 1 and count <= width - bucket, "column run")
        target:restoreColumn(bucket, kind, count, low, high, from)
        bucket, spent = bucket + count, spent + COLUMN_COST
    end
    part.cursor = bucket
    return spent, job.left == 0
end

function parse.LEVL(job, allowance)
    local part = job.part
    if not part.levels then
        part.levels = {}
        if not job.extra then
            job.entry.levels = part.levels
        end
    end
    local levels, spent = part.levels, 0
    while (part.run or job.left > 0) and affords(spent, READ_COST, allowance) do
        local run = part.run
        if run then
            local last = math.min(run[2], run[1] + math.max(0, allowance - spent) // LEVEL_COST)
            for slot = run[1], last do
                check(not levels[slot], "overlapping level runs")
                levels[slot] = run[3]
            end
            spent = spent + (last - run[1] + 1) * LEVEL_COST
            run[1] = last + 1
            if run[1] > run[2] then
                part.run = nil
            end
        else
            local first, count, level = job:get("<I2I2B")
            check(count >= 1 and count <= job.width - first and (level == 1 or level == 2), "level run")
            part.run, spent = { first + 1, first + count, level }, spent + READ_COST
        end
    end
    return spent, not part.run and job.left == 0
end

--- Start a U2 count of fixed-size records: whether there are none.
local function readCount(job, limit, size, label)
    local count = job:get("<I2")
    check(count <= limit and job.left == count * size, label)
    job.part.cursor, job.part.previous = 0, -1
    return count == 0
end

function parse.SEAM(job, allowance)
    local target, part = job.target, job.part
    if not part.cursor then
        return READ_COST, readCount(job, job.width, 8, "seam count")
    end
    local kinds, widths, spent = target.kinds, target.widths, 0
    while (part.scan or job.left > 0) and affords(spent, READ_COST, allowance) do
        local scan = part.scan
        if scan then
            -- A connector crosses a pause and no data: slots strictly between its ends.
            local slot = scan[1]
            local stop = math.min(scan[2], slot + math.max(0, allowance - spent) // SLOT_COST)
            spent = spent + (stop - slot + 1) * SLOT_COST
            while slot <= stop do
                local kind = kinds[slot]
                if kind then
                    check(kind ~= "data", "connector crosses data")
                    scan[3] = scan[3] or kind == "pause"
                    slot = slot + widths[slot]
                else
                    slot = slot + 1
                end
            end
            scan[1] = slot
            if slot > scan[2] then
                check(scan[3], "connector without a pause")
                part.scan = nil
            end
        else
            local first, before, last, after = job:get("<I2I2I2I2")
            check(first >= part.previous and last > first and last < job.width, "seam columns")
            check(kinds[first + 1] == "data" and kinds[last + 1] == "data", "seam endpoints")
            part.cursor, part.previous = part.cursor + 1, last
            if not job.extra then
                target:seamConnectors()[part.cursor] = { first, before, last, after }
            end
            part.scan, spent = { first + 2, last, false }, spent + READ_COST
        end
    end
    return spent, not part.scan and job.left == 0
end

function parse.MARK(job, allowance)
    local part = job.part
    if not part.cursor then
        part.keys, part.seen = {}, {}
        return READ_COST, readCount(job, job.width * 2, 3, "marker count")
    end
    local spent = 0
    while job.left > 0 and affords(spent, READ_COST, allowance) do
        local bucket, kind = job:get("<I2B")
        check(bucket >= part.previous and bucket < job.width and kind <= 1, "marker column or kind")
        local key = kind == 1 and -(bucket + 1) or bucket + 1
        check(not part.seen[key], "repeated marker")
        part.cursor = part.cursor + 1
        part.keys[part.cursor], part.seen[key], part.previous = key, true, bucket
        spent = spent + READ_COST
    end
    return spent, job.left == 0
end

--- Start the section whose 8-byte header comes next, in the spec's order.
local function openSection(job)
    local tag, length = unpack("<c4I4", job:take(8))
    check(length >= 0 and length <= job.total - job.size, "section length exceeds file")
    job.left = length
    if not parse[tag] and tag ~= "END " then
        job.skipping = true
        return
    end
    local after = job.tag
    job.tag, job.part = tag, {}
    if tag == "COLS" and after == "MARK" then
        job.extra = true
        return
    end
    local want = successor(after, job.series == job.seriesCount, after and job.tile >= job.count)
    check(tag == want, "expected " .. want)
    if tag == "SERI" or tag == "TILE" then
        job.extra = false
    elseif tag == "END " then
        check(length == 8 and job.size + 8 == job.total, "END before the end of the file")
        job.finished = true
    end
end

local function decodeStep(job, allowance)
    if job.finished then
        return job.decoded
    end
    local spent = 0
    repeat
        if not job.verified then
            spent = spent + verify(job, allowance - spent)
        elseif job.skipping then
            local size = math.min(job.left, CHUNK)
            job:take(size)
            job.left, spent = job.left - size, spent + IO_COST
            job.skipping = job.left > 0 or nil
        elseif job.open then
            local cost, finished = parse[job.tag](job, allowance - spent)
            spent = spent + cost
            if finished then
                check(job.left == 0, "unexpected section payload")
                if job.tag == "MARK" and not job.extra then
                    local marks = job.decoded.marks
                    marks[job.width] = marks[job.width] or job.part.keys
                end
                job.open = nil
            end
        else
            openSection(job)
            if job.finished then
                return job.decoded
            end
            job.open, spent = not job.skipping, spent + READ_COST
        end
    until allowance - spent < FLOOR
    return false
end

--- Read a debrief file through read(limit), which returns up to `limit`
--- bytes ("" or nil at the end), and rewind(), which restarts reading from
--- the first byte and returns true. After rewind, each read must return
--- exactly `limit` bytes; a short read is a truncated file. Either may return nil and a message.
--- Each step() does about `allowance` instructions of work and returns the
--- result when done, false while working, or nil, reason and detail.
function file.decoder(read, rewind)
    return setmetatable(
        { read = read, rewind = rewind, a = 1, b = 0, size = 0, total = MAX_SIZE, head = "", tail = "" },
        decoder
    )
end

function decoder:step(allowance)
    return run(self, "Damaged", decodeStep, allowance)
end

--- Bytes that always hold the file header and a whole HEAD section.
file.HEADER_SIZE = 8 + 8 + 4 + 1 + 255 + 7 + 4 + 2

--- The flight number, model, start, duration and level from the first bytes
--- of a file (up to HEADER_SIZE), or nil and the reason it can't be shown.
function file.header(bytes)
    local job = setmetatable({ total = #bytes, size = 0, buffer = bytes, offset = 1, fetched = #bytes }, decoder)
    return run(job, "Damaged", function()
        local magic, version, flags, reserved = unpack("<c4BBI2", job:take(8))
        check(magic == MAGIC, "invalid magic")
        check(version <= VERSION, nil, "Saved by a newer AeroGrid")
        check(version == VERSION and flags == 0 and reserved == 0, "invalid header")
        local tag, length = unpack("<c4I4", job:take(8))
        check(tag == "HEAD" and length <= job.total - job.size, "missing HEAD")
        job.left = length
        parse.HEAD(job)
        check(job.left == 0, "unexpected section payload")
        local decoded = job.decoded
        decoded.tiles, decoded.marks = nil, nil
        return decoded
    end)
end

return file
