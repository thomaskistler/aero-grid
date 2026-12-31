-- SPDX-License-Identifier: GPL-2.0-only

--- Debrief history: the dashboard's saved flights for the current model,
--- newest first, a page at a time. SD work runs from `advance`; input only
--- records what to do.
local deps = ...
local archive, sidecar, verifiedFile, view = deps.archive, deps.sidecar, deps.verifiedFile, deps.view
local modelFilename = deps.modelFilename
local history = {}

-- Seconds-scale polls while waiting on Model settings or a save, in 10 ms ticks.
local POLL = 50
-- Rough Lua instructions of one header read, so a step stays near its allowance.
local HEADER_COST = 900
local CACHE_BYTES = 160 * 1024
local UNSAVED_BYTES = 96 * 1024
-- TX16S measurements: reserve room below the combined firmware limit for
-- other Lua states, transient allocations, and the next decode/build step.
local HEAP_KIB = 5600
local MESSAGES = {
    pending = "Linking model settings...",
    none = "Save Model settings once to keep a debrief history for this model.",
    blocked = "Clear the CH32 name so Model settings can link this model.",
    empty = "No saved flights for this model yet.",
    unreadable = "Cannot read saved flights from the SD card.",
}
local LEVEL_COLORS = { normal = "green", warning = "amber", critical = "critical" }

local function matches(event, name)
    return _G[name] ~= nil and event == _G[name]
end

local function damagedSet(host)
    local factory = host.flightFactory or host
    factory.debriefDamaged = factory.debriefDamaged or {}
    return factory.debriefDamaged
end

local function modelName()
    local info = model and model.getInfo and model.getInfo()
    return type(info) == "table" and info.name or ""
end

local function savePending(host)
    local owner = host.flightFactory and host.flightFactory.broker
    local saves = owner and owner.debriefSaves
    return saves ~= nil and saves:pending()
end

local function savesFinished(host)
    local owner = host.flightFactory and host.flightFactory.broker
    local saves = owner and owner.debriefSaves
    return saves and saves.saved and saves:saved() or 0
end

local function wrap(host, text, width)
    local measure = host.themeBuilder.measureText
    local lines, line = {}, ""
    for word in string.gmatch(text, "%S+") do
        local candidate = line == "" and word or line .. " " .. word
        if line ~= "" and measure(SMLSIZE, candidate) > width then
            lines[#lines + 1], line = line, word
        else
            line = candidate
        end
    end
    lines[#lines + 1] = line
    return lines
end

local function inside(point, rect)
    return point
        and rect
        and point.x >= rect.x
        and point.y >= rect.y
        and point.x < rect.x + rect.w
        and point.y < rect.y + rect.h
end

--- Stop opening a flight, closing its file.
local function cancelOpen(host)
    local selected = host.debriefSelected
    if selected and selected.handle then
        selected.ops.close(selected.handle)
        selected.handle = nil
    end
    if selected and not selected.live and host.debriefFailure == selected.result then
        host.debriefFailure = nil
    end
    host.debriefSelected = nil
end

function history.state(host)
    return host.debriefHistory or host.debriefBrowse
end

--- Drop the history's state when its page goes away.
function history.release(host, retiring)
    if retiring and host.debriefSelected and host.debrief and host.debrief.result ~= deps.latest(host) then
        host.debrief = nil
    end
    cancelOpen(host)
    host.debriefHistory, host.debriefBrowse = nil, nil
end

function history.close(host)
    if host.debriefHistory and host.debriefHistoryOverlay then
        host.debriefHistoryOverlay:clear()
        lvgl.hide(host.debriefHistoryOverlay)
        host.debriefHistoryOverlay:set({ w = 0, h = 0 })
    end
    if host.debrief and host.debrief.shown then
        view.hide(host)
    end
    history.release(host)
    host.touchTapHandled = true
end

function history.stale(host, state)
    return state.pageRoot ~= host.page
        or state.layout ~= host.layoutName
        or state.modelFilename ~= modelFilename()
        or state.latest and deps.latest(host) ~= state.latest
end

local function button(host, parent, rect, text)
    local theme = host.theme
    local background = lvgl.rectangle(parent, {
        x = rect.x,
        y = rect.y,
        w = rect.w,
        h = rect.h,
        filled = true,
        color = theme.color.surfaceRaised,
        rounded = math.min(theme.spacing.radius, rect.h // 2),
    })
    local width = host.themeBuilder.measureText(SMLSIZE, text)
    local label = host.primitives.label(parent, theme, {
        x = rect.x + (rect.w - width) // 2,
        y = rect.y + (rect.h - host.themeBuilder.fontHeight(SMLSIZE)) // 2,
        w = width + 2,
        text = text,
        font = SMLSIZE,
        color = theme.color.text,
    })
    return { rect = rect, background = background, label = label }
end

function history.open(host)
    local zone, theme, builder = host.zone, host.theme, host.themeBuilder
    local width, height = zone.w, zone.h
    local overlay = host.debriefHistoryOverlay
    if not overlay then
        overlay = lvgl.box(host.page, { x = 0, y = 0, w = width, h = height, scrollDir = 0 })
        host.debriefHistoryOverlay = overlay
    end
    overlay:set({ w = width, h = height })
    lvgl.show(overlay)
    local font = builder.fontHeight(SMLSIZE)
    -- The bottom strip matches the debrief pill, which shows through it while a flight opens.
    local barHeight = font + 4
    local controlHeight = math.max(font + 12, 28)
    local pad, gap = 8, 4
    local state = {
        width = width,
        height = height,
        pageRoot = host.page,
        layout = host.layoutName,
        modelFilename = modelFilename(),
        barHeight = barHeight,
        page = 0,
        headers = {},
        rows = {},
        dirty = true,
    }
    host.debriefHistory = state
    lvgl.rectangle(overlay, { x = 0, y = 0, w = width, h = height, filled = true, color = theme.color.canvas })
    state.closeButton = button(host, overlay, { x = width - pad - 72, y = gap, w = 72, h = controlHeight }, "Close")
    local titleWidth = width - 3 * pad - 72
    local title, titleFont = builder.fitHeading("DEBRIEF HISTORY", titleWidth, SMLSIZE, TINSIZE)
    host.primitives.label(overlay, theme, {
        x = pad,
        y = gap,
        w = titleWidth,
        text = title,
        font = titleFont,
        color = theme.color.textMuted,
    })
    local name, nameFont = builder.fitHeading(modelName(), titleWidth, SMLSIZE, TINSIZE)
    host.primitives.label(overlay, theme, {
        x = pad,
        y = gap + builder.fontHeight(titleFont),
        w = titleWidth,
        text = name,
        font = nameFont,
        color = theme.color.text,
    })
    local footerY = height - barHeight - gap - controlHeight
    state.newer = button(host, overlay, { x = pad, y = footerY, w = 80, h = controlHeight }, "Newer")
    state.older = button(host, overlay, { x = width - pad - 80, y = footerY, w = 80, h = controlHeight }, "Older")
    state.status = host.primitives.label(overlay, theme, {
        x = pad + 88,
        y = footerY + (controlHeight - font) // 2,
        w = width - 2 * (pad + 88),
        text = "",
        font = SMLSIZE,
        color = theme.color.textMuted,
    })
    local top = gap * 2 + controlHeight
    local rowHeight = font + 14
    local count = math.max(1, (footerY - gap - top + gap) // (rowHeight + gap))
    for index = 1, count do
        local y = top + (index - 1) * (rowHeight + gap)
        local row = { rect = { x = pad, y = y, w = width - 2 * pad, h = rowHeight } }
        row.background = lvgl.rectangle(overlay, {
            x = pad,
            y = y,
            w = width - 2 * pad,
            h = rowHeight,
            filled = true,
            color = theme.color.surface,
            rounded = math.min(theme.spacing.radius, rowHeight // 2),
        })
        row.accent =
            lvgl.rectangle(overlay, { x = pad, y = y, w = 4, h = rowHeight, filled = true, color = theme.color.green })
        row.left = host.primitives.label(overlay, theme, {
            x = pad + 12,
            y = y + 7,
            w = width - 2 * pad - 24,
            text = "",
            font = SMLSIZE,
            color = theme.color.text,
        })
        row.right = host.primitives.label(overlay, theme, {
            x = pad + 12,
            y = y + 7,
            w = 1,
            text = "",
            font = SMLSIZE,
            color = theme.color.textMuted,
        })
        state.rows[index] = row
    end
    state.messageLines = {}
    for index = 1, 3 do
        state.messageLines[index] = host.primitives.label(overlay, theme, {
            x = pad,
            y = top + (index - 1) * (font + 4),
            w = width - 2 * pad,
            text = "",
            font = SMLSIZE,
            color = theme.color.textMuted,
        })
    end
    -- A topmost plane keeps touches in screen space (see aerogrid_menu.lua).
    lvgl.box(overlay, { x = 0, y = 0, w = width, h = height, opacity = 0, scrollDir = 0 })
end

local function pageSize(state)
    return #state.rows
end

--- The names on the shown page, as far as the list reaches.
local function pageNames(state)
    local names, size, shown = state.names or {}, pageSize(state), {}
    local first = state.page * size
    for index = first + 1, math.min(#names, first + size) do
        shown[#shown + 1] = names[index]
    end
    return shown
end

local function resetArrows(state)
    local nav = state.nav
    if nav then
        nav.older, nav.newer, nav.cursor, nav.scanDirection = nil, nil, nil, nil
    end
end

local function uncache(state, name)
    local nav = state.nav
    local entry = nav and nav.cache[name]
    if entry then
        nav.bytes = nav.bytes - entry.size
        nav.cache[name] = nil
        for index, cached in ipairs(nav.recent) do
            if cached == name then
                table.remove(nav.recent, index)
                break
            end
        end
    end
end

local function reserve(state, size, latest)
    local nav = state.nav
    local held = latest and not latest.released
    local needed = size + (held and (latest.savedSize or UNSAVED_BYTES) or 0)
    local evicted = false
    while nav.recent[1] and nav.bytes + needed > CACHE_BYTES do
        uncache(state, nav.recent[1])
        evicted = true
    end
    return evicted, needed <= CACHE_BYTES
end

local function remember(host, state, selected)
    local nav = state.nav
    local name, size = selected.name, selected.size
    uncache(state, name)
    local _, fits = reserve(state, size, deps.latest(host))
    if fits then
        nav.cache[name] = { result = selected.result, size = size }
        nav.bytes = nav.bytes + size
        nav.recent[#nav.recent + 1] = name
    end
end

local function drop(state, name)
    local names = state.names
    local index = archive.position(names, name)
    if names[index] == name then
        table.remove(names, index)
    end
    uncache(state, name)
    state.headers[name] = nil
    resetArrows(state)
    if state.rows then
        local last = math.max(0, (#names - 1) // pageSize(state))
        state.page = math.min(state.page, last)
    end
    state.dirty = true
end

local function setVisible(object, visible)
    if visible then
        lvgl.show(object)
    else
        lvgl.hide(object)
    end
end

local function setButton(host, control, enabled)
    control.enabled = enabled
    control.label:set({ color = enabled and host.theme.color.text or host.theme.color.textFaint })
end

local function render(host, state)
    local color, measure = host.theme.color, host.themeBuilder.measureText
    local message = state.message
    if not message and state.names and #state.names == 0 then
        message = MESSAGES.empty
    end
    local lines = message and wrap(host, message, state.width - 16) or {}
    for index, label in ipairs(state.messageLines) do
        label:set({ text = lines[index] or "" })
    end
    local names = message and {} or pageNames(state)
    local saving, opening = state.saving, host.debriefSelected ~= nil
    for index, row in ipairs(state.rows) do
        local name = names[index]
        local visible = name ~= nil
        for _, object in ipairs({ row.background, row.accent, row.left, row.right }) do
            setVisible(object, visible)
        end
        row.name, row.enabled = name, false
        if visible then
            local header = state.headers[name]
            local left, right, accent, available = "", "", color.textFaint, false
            if header == nil then
                left = "..."
            elseif header.reason then
                left = view.dateText(archive.started(name)) or "Date unknown"
                right = header.reason
            else
                local date = view.dateText(header.started) or "Date unknown"
                left = header.flight and string.format("Flight %d  %s", header.flight, date) or date
                right = host.servicesModule.clockText(math.max(0, header.duration // 100))
                accent = color[LEVEL_COLORS[header.level]] or color.green
                available = true
            end
            row.enabled = header ~= nil and not saving and not opening
            local rightWidth = measure(SMLSIZE, right)
            local rect = row.rect
            row.right:set({
                x = rect.x + rect.w - 12 - rightWidth,
                w = rightWidth + 2,
                text = right,
                color = available and color.textMuted or color.amber,
            })
            row.left:set({ text = left, color = available and row.enabled and color.text or color.textFaint })
            row.accent:set({ color = accent })
        end
    end
    local total = state.names and #state.names or 0
    local first = state.page * pageSize(state)
    setButton(host, state.newer, not message and not opening and state.page > 0)
    setButton(host, state.older, not message and not opening and first + pageSize(state) < total)
    local status = ""
    if saving then
        status = "Saving a flight..."
    elseif not message and total > 0 then
        status = string.format("%d-%d of %d", first + 1, math.min(total, first + pageSize(state)), total)
    end
    state.status:set({ text = status })
    state.dirty = nil
end

-- The current list stays on screen until the new one is ready.
local function relist(host, state)
    state.lister, state.listedSaves = archive.lister(state.folder), savesFinished(host)
end

local function flightName(name, header)
    return header.flight and string.format("flight %d", header.flight)
        or view.dateText(archive.started(name))
        or "this flight"
end

local function rowAction(host, state, name, header)
    local popup = {}
    state.rowPopup = popup
    return function(kind)
        if host.debriefHistory == state and state.rowPopup == popup and not state.closing and not state.action then
            state.rowPopup = nil
            if kind then
                state.action = { kind = kind, name = name, header = header }
            end
        end
    end
end

local function showRowMenu(host, state, name, header)
    local choices = header.reason and { "Delete" } or { "Open", "Delete" }
    local queue = rowAction(host, state, name, header)
    lvgl.menu({
        title = "Saved flight",
        values = choices,
        get = function()
            return 1
        end,
        set = function(index)
            queue(choices[index])
        end,
    })
end

local function confirmDelete(host, state, name, header)
    local queue = rowAction(host, state, name, header)
    lvgl.confirm({
        title = "Delete " .. flightName(name, header) .. "?",
        message = "This can't be undone.",
        confirm = function()
            queue("remove")
        end,
        cancel = function()
            queue()
        end,
    })
end

local function removeFlight(host, state, name)
    local ops, path = state.ops, state.folder .. "/" .. name
    local removed, reason
    if type(ops.remove) == "function" then
        removed, reason = ops.remove(path)
    else
        reason = "file operation unavailable: remove"
    end
    if not removed or ops.stat(path) then
        print("[AeroGrid] ERROR debrief history: " .. path .. ": " .. tostring(reason or "cannot verify deletion"))
        lvgl.message({ title = "Delete failed", message = "Cannot delete the saved flight from the SD card." })
        return
    end
    damagedSet(host)[path] = nil
    local latest = deps.latest(host)
    if latest and latest.released and latest.savedPath == path then
        -- A released latest can't be reloaded once its file is gone.
        host.debriefFailure = latest
    end
    drop(state, name)
    if state.lister then
        relist(host, state)
    end
end

--- Resolve the model's archive folder, or set the reason there is none.
local function resolve(host, state, now)
    local owner = host.flightFactory and host.flightFactory.broker
    local status, id = "pending", nil
    if owner then
        status, id = owner:debriefOwner()
    end
    if status == "owned" then
        local layout = host.layoutName
        local base = sidecar.debriefPath(host.path, id)
        if not base or type(layout) ~= "string" or not string.match(layout, "^[%w_-]+$") then
            status, id = "error", "This layout cannot keep a debrief history."
        else
            state.folder, state.id, state.message = base .. "/" .. layout, id, nil
            state.lister, state.listedSaves = archive.lister(state.folder), savesFinished(host)
            return
        end
    end
    local message = MESSAGES[status] or tostring(id or "Cannot open the debrief history.")
    if state.message ~= message then
        state.message, state.dirty = message, true
    end
    state.pollAt = status == "pending" and now + POLL or nil
end

local function readHeader(host, state, name)
    local path = state.folder .. "/" .. name
    local known = damagedSet(host)[path]
    if known then
        if not state.ops.stat(path) then
            return nil
        end
        return { reason = known }
    end
    local ops = state.ops
    local handle = ops.open(path, "r")
    if not handle then
        if not ops.stat(path) then
            return nil
        end
        damagedSet(host)[path] = "Damaged"
        print("[AeroGrid] ERROR debrief history: " .. path .. ": cannot open file")
        return { reason = "Damaged" }
    end
    local bytes = ops.read(handle, state.codec.HEADER_SIZE)
    ops.close(handle)
    local header, reason = state.codec.header(type(bytes) == "string" and bytes or "")
    if not header then
        local reasons = damagedSet(host)
        reasons[path] = reason
        print("[AeroGrid] ERROR debrief history: " .. path .. ": " .. reason)
        return { reason = reason }
    end
    return header
end

local function liveName(state, result)
    local path, prefix = result.savedPath, state.folder .. "/"
    if path and string.sub(path, 1, #prefix) == prefix then
        return string.sub(path, #prefix + 1)
    end
end

--- Start decoding the selected file. If the estimate doesn't fit, the cached
--- flights go, then a saved latest; the flight is loaded even if it still
--- doesn't fit.
local function load(host, state, selected)
    local nav, ops, path = state.nav, selected.ops, selected.path
    -- A step keeps only where it came from; the previous flight reopens if
    -- the step falls back to it.
    local from = nav.from
    if from and from.result then
        local name = from.name or from.live and liveName(state, from.result)
        nav.from = { name = name, path = from.path, live = from.live }
    end
    if host.debrief then
        view.destroy(host)
    end
    local latest = deps.latest(host)
    local evicted = reserve(state, selected.size, latest)
    -- Current heap includes the held latest. File size estimates the extra
    -- decode and view heap: TX16S loads grew about 240 KiB plus 12 times the
    -- file's size, with some margin here.
    local extra = 256 + selected.size * 14 / 1024
    if evicted or collectgarbage("count") + extra > HEAP_KIB then
        collectgarbage()
    end
    -- Still short: drop the whole cache and a saved latest together, then
    -- collect once more. A latest without its file can't be read back, so it
    -- stays. The flight loads even if it still doesn't fit.
    if collectgarbage("count") + extra > HEAP_KIB then
        local freed = nav.recent[1] ~= nil
        while nav.recent[1] do
            uncache(state, nav.recent[1])
        end
        if latest and latest.savedPath and not latest.released and ops.stat(latest.savedPath) then
            latest.tiles, latest.marks, latest.released = nil, nil, true
            freed = true
        end
        if freed then
            collectgarbage()
        end
    end
    selected.handle = ops.open(path, "r")
    local function read(limit)
        return ops.read(selected.handle, limit)
    end
    local function rewind()
        ops.close(selected.handle)
        selected.handle = ops.open(path, "r")
        return selected.handle ~= nil, "cannot reopen file"
    end
    selected.decoder = selected.handle and state.codec.decoder(read, rewind)
end

local function choose(host, state, selected)
    host.debriefSelected = selected
    state.dirty = true
    if state.rows then
        host.debriefHistoryOverlay:set({ h = state.height - state.barHeight })
    end
end

--- Load the released latest again from its saved file.
local function reloadLatest(host, state, latest)
    state.ops, state.codec = state.ops or verifiedFile.operations(), state.codec or deps.codec()
    state.nav = state.nav or { cache = {}, recent = {}, bytes = 0 }
    local path = latest.savedPath
    local info = state.ops.stat(path)
    local selected = {
        name = state.folder and liveName(state, latest),
        path = path,
        ops = state.ops,
        progress = 0,
        size = math.max(1, info and info.size or 1),
        live = true,
        reload = latest,
    }
    choose(host, state, selected)
    load(host, state, selected)
end

function history.browseLatest(host, result)
    host.debriefBrowse = {
        latest = result,
        pageRoot = host.page,
        layout = host.layoutName,
        modelFilename = modelFilename(),
        width = host.zone.w,
        height = host.zone.h,
        headers = {},
        nav = { cache = {}, recent = {}, bytes = 0 },
    }
    local sheet = host.debrief
    if result.released and not (sheet and sheet.result == result and view.ready(sheet)) then
        reloadLatest(host, host.debriefBrowse, result)
    else
        host.debriefSelected = { opened = true, result = result, live = true }
    end
end

--- Begin opening `name`; a missing file is dropped instead.
local function startOpen(host, state, name)
    local path, ops = state.folder .. "/" .. name, state.ops
    local info = ops.stat(path)
    if not info then
        drop(state, name)
        return
    end
    state.nav = state.nav or { cache = {}, recent = {}, bytes = 0 }
    local latest = deps.latest(host)
    if latest and latest.savedPath == path and latest.released then
        reloadLatest(host, state, latest)
        return true
    end
    local selected = { name = name, path = path, ops = ops, progress = 0, size = math.max(1, info.size or 1) }
    if latest and latest.savedPath == path then
        selected.result, selected.live, selected.progress = latest, true, 50
    else
        local cached = state.nav.cache[name]
        if cached then
            selected.result, selected.progress = cached.result, 50
        else
            choose(host, state, selected)
            load(host, state, selected)
            return true
        end
    end
    choose(host, state, selected)
    return true
end

local function finishOpen(host, state)
    cancelOpen(host)
    state.nav, state.endBrowse = nil, nil
    if state.rows then
        host.debriefHistoryOverlay:set({ h = state.height })
        lvgl.show(host.debriefHistoryOverlay)
        state.dirty = true
    else
        host.debriefBrowse = nil
        host.touchTapHandled = true
    end
end

local function cannotOpen(host, state, selected, reason, detail)
    local name, path = selected.name, selected.path
    local missing = path and not state.ops.stat(path)
    if selected.reload then
        -- The released latest can't come back; its pill goes away.
        host.debriefFailure = selected.reload
    end
    if missing then
        if name and state.names then
            drop(state, name)
        end
    elseif path then
        local status = reason == "Saved by a newer AeroGrid" and reason or "Damaged"
        local reasons = damagedSet(host)
        if not reasons[path] then
            print("[AeroGrid] ERROR debrief history: " .. path .. ": " .. reason .. (detail and ": " .. detail or ""))
        end
        reasons[path] = status
        if name then
            local header = state.headers[name]
            state.headers[name] = { reason = status, flight = header and header.flight }
            uncache(state, name)
        end
        resetArrows(state)
        state.dirty = true
    end
    if state.nav.from then
        cancelOpen(host)
        host.debriefSelected = { progress = 0, waiting = true }
    else
        finishOpen(host, state)
        -- A deleted latest just goes; other failures are reported.
        if selected.reload and not state.rows and not missing then
            error((path or "latest debrief") .. ": " .. reason, 0)
        end
    end
end

local ARROW = { [1] = "older", [-1] = "newer" }

local function firstNeighbor(state, selected, direction)
    local names = state.names
    local name = selected.name or selected.live and selected.result and liveName(state, selected.result)
    if name then
        local index = archive.position(names, name)
        local listed = names[index] == name
        if listed or not selected.live then
            return direction < 0 and index - 1 or listed and index + 1 or index
        end
    end
    return direction > 0 and 1 or 0
end

-- An arrow is nil until checked, false at an end, true for the unsaved live result, or a file name.
local function probe(host, state, selected, direction, allowance)
    local nav, names = state.nav, state.names
    local key = ARROW[direction]
    if nav[key] ~= nil or not names then
        return
    end
    if nav.scanDirection ~= direction then
        nav.cursor, nav.scanDirection = firstNeighbor(state, selected, direction), direction
    end
    for _ = 1, math.max(1, allowance // HEADER_COST) do
        local name = names[nav.cursor]
        if not name then
            local latest = direction < 0 and not selected.live and deps.latest(host)
            nav[key] = not not (latest and not latest.savedPath and host.debriefFailure ~= latest)
            break
        end
        local header = state.headers[name]
        if not header then
            local latest = deps.latest(host)
            if latest and liveName(state, latest) == name and state.ops.stat(state.folder .. "/" .. name) then
                -- The retained result is authoritative; don't open its file.
                header = {}
            else
                header = readHeader(host, state, name)
                if not header then
                    drop(state, name)
                    return
                end
                state.headers[name], state.dirty = header, true
            end
        end
        if not header.reason then
            nav[key] = name
            break
        end
        nav.cursor = nav.cursor + direction
    end
end

function history.step(host, direction)
    local state = history.state(host)
    local nav = state and state.nav
    if nav and not nav.from and nav[ARROW[direction]] then
        nav.from, nav.direction = host.debriefSelected, direction
    end
end

local function advanceNavigation(host, state, allowance)
    local nav = state.nav
    local key = ARROW[nav.direction]
    probe(host, state, nav.from, nav.direction, allowance)
    local candidate = nav[key]
    if candidate == nil then
        return
    end
    if candidate == false then
        local previous = nav.from
        nav.from, nav.direction = nil, nil
        if previous.result then
            previous.opened = host.debrief and host.debrief.shown and host.debrief.result == previous.result or nil
            host.debriefSelected = previous
        elseif previous.live then
            -- The latest comes back from the service, reloading if released.
            local latest = deps.latest(host)
            if latest and host.debriefFailure ~= latest then
                host.debriefSelected = { result = latest, live = true, progress = 50 }
            else
                finishOpen(host, state)
            end
        elseif not startOpen(host, state, previous.name) then
            finishOpen(host, state)
        end
    elseif candidate == true then
        local latest = deps.latest(host)
        if latest and not latest.savedPath and host.debriefFailure ~= latest then
            host.debriefSelected = { result = latest, live = true, progress = 50 }
        else
            nav[key] = false
        end
    else
        startOpen(host, state, candidate)
    end
end

--- Step the selected flight, then rebuild and reveal its view.
local function advanceSelected(host, state, selected, allowance)
    local sheet = host.debrief
    if selected.result and selected.result.released and not (sheet and sheet.result == selected.result) then
        reloadLatest(host, state, selected.result)
        return
    end
    if selected.result then
        if host.debriefFailure == selected.result then
            cannotOpen(host, state, selected, "cannot build debrief")
        elseif sheet and sheet.result == selected.result and host.debriefModule.ready(sheet) then
            host.debriefModule.open(host, selected.result)
            selected.opened = true
            state.nav.from, state.nav.direction = nil, nil
            resetArrows(state)
            if not selected.live then
                remember(host, state, selected)
            end
            if state.rows then
                lvgl.hide(host.debriefHistoryOverlay)
            end
        end
        return
    end
    if selected.decoded then
        collectgarbage()
        selected.result, selected.decoded = selected.decoded, nil
        return
    end
    if not selected.decoder then
        cannotOpen(host, state, selected, "Read failed", "cannot open file")
        return
    end
    local decoder = selected.decoder
    local result, reason, detail = decoder:step(allowance)
    if result then
        state.ops.close(selected.handle)
        local latest = selected.reload
        if latest then
            if latest.released then
                latest.tiles, latest.marks, latest.released = result.tiles, result.marks, nil
            end
            result = latest
        end
        -- The decoder's garbage is collected in the next step, before the
        -- view build sees the result.
        selected.handle, selected.decoder, selected.decoded, selected.progress = nil, nil, result, 50
    elseif result == nil then
        cannotOpen(host, state, selected, reason, detail)
    else
        local done = decoder.verified and selected.size + (decoder.size or 0) or (decoder.size or 0)
        selected.progress = math.min(49, done * 25 // selected.size)
    end
end

--- Whether `advance` has work to do now.
function history.busy(host, now)
    local state = history.state(host)
    if not state then
        return false
    end
    local selected, nav = host.debriefSelected, state.nav
    if state.endBrowse or nav and nav.from and selected and (selected.opened or selected.waiting) then
        return true
    end
    if selected then
        if selected.opened then
            local sheet = host.debrief
            if not (sheet and sheet.shown) then
                return true
            end
            if sheet.arrows and state.names and (nav.older == nil or nav.newer == nil) then
                return true
            end
        elseif selected.result then
            local view = host.debrief
            return selected.result.released
                or host.debriefFailure == selected.result
                or view ~= nil and view.result == selected.result and host.debriefModule.ready(view)
        else
            return true
        end
    end
    if state.dirty or state.action or state.lister or state.temporary or not state.folder and not state.message then
        return true
    end
    if state.pollAt and (now or getTime()) >= state.pollAt then
        return true
    end
    if state.rows and not selected then
        for _, name in ipairs(pageNames(state)) do
            if state.headers[name] == nil then
                return true
            end
        end
    end
    return false
end

function history.advance(host, allowance)
    local state = history.state(host)
    local now = getTime()
    local selected, nav = host.debriefSelected, state.nav
    if state.endBrowse or selected and selected.opened and not (host.debrief and host.debrief.shown) then
        finishOpen(host, state)
    elseif nav and nav.from and (selected == nav.from or selected.waiting) then
        advanceNavigation(host, state, allowance)
    elseif selected and not selected.opened then
        advanceSelected(host, state, selected, allowance)
    elseif state.action then
        local action = state.action
        state.action, state.rowPopup = nil, nil
        if action == "newer" and state.page > 0 then
            state.page, state.dirty = state.page - 1, true
        elseif action == "older" and state.names and (state.page + 1) * pageSize(state) < #state.names then
            state.page, state.dirty = state.page + 1, true
        elseif type(action) == "table" and state.headers[action.name] == action.header then
            local name, header = action.name, action.header
            for _, row in ipairs(state.rows) do
                if row.name == name then
                    if savePending(host) then
                        state.saving, state.dirty = true, true
                    elseif action.kind == "menu" then
                        showRowMenu(host, state, name, header)
                    elseif action.kind == "Open" then
                        startOpen(host, state, name)
                    elseif action.kind == "Delete" then
                        confirmDelete(host, state, name, header)
                    elseif action.kind == "remove" then
                        removeFlight(host, state, name)
                    end
                    break
                end
            end
        end
    elseif state.pollAt and now >= state.pollAt then
        state.pollAt = nil
        if not state.folder then
            state.message = nil
        else
            local owner = host.flightFactory and host.flightFactory.broker
            local status, id
            if owner then
                status, id = owner:debriefOwner()
            end
            if status ~= "owned" or id ~= state.id then
                state.closing = true
                return
            end
            -- Saves are watched while the history is open: rows wait while one
            -- runs, and the folder is listed again once any save has ended.
            local saving = savePending(host)
            state.pollAt = now + POLL
            if not saving and savesFinished(host) ~= state.listedSaves then
                relist(host, state)
            end
            if state.saving ~= saving then
                state.saving, state.dirty = saving, true
            end
        end
    elseif not state.folder and not state.message then
        resolve(host, state, now)
        if state.folder then
            state.ops = verifiedFile.operations()
            state.codec = deps.codec()
            state.saving = savePending(host)
            state.pollAt = now + POLL
        end
    elseif state.lister then
        local done, names = state.lister:step(allowance)
        if done then
            state.temporary = state.lister.temporary
            -- Headers already read stay; names no longer listed aren't shown.
            state.names, state.lister, state.dirty = names, nil, true
            resetArrows(state)
            if state.rows then
                state.page = math.min(state.page, math.max(0, (#names - 1) // pageSize(state)))
            end
        elseif done == nil then
            print("[AeroGrid] ERROR debrief history: " .. tostring(names))
            state.lister, state.message, state.dirty = nil, MESSAGES.unreadable, true
        end
    elseif state.temporary then
        -- Unfinished saves, one per step; a running save keeps its file.
        local path = table.remove(state.temporary)
        if not path or savePending(host) then
            state.temporary = nil
        else
            state.ops.remove(path)
        end
    elseif selected and state.names and host.debrief.arrows then
        local direction = nav.older == nil and 1 or nav.newer == nil and -1
        if direction then
            probe(host, state, selected, direction, allowance)
        end
    elseif state.rows and state.names and not state.dirty then
        local spent = 0
        for _, name in ipairs(pageNames(state)) do
            if state.headers[name] == nil then
                if spent > 0 and spent + HEADER_COST > allowance then
                    break
                end
                spent = spent + HEADER_COST
                local header = readHeader(host, state, name)
                if header then
                    state.headers[name] = header
                else
                    drop(state, name)
                    break
                end
                state.dirty = true
            end
        end
    end
    if state.rows and state.dirty and host.debriefHistory == state then
        -- A hidden history is repainted when the pilot comes back to it.
        if not (host.debriefSelected and host.debriefSelected.opened) then
            render(host, state)
        else
            state.dirty = nil
        end
    elseif not state.rows then
        state.dirty = nil
    end
    if host.debrief and host.debrief.shown and state.nav then
        view.navigation(host, not not state.nav.older, not not state.nav.newer)
    end
end

function history.handle(host, event, touch)
    local state = history.state(host)
    if not state then
        return false
    end
    if matches(event, "EVT_VIRTUAL_EXIT") or matches(event, "EVT_EXIT_BREAK") then
        if state.rows and state.nav and state.nav.from then
            state.endBrowse = true
        else
            state.closing = true
        end
    elseif host.debriefSelected then
        -- While a flight loads only Close works.
        if host.gesture.touch(event) then
            local tap
            state.press, tap = host.gesture.track(state.press, event, touch)
            if tap then
                if state.closeButton and inside(tap, state.closeButton.rect) then
                    if state.nav and state.nav.from then
                        state.endBrowse = true
                    else
                        state.closing = true
                    end
                end
                host.touchTapHandled = true
            end
        end
    elseif matches(event, "EVT_VIRTUAL_PREV") then
        state.action = "newer"
    elseif matches(event, "EVT_VIRTUAL_NEXT") then
        state.action = "older"
    elseif host.gesture.touch(event) then
        local tap
        state.press, tap = host.gesture.track(state.press, event, touch)
        if tap then
            if inside(tap, state.closeButton.rect) then
                state.closing = true
            elseif inside(tap, state.newer.rect) then
                state.action = state.newer.enabled and "newer" or nil
            elseif inside(tap, state.older.rect) then
                state.action = state.older.enabled and "older" or nil
            else
                for _, row in ipairs(state.rows) do
                    if row.enabled and inside(tap, row.rect) then
                        state.action = { kind = "menu", name = row.name, header = state.headers[row.name] }
                        break
                    end
                end
            end
            host.touchTapHandled = true
        end
    end
    return true
end

return history
