-- SPDX-License-Identifier: GPL-2.0-only

-- Conservative Lua instructions for append work, measured on the test runtime:
-- per series visited, per queued sample taken, and per column drawn.
local renderer = { PAINT_LIMIT = 10, SERIES_COST = 200, SAMPLE_COST = 300, PAINT_COST = 125 }
renderer.__index = renderer

function renderer.new(context)
    local self = setmetatable({
        context = context,
        width = context.area.w // 1,
        objects = {},
        visible = {},
        seriesRoots = {},
        published = {},
    }, renderer)
    self.root = lvgl.box(context.plotRoot, { x = 0, y = 0, w = context.rect.w, h = context.rect.h })
    for series = 1, #context.series do
        self.seriesRoots[series] = lvgl.box(self.root, { x = 0, y = 0, w = context.rect.w, h = context.rect.h })
    end
    return self
end

function renderer:destroy()
    lvgl.hide(self.root)
    self.root:clear()
end

-- Pause connectors are one faint solid line in the series color.
renderer.CONNECTOR_OPACITY = 128

--- End points of a pause connector, `seam` being { column, value, column,
--- value } from `columns:seamConnectors`, in a plot `area` from `low` to `high`.
function renderer.connectorPoints(area, low, high, seam)
    local function y(value)
        local fraction = math.max(0, math.min(1, (value - low) / (high - low)))
        return area.y + math.floor((1 - fraction) * area.h + 0.5)
    end
    return {
        { area.x + math.floor(seam[1] + 0.5), y(seam[2]) },
        { area.x + math.floor(seam[3] + 0.5), y(seam[4]) },
    }
end

--- Points of the triangle on the bottom axis at plot column `column` (from 1):
--- upward for arming, downward for disarming. Past `footerLeft` it stays
--- above `footerTop`.
function renderer.triangle(area, column, armed, footerLeft, footerTop)
    local half = math.min(3, area.w // 2)
    local x = math.max(area.x + half, math.min(area.x + area.w - half, area.x + column - 1))
    local bottom = area.y + area.h
    local height = math.min(5, area.h)
    if footerLeft and x + half > footerLeft then
        bottom = math.max(area.y + height, math.min(bottom, footerTop - 1))
    end
    local base, tip = bottom, bottom - height
    if not armed then
        base, tip = tip, base
    end
    return { { x - half, base }, { x + half, base }, { x, tip } }
end

--- Data columns span their incoming value too, so adjacent columns join without
--- line objects; a hold is one rectangle across skipped columns at the held value.
--- Per-series drawing constants, read once per batch rather than per column.
local function style(self, series)
    local context = self.context
    local item, area = context.series[series], context.area
    return {
        low = item.low,
        scale = area.h / (item.high - item.low),
        top = area.y,
        bottom = area.y + area.h,
        x = area.x - 1,
        color = item.color,
    }
end

local function paintColumn(self, map, series, slot, look)
    local index = (series - 1) * self.width + slot
    local kind = map.kinds[slot]
    if kind == "data" or kind == "hold" then
        local low, high, from = map.low[slot], map.high[slot], map.froms[slot]
        if from then
            low, high = math.min(low, from), math.max(high, from)
        end
        local bottom = look.bottom
        local top = math.max(look.top, math.min(bottom, (bottom - (high - look.low) * look.scale + 0.5) // 1))
        local last = math.max(look.top, math.min(bottom, (bottom - (low - look.low) * look.scale + 0.5) // 1))
        local changes = { x = look.x + slot, y = top, w = map.widths[slot], h = last - top + 1 }
        local object = self.objects[index]
        if object then
            object:set(changes)
            if not self.visible[index] then
                lvgl.show(object)
            end
        else
            changes.color, changes.filled, changes.thickness = look.color, true, 0
            self.objects[index] = lvgl.rectangle(self.seriesRoots[series], changes)
        end
        self.visible[index] = true
    elseif self.visible[index] then
        lvgl.hide(self.objects[index])
        self.visible[index] = nil
    end
end

local function publish(self, series, map)
    local context, item = self.context, self.context.series[series]
    local published = self.published[series] or {}
    published.map, published.at = map, map.at
    published.revision, published.historyRevision = map.revision, map.historyRevision
    published.geometry, published.low, published.high = context.geometryVersion, item.low, item.high
    published.connectors = map:seamConnectors()
    self.published[series] = published
    item.drawnRevision, item.drawnVersion = map.historyRevision, context.version
end

--- Append new samples and draw changed columns; `deferPaint` keeps them pending
--- for a layer about to replace this one.
--- With an instruction `allowance`, only the series, samples and columns that fit
--- are visited, and the next call resumes with the first series left out.
---@return integer appended Queued samples taken across all series.
---@return integer painted Columns drawn across all series.
---@return integer used Estimated Lua instructions spent.
function renderer:append(deferPaint, allowance)
    local context = self.context
    local owners = context.columnConsumers
    local appended, painted, used = 0, 0, 0
    local first = allowance and self.nextSeries or 1
    local each = renderer.SAMPLE_COST + (deferPaint and 0 or renderer.PAINT_COST)
    for offset = 0, #owners - 1 do
        local series = (first + offset - 1) % #owners + 1
        local owner = owners[series]
        local sampleLimit
        if allowance then
            local room = allowance - used - renderer.SERIES_COST
            if room < each then
                self.nextSeries = series
                return appended, painted, used
            end
            sampleLimit = room // each
        end
        local taken = owner:append(sampleLimit)
        appended, used = appended + taken, used + renderer.SERIES_COST + taken * renderer.SAMPLE_COST
        local map = owner.map
        if context.checkRange then
            -- Lets the chart seed or grow automatic bounds before columns are drawn.
            context.checkRange(context, series, map)
        end
        local look = not deferPaint and map.dirtyList[1] and style(self, series)
        if look then
            -- A bounded batch per append; any backlog is drawn on later appends.
            local list = map.dirtyList
            local count = math.min(#list, renderer.PAINT_LIMIT)
            if allowance then
                count = math.max(0, math.min(count, (allowance - used) // renderer.PAINT_COST))
            end
            for index = 1, count do
                local slot = list[index]
                paintColumn(self, map, series, slot, look)
                map.dirtyColumns[slot] = nil
            end
            table.move(list, count + 1, #list + count, 1)
            painted, used = painted + count, used + count * renderer.PAINT_COST
        end
        publish(self, series, map)
    end
    self.nextSeries = first
    return appended, painted, used
end

--- Paint at most `limit` pending columns of maps filled without live samples,
--- starting with series `first` so no series waits behind the others.
---@return integer painted
---@return boolean complete
function renderer:paint(limit, first)
    local owners = self.context.columnConsumers
    local painted, complete = 0, true
    for offset = 0, #owners - 1 do
        local series = ((first or 1) + offset - 1) % #owners + 1
        local map = owners[series].map
        local list, count = map.dirtyList, #map.dirtyList
        local look = count > 0 and painted < limit and style(self, series)
        while count > 0 and painted < limit do
            local slot = list[count]
            list[count], map.dirtyColumns[slot] = nil, nil
            paintColumn(self, map, series, slot, look)
            count, painted = count - 1, painted + 1
        end
        publish(self, series, map)
        complete = complete and count == 0
    end
    return painted, complete
end

--- Paint completed columns of shared maps in slot order at this layer's scale,
--- at most `limit` per call; `final` also paints each map's newest column.
---@return integer painted
---@return boolean complete
function renderer:paintSlots(limit, first, final)
    local owners = self.context.columnConsumers
    local painted, complete = 0, true
    for offset = 0, #owners - 1 do
        local series = ((first or 1) + offset - 1) % #owners + 1
        local owner = owners[series]
        local map = owner.map
        local through = (map.last or -1) + (final and 1 or 0)
        local slot = owner.next or 1
        local look = slot <= through and painted < limit and style(self, series)
        while slot <= through and painted < limit do
            paintColumn(self, map, series, slot, look)
            slot, painted = slot + 1, painted + 1
        end
        owner.next = slot
        publish(self, series, map)
        complete = complete and slot > through
    end
    return painted, complete
end

--- Draw the first `count` points. LVGL copies them (lua_rawlen points), so
--- the pooled pairs are free again once this returns.
local function drawTrace(parent, pool, count, color)
    local points = pool.points
    for index = count + 1, pool.filled do
        points[index] = nil
    end
    -- Entries past `count` were cleared here or never set since.
    pool.filled = count
    if count == 1 then
        local point = points[1]
        lvgl.rectangle(parent, { x = point[1], y = point[2], w = 1, h = 1, color = color, filled = true })
    elseif count > 1 then
        lvgl.line(parent, { pts = points, color = color, thickness = 1 })
    end
end

--- Drop the shared trace points once a view's traces are all drawn.
function renderer.releaseTraces()
    renderer.tracePool = nil
end

--- Static debrief traces need not allocate a mutable LVGL object per column.
--- Batch adjacent spans into one line, breaking it wherever the plot has a gap.
--- Points come from a shared pool, as each pair would otherwise be garbage
--- as soon as LVGL has copied it.
function renderer:paintTraces(limit)
    local owners = self.context.columnConsumers
    local series, painted = self.traceSeries or 1, 0
    local pool = renderer.tracePool
    if not pool then
        pool = { spare = {}, points = {}, filled = 0 }
        renderer.tracePool = pool
    end
    local spare, points = pool.spare, pool.points
    while series <= #owners and painted < limit do
        local owner = owners[series]
        local map, slot = owner.map, owner.next or 1
        local through = (map.last or -1) + 1
        local look, count, previous = style(self, series), 0, nil
        while slot <= through and painted < limit do
            local kind = map.kinds[slot]
            if kind == "data" or kind == "hold" then
                local x, width = look.x + slot, map.widths[slot]
                local low, high, from = map.low[slot], map.high[slot], map.froms[slot]
                if from then
                    low, high = math.min(low, from), math.max(high, from)
                end
                local bottom = look.bottom
                local top = math.max(look.top, math.min(bottom, (bottom - (high - look.low) * look.scale + 0.5) // 1))
                local last = math.max(look.top, math.min(bottom, (bottom - (low - look.low) * look.scale + 0.5) // 1))
                if previous and x ~= previous[1] + 1 then
                    drawTrace(self.seriesRoots[series], pool, count, look.color)
                    count, previous = 0, nil
                end
                if previous and math.abs(previous[2] - last) < math.abs(previous[2] - top) then
                    top, last = last, top
                end
                count = count + 1
                previous = spare[count]
                if previous then
                    previous[1], previous[2] = x, top
                else
                    previous = { x, top }
                    spare[count] = previous
                end
                points[count] = previous
                if width > 1 or last ~= top then
                    count = count + 1
                    previous = spare[count]
                    if previous then
                        previous[1], previous[2] = x + width - 1, last
                    else
                        previous = { x + width - 1, last }
                        spare[count] = previous
                    end
                    points[count] = previous
                end
            end
            slot, painted = slot + 1, painted + 1
        end
        drawTrace(self.seriesRoots[series], pool, count, look.color)
        owner.next = slot
        if slot > through then
            series = series + 1
        end
    end
    self.traceSeries = series
    return painted, series > #owners
end

--- Hide previously drawn columns, at most `limit` objects per call; a reset
--- sweeps the old columns away in bounded steps.
---@return integer visited
---@return boolean complete
function renderer:sweep(limit)
    local visited = 0
    while visited < limit do
        local index = next(self.visible)
        if not index then
            self.published = {}
            return visited, true
        end
        lvgl.hide(self.objects[index])
        self.visible[index], visited = nil, visited + 1
    end
    return visited, false
end

return renderer
