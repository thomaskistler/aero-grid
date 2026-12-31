-- SPDX-License-Identifier: GPL-2.0-only

-- 18 auto steps reach 512 minutes, keeping tick-times-pixel products within int32.
local columns = { BREAK_WIDTH = 24, AUTO_STEPS = 18, APPEND_LIMIT = 10 }
columns.__index = columns
local consumer = {}
consumer.__index = consumer

--- Auto windows in minutes: 1, 2, 3, 4, 6, 8, 12, 16, 24, 32, ...
function columns.autoMinutes(step)
    if step <= 4 then
        return step
    end
    return (step % 2 == 1 and 3 or 4) << ((step - 3) // 2)
end

--- Fine columns at level k last 2^k minutes divided by the plot width, so every
--- auto window is a whole number (1 to 4) of fine columns per plot column.
function columns.autoLevel(step)
    return step <= 4 and 0 or (step - 3) // 2
end

--- Pause gaps narrow as the auto window grows.
function columns.autoGap(step)
    return math.max(4, columns.BREAK_WIDTH // columns.autoMinutes(step))
end

--- Smallest auto step whose window still has room after `elapsed` ticks.
function columns.autoStep(elapsed)
    local step = 1
    while step < columns.AUTO_STEPS and columns.autoMinutes(step) * 6000 <= (elapsed or 0) + 100 do
        step = step + 1
    end
    return step
end

--- Whether the auto window at `step` overflows a `width` pixel plot holding
--- `elapsed` ticks and `gaps` pause gaps; the Chart panel then moves to the
--- next step. The product is taken only within the window, as autoFit uses it.
function columns.autoOverflows(step, width, elapsed, gaps)
    local window = columns.autoMinutes(step) * 6000
    return elapsed >= window or elapsed * width // window + gaps * columns.autoGap(step) >= width
end

--- The smallest auto step whose plot holds `elapsed` ticks and `gaps` pause
--- gaps. A live Chart panel may sit higher: its step also depends on its
--- history, such as the headroom autoStep leaves when it restarts.
function columns.autoFit(width, elapsed, gaps)
    local step = 1
    while step < columns.AUTO_STEPS and columns.autoOverflows(step, width, elapsed, gaps) do
        step = step + 1
    end
    return step
end

--- `offset` (whole pixels) and `start` (ticks) place a slid window; pauses before
--- `start` take no space.
---@param options? { breakWidth?: integer, pixels?: integer, passive?: boolean, offset?: integer, start?: integer }
function columns.new(width, window, recording, options)
    assert(type(width) == "number" and width >= 1 and width % 1 == 0, "columns require an integer width")
    assert(window == nil or type(window) == "number" and window > 0, "invalid column window")
    options = options or {}
    local self = setmetatable({
        width = width,
        window = window or 6000,
        recording = recording,
        pixels = options.pixels or width,
        breakWidth = options.breakWidth or columns.BREAK_WIDTH,
        passive = options.passive == true,
        offset = options.offset or 0,
        start = options.start or 0,
        gapBase = 0,
    }, columns)
    self:reset()
    if self.start > 0 then
        self.gapBase = self:gapCount(self.start)
    end
    return self
end

--- Off-screen store for auto windows: fine columns at `level`, four plot widths
--- long plus room for pause columns, without native paint tracking.
function columns.fine(width, level, recording)
    local store = columns.new(width * 4 + width // 4 + 8, 6000 << level, recording, {
        breakWidth = 1,
        pixels = width,
        passive = true,
    })
    store.level = level
    return store
end

function columns:reset()
    self.kinds, self.low, self.high, self.ends = {}, {}, {}, {}
    self.froms, self.widths, self.starts, self.counts = {}, {}, {}, {}
    self.seams, self.breaks = {}, {}
    self.dirtyColumns, self.dirtyList = {}, {}
    self.breakFirst, self.breakLast, self.breakColumn = 1, 0, nil
    self.at, self.bucket, self.value, self.missing, self.last = nil, nil, nil, nil, nil
    self.cursor, self.breakSource, self.overflowed = nil, nil, nil
    self.minimum, self.maximum = nil, nil
    self.gapAt, self.gapRevision = nil, nil
    self.revision = (self.revision or 0) + 1
    self.historyRevision = nil
end

function columns:gapCount(at, before)
    if not self.recording then
        return 0
    end
    local session = self.recording.session
    before = before == true
    if self.gapAt == at and self.gapBefore == before and self.gapRevision == session.resumeRevision then
        return self.gapValue
    end
    local low, high = session.resumeFirst or 1, session.resumeLast or 0
    while low <= high do
        local middle = (low + high) // 2
        local stamp = self.recording.history:recordingBreak(session, middle)
        assert(stamp ~= nil, "recording seam unavailable")
        if stamp < at or stamp == at and not before then
            low = middle + 1
        else
            high = middle - 1
        end
    end
    self.gapAt, self.gapBefore, self.gapRevision, self.gapValue = at, before, session.resumeRevision, high
    return high
end

function columns:pixel(at, before)
    return at * self.pixels / self.window - self.offset + (self:gapCount(at, before) - self.gapBase) * self.breakWidth
end

--- Column a sample falls in; integer division keeps fine and plot columns
--- aligned on float32 radios.
function columns:bucketOf(at, gaps)
    return ((math.tointeger(at) or at) * self.pixels) // self.window
        - self.offset
        + (gaps - self.gapBase) * self.breakWidth
end

--- Marker key of a boundary `pixel` columns into a `width` pixel plot: its
--- column from 1, negative for a disarm (`armed == false`). Outside the plot
--- it is nil; with `clamp`, a boundary inside the plot that rounds one column
--- past its right edge keeps the last column. Without `width` it is never
--- filtered. A disarm is placed with `pixel(at, true)`, before a pause gap.
function columns.markerKey(pixel, width, armed, clamp)
    local column = math.floor(pixel + 0.5) + 1
    if clamp and pixel < width and column == width + 1 then
        column = width
    end
    if width and (column < 1 or column > width) then
        return nil
    end
    return armed == false and -column or column
end

--- Add a boundary's marker key to `pass` ({ marked, markerColumns }), at most
--- once per kind and column. Returns the key when it is new.
function columns.mark(pass, pixel, width, armed, clamp)
    local key = columns.markerKey(pixel, width, armed, clamp)
    if key and not pass.marked[key] then
        pass.marked[key] = true
        pass.markerColumns[#pass.markerColumns + 1] = key
        return key
    end
end

function columns:seamConnectors()
    return self.seams
end

--- Breaks are kept in time order, at most one per marker column, so storage
--- stays within the plot width however dense the dropouts.
function columns:breakAt(at)
    local pixel = self:pixel(at)
    -- Markers round to the nearest column.
    local column = math.floor(pixel + 0.5)
    if pixel < 0 or pixel >= self.width or column == self.breakColumn then
        return
    end
    self.breakLast, self.breakColumn = self.breakLast + 1, column
    self.breaks[self.breakLast] = at
end

local function mark(self, slot)
    if not self.passive and not self.dirtyColumns[slot] then
        self.dirtyColumns[slot] = true
        self.dirtyList[#self.dirtyList + 1] = slot
    end
end

local function place(self, bucket, kind, value, from, width)
    local slot = bucket + 1
    self.kinds[slot], self.low[slot], self.high[slot], self.ends[slot] = kind, value, value, value
    self.froms[slot], self.widths[slot] = from, width
    mark(self, slot)
end

function columns:restoreColumn(bucket, kind, width, low, high, from)
    if kind ~= "empty" then
        place(self, bucket, kind, low, from, width)
        self.high[bucket + 1] = high or low
        self.last = bucket + width - 1
    end
end

--- Every touched pixel column has one kind: "data" (min, max, end and the
--- incoming value it connects from), "hold" (the previous value carried across
--- skipped columns), "missing" or "pause" (a gap before resumed data).
--- `low == nil` records a missing reading; `start` is the first resumed value.
local function put(self, bucket, low, high, finish, connected, start, gaps)
    if bucket < 0 or bucket >= self.width then
        return
    end
    local slot = bucket + 1
    local kind = self.kinds[slot]
    if low == nil then
        if kind == nil then
            place(self, bucket, "missing", nil, nil, 1)
            self.counts[slot] = gaps
        end
    elseif kind == "data" then
        -- One pixel cannot show an interruption, so the column keeps its incoming value.
        self.low[slot], self.high[slot] = math.min(self.low[slot], low), math.max(self.high[slot], high)
        self.minimum, self.maximum = math.min(self.minimum, low), math.max(self.maximum, high)
        self.ends[slot] = finish
        mark(self, slot)
    else
        local previous = self.bucket
        local from = connected and not self.missing and self.value or nil
        if start ~= nil then
            local first = math.max(bucket - self.breakWidth, self.last and self.last + 1 or 0)
            if first < bucket then
                place(self, first, "pause", nil, nil, bucket - first)
            end
            -- Narrow auto gaps fit more pauses; keep the fixed-gap connector bound.
            if not self.missing and previous and self.value ~= nil and #self.seams < self.width // 48 then
                self.seams[#self.seams + 1] = { previous, self.value, bucket, start }
            end
        elseif from ~= nil and bucket - previous > 1 then
            place(self, previous + 1, "hold", from, nil, bucket - previous - 1)
        end
        place(self, bucket, "data", low, from, 1)
        self.high[slot], self.ends[slot] = high, finish
        -- Drawn extremes decide automatic vertical bounds.
        self.minimum = self.minimum and math.min(self.minimum, low) or low
        self.maximum = self.maximum and math.max(self.maximum, high) or high
        self.starts[slot], self.counts[slot] = start, gaps
    end
    self.last = math.max(self.last or bucket, bucket)
    self.missing = low == nil
    if low ~= nil then
        self.bucket, self.value = bucket, finish
    end
end

function columns:sample(at, value, broken, resumed, gapCount)
    assert(type(at) == "number" and at >= 0 and at % 1 == 0, "invalid column timestamp")
    assert(not self.at or at >= self.at, "column time moved backwards; reset required")
    assert(
        value == nil or type(value) == "number" and value == value and math.abs(value) < math.huge,
        "invalid reading"
    )
    self:record(at, value, broken, resumed, gapCount or self:gapCount(at))
end

--- Sample already validated by `columns:sample` (the fine store mirrors the plot).
function columns:record(at, value, broken, resumed, gaps)
    self.revision = self.revision + 1
    local bucket = self:bucketOf(at, gaps)
    if bucket >= self.width then
        self.overflowed = true
    end
    put(self, bucket, value, value, value, not (broken or resumed), resumed and value or nil, gaps)
    self.at = at
end

--- Merge source columns up to `through` (0-based), `factor` source columns per
--- column. Source columns must be complete; pause and hold columns are rebuilt.
function columns:absorb(source, factor, through, allowance)
    local cursor, used = self.cursor or 0, 0
    while cursor <= through and used < allowance do
        local slot = cursor + 1
        local kind = source.kinds[slot]
        if kind == "data" or kind == "missing" then
            local gaps = source.counts[slot]
            local time = cursor - (gaps - source.gapBase) * source.breakWidth + source.offset
            local bucket = time // factor - self.offset + (gaps - self.gapBase) * self.breakWidth
            if bucket >= self.width then
                self.overflowed = true
            end
            if kind == "data" then
                put(
                    self,
                    bucket,
                    source.low[slot],
                    source.high[slot],
                    source.ends[slot],
                    source.froms[slot] ~= nil,
                    source.starts[slot],
                    gaps
                )
            else
                put(self, bucket, nil, nil, nil, false, nil, gaps)
            end
            used = used + 100
        else
            used = used + 12
        end
        cursor = cursor + 1
    end
    self.cursor = cursor
    local index = self.breakSource or source.breakFirst
    while index <= source.breakLast and used + 40 <= allowance do
        self:breakAt(source.breaks[index])
        index, used = index + 1, used + 40
    end
    self.breakSource = index
    local complete = cursor > through and index > source.breakLast
    if complete then
        self.at = source.at
    end
    return complete, used
end

function columns:summary(bucket)
    local slot = bucket + 1
    local kind = self.kinds[slot]
    if not kind then
        return nil
    end
    return {
        kind = kind,
        min = self.low[slot],
        max = self.high[slot],
        ["end"] = self.ends[slot],
        width = self.widths[slot],
        from = self.froms[slot],
    }
end

--- Live column consumer. With `options.auto` it starts at the auto step that
--- fits `options.elapsed` and also records a fine store for later steps.
function columns.attach(history, feed, width, options)
    options = options or {}
    local readonly = options.preview == true or not history.observeSamples
    local self = setmetatable({
        history = history,
        feed = feed,
        width = width,
        window = options.window or 6000,
        breakWidth = options.breakWidth,
        recording = options.recording,
        auto = options.auto == true and not readonly,
        slide = options.slide == true and options.auto ~= true and not readonly,
        startedAt = 0,
        readonly = readonly,
        resets = 0,
    }, consumer)
    self:restart(options.elapsed)
    if not self.readonly then
        history:observeSamples(feed, self)
    end
    return self
end

--- Pixels a fixed window slides: a whole-pixel minute keeps the slid columns
--- an exact shift of the visible ones.
function columns.slideShift(map)
    return math.max(1, (6000 * map.pixels + map.window // 2) // map.window)
end

--- An empty sliding map placed where continuous sliding would have put it at
--- `at`: the first whole number of one-minute slides that shows `at`. Pauses
--- can crowd a short window; it never starts after `at`.
local function placed(self, at)
    local map = columns.new(self.width, self.window, self.recording, { breakWidth = self.breakWidth })
    local shift = columns.slideShift(map)
    local slides = math.max(0, ((math.tointeger(at) or at) * map.pixels // map.window - map.width) // shift + 1)
    while true do
        if slides > 0 then
            local offset = slides * shift
            map = columns.new(self.width, self.window, self.recording, {
                breakWidth = self.breakWidth,
                offset = offset,
                start = offset * map.window // map.pixels,
            })
        end
        -- Pauses since the window start take room too.
        if map:bucketOf(at, map:gapCount(at)) < map.width or (slides + 1) * shift * map.window // map.pixels > at then
            return map
        end
        slides = slides + 1
    end
end

function consumer:restart(elapsed)
    if self.auto then
        self.step = columns.autoStep(elapsed)
        self.window, self.breakWidth = columns.autoMinutes(self.step) * 6000, columns.autoGap(self.step)
        self.fine = columns.fine(self.width, columns.autoLevel(self.step), self.recording)
    end
    if self.slide and (elapsed or 0) > 0 then
        self.map = placed(self, elapsed)
    else
        self.map = columns.new(self.width, self.window, self.recording, { breakWidth = self.breakWidth })
    end
    self.map.historyRevision = self.feed.plotRevision
    self.hadValue, self.tail, self.pending = false, nil, {}
    self.resets = self.resets + 1
end

--- Show a prepared map for the next auto step; live samples continue in it.
function consumer:adopt(map, step)
    map.historyRevision = self.map.historyRevision
    self.map, self.step, self.window, self.breakWidth = map, step, map.window, map.breakWidth
end

function consumer:sample(at, value, broken, resumed)
    local sample = { at, value, broken, resumed, self.feed.plotRevision, self.map:gapCount(at) }
    if not self.auto and not self.slide and self.map:pixel(at) >= self.map.width then
        self.tail = sample
    else
        self.pending[#self.pending + 1] = sample
    end
end

--- Take at most `limit` queued samples (default APPEND_LIMIT).
--- Returns the number of queued samples taken.
function consumer:append(limit)
    if self.readonly then
        self.map.historyRevision = self.feed.plotRevision
    end
    if self.tail then
        self.pending[#self.pending + 1], self.tail = self.tail, nil
    end
    local fine = self.fine
    local pending = self.pending
    -- A bounded batch per append keeps a backlog from overrunning one callback.
    local count = 0
    local cap = math.min(#pending, limit and math.min(limit, columns.APPEND_LIMIT) or columns.APPEND_LIMIT)
    while count < cap do
        local sample = pending[count + 1]
        local at, value, broken, resumed = sample[1], sample[2], sample[3], sample[4]
        if self.slide and self.map:bucketOf(at, sample[6]) >= self.map.width then
            local moved = self.map.last == nil and placed(self, at)
            if not moved or moved.offset == self.map.offset then
                -- A full sliding plot keeps later samples for the slid window.
                self.map.overflowed = true
                break
            end
            -- Nothing is drawn yet, so the window moves to the sample at once.
            moved.historyRevision = self.map.historyRevision
            self.map = moved
            self.resets = self.resets + 1
        end
        count = count + 1
        -- A full auto plot cannot show later samples; only the fine store needs them.
        if not (fine and self.map.overflowed) then
            self.map:sample(at, value, broken, resumed, sample[6])
        end
        if fine then
            fine:record(at, value, broken, resumed, sample[6])
        end
        self.map.historyRevision = sample[5]
        if broken and not resumed and value ~= nil and self.hadValue then
            self.map:breakAt(at)
            if fine then
                fine:breakAt(at)
            end
        end
        self.hadValue = self.hadValue or value ~= nil
    end
    table.move(pending, count + 1, #pending + count, 1)
    return count
end

--- A new recording starts at zero; the reset count tells a layer being
--- prepared for the old one to start over.
function consumer:reset()
    self:restart(0)
end

function consumer:resize(width)
    self.width = width
    self:restart(self.recording and self.recording.session and self.recording.session.elapsed)
end

function consumer:destroy()
    if self.history and not self.readonly then
        self.history:unobserveSamples(self.feed, self)
    end
    self.history, self.feed, self.map, self.fine, self.pending, self.tail = nil, nil, nil, nil, nil, nil
end

return columns
