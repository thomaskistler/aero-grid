-- SPDX-License-Identifier: GPL-2.0-only

--- Debrief history: a native dialog listing the dashboard's saved flights for
--- the current model, newest first, filled in as their headers are read and
--- as scrolling needs them. A flight opened from it, and the flights the
--- debrief's arrows step to, end up on the debrief bar. SD work runs from
--- `advance`; input only records what to do.
local deps = ...
local archive, sidecar, verifiedFile, view = deps.archive, deps.sidecar, deps.verifiedFile, deps.view
local modelFilename = deps.modelFilename
local history = {}

-- Seconds-scale polls while waiting on Model settings or a save, in 10 ms ticks.
local POLL = 50
-- Rough Lua instructions of one header read, so a step stays near its allowance.
local HEADER_COST = 900
-- Rough Lua instructions to build or repaint one row.
local ROW_COST = 1200
-- Rows added at a time: on opening, then whenever scrolling nears the last one.
local BATCH = 20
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
-- Shorter reasons for rows too narrow for the full one.
local SHORT_REASONS = { ["Saved by a newer AeroGrid"] = "Newer AeroGrid" }
local LEVEL_COLORS = { normal = "green", warning = "amber", critical = "critical" }

local function matches(event, name)
    return _G[name] ~= nil and event == _G[name]
end

local function damagedSet(host)
    local factory = host.flightFactory or host
    factory.debriefDamaged = factory.debriefDamaged or {}
    return factory.debriefDamaged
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

--- Results held in memory besides the browsing cache: the flight on the bar
--- and the latest debrief.
local function heldResults(host)
    local bar, latest = deps.bar(host), deps.latest(host)
    local held = { bar }
    if latest and latest ~= bar then
        held[#held + 1] = latest
    end
    return held
end

--- Drop the history's state when its page goes away.
function history.release(host, retiring)
    if retiring and host.debriefSelected and host.debrief and host.debrief.result ~= deps.bar(host) then
        host.debrief = nil
    end
    cancelOpen(host)
    host.debriefHistory, host.debriefBrowse = nil, nil
end

local function closeDialog(host, state)
    if state.view then
        host.settingsUiModule.close(state.view)
        state.view = nil
    end
    state.dialog = nil
    if state.screen then
        state.screen:clear()
        lvgl.hide(state.screen)
        state.screen = nil
    end
end

--- A saved latest that is no longer on the bar lets go of its charts; it
--- is read again if opened.
local function releaseLatest(host, state)
    local latest = deps.latest(host)
    if
        latest
        and latest ~= deps.bar(host)
        and latest.savedPath
        and not latest.released
        and state.ops
        and state.ops.stat(latest.savedPath)
    then
        latest.tiles, latest.marks, latest.released = nil, nil, true
    end
end

function history.close(host)
    local state = history.state(host)
    if host.debriefHistory then
        closeDialog(host, host.debriefHistory)
    end
    if state then
        releaseLatest(host, state)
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
        or state.generation ~= nil and deps.generation(host) ~= state.generation
end

function history.open(host)
    local zone = host.zone
    local state = {
        width = zone.w,
        height = zone.h,
        pageRoot = host.page,
        layout = host.layoutName,
        modelFilename = modelFilename(),
        headers = {},
        rows = {},
        scan = 1,
        wanted = BATCH,
        dirty = true,
    }
    host.debriefHistory = state
    state.screen = lvgl.box(host.page, { x = 0, y = 0, w = zone.w, h = zone.h })
    state.view = host.settingsUiModule.open(host, state.screen, {
        title = "Debrief history",
        close = function()
            state.dialog = nil
            if host.debriefHistory == state then
                state.closing = true
            end
        end,
    }, {})
    local dialog = state.view.dialog
    state.dialog = dialog
    local width = state.view.width
    local line = host.themeBuilder.fontHeight(SMLSIZE) + 4
    -- EdgeTX dialogs default to 80% of the screen and the title takes a row.
    -- The body has no padding (setFlex pads it to zero), so the list fills
    -- it exactly and the body never scrolls.
    local body = math.floor(zone.h * 0.8) - (lvgl.UI_ELEMENT_HEIGHT or 32)
    state.textWidth, state.lineHeight, state.body = width, line, body
    -- The rows' text color, so the status and messages read as well.
    local text = lcd.getColor(COLOR_THEME_PRIMARY1)
    state.status = lvgl.label(dialog, { x = 8, y = 4, w = width, h = line, text = "", font = SMLSIZE, color = text })
    state.messageLabel = lvgl.label(dialog, {
        x = 8,
        y = 4,
        w = width,
        h = body - 8,
        text = "",
        font = SMLSIZE,
        color = text,
    })
    -- Rows match EdgeTX's own lists: the standard font with 7 px above and
    -- below, edge to edge.
    state.rowHeight = host.themeBuilder.fontHeight(0) + 14
    state.rowWidth = width + 16
    -- One font for every flight row, from the widest likely texts: the
    -- standard font, or the small one when that doesn't fit. The clock is
    -- right-aligned in a column wide enough for any duration.
    local measure = host.themeBuilder.measureText
    local clock = "99:59:59"
    state.rowFont = measure(0, "Flight 9999  WWW 30, 23:59") + measure(0, clock) + 40 > state.rowWidth and SMLSIZE or 0
    state.clockWidth = measure(state.rowFont, clock)
    state.boxHeight = body
    state.box = lvgl.box(dialog, {
        x = 0,
        y = 0,
        w = state.rowWidth,
        h = state.boxHeight,
        scrollDir = lvgl.SCROLL_VER or 12,
        scrollBar = true,
        scrolled = function(_, y)
            state.scrollY = y
        end,
    })
    lvgl.hide(state.box)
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

--- Make room in the cache for `size` bytes beside the results held for the
--- bar, except `adding` and those already cached.
local function reserve(host, state, size, adding)
    local nav = state.nav
    local needed = size
    for _, held in ipairs(heldResults(host)) do
        local cached = held == adding
        for _, entry in pairs(nav.cache) do
            cached = cached or entry.result == held
        end
        if not (held.released or cached) then
            needed = needed + (held.savedSize or UNSAVED_BYTES)
        end
    end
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
    local _, fits = reserve(host, state, size, selected.result)
    if fits then
        nav.cache[name] = { result = selected.result, size = size }
        nav.bytes = nav.bytes + size
        nav.recent[#nav.recent + 1] = name
    end
end

local function hideRow(row)
    if not row.hidden then
        lvgl.hide(row.button)
        row.hidden = true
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
        -- Rows from here on show the next flight up; the last one goes.
        state.scan = math.min(state.scan, index)
        local surplus = state.rows[#names + 1]
        if surplus then
            hideRow(surplus)
        end
    end
    state.dirty = true
end

--- How many rows the dialog shows: the flights wanted so far.
local function rowTarget(state)
    return state.names and not state.message and math.min(#state.names, state.wanted) or 0
end

--- Whether scrolling has come within a view of the last row added.
local function wantsMore(state)
    local names = state.names
    if not (names and state.box) or state.message or state.wanted >= #names or state.scan <= rowTarget(state) then
        return false
    end
    local bottom = state.wanted * state.rowHeight
    return (state.scrollY or 0) + 2 * state.boxHeight >= bottom
end

local function paintRow(host, state, index, barName)
    local color = host.theme.color
    local name = state.names[index]
    local header = state.headers[name]
    local enabled = header ~= nil and not state.saving
    local current = name == barName
    local row = state.rows[index]
    if
        row
        and row.name == name
        and row.header == header
        and row.enabled == enabled
        and row.current == current
        and not row.hidden
    then
        return
    end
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
    -- A reason is measured; it takes the small font when it doesn't fit.
    local h, font, rightWidth = state.rowHeight, state.rowFont, state.clockWidth
    if header and header.reason then
        local measure = host.themeBuilder.measureText
        local room = state.rowWidth - 40 - measure(0, left)
        font, rightWidth = 0, measure(0, right)
        if rightWidth > room then
            room = state.rowWidth - 40 - measure(SMLSIZE, left)
            font, rightWidth = SMLSIZE, measure(SMLSIZE, right)
            if rightWidth > room and SHORT_REASONS[right] then
                right = SHORT_REASONS[right]
                rightWidth = measure(SMLSIZE, right)
            end
        end
    end
    local fontHeight = host.themeBuilder.fontHeight(font)
    local textY, rightX = (h - fontHeight) // 2 - 4, state.rowWidth - 16 - rightWidth
    -- Colors follow the radio's theme, like EdgeTX's lists.
    local disabled = lcd.getColor(COLOR_THEME_DISABLED)
    local plain = enabled and lcd.getColor(current and COLOR_THEME_PRIMARY2 or COLOR_THEME_PRIMARY1) or disabled
    local fill = lcd.getColor(current and COLOR_THEME_FOCUS or COLOR_THEME_PRIMARY2)
    local stripe = { x = 2, y = textY + 2, w = 4, h = math.max(1, fontHeight - 4), filled = true, color = accent }
    local leftText = { x = 12, y = textY, w = math.max(1, rightX - 16), text = left, font = font }
    leftText.color = available and plain or disabled
    local rightText = { x = rightX, y = textY, w = rightWidth + 2, text = right, font = font, align = RIGHT }
    rightText.color = (available or header == nil) and plain or lcd.getColor(COLOR_THEME_WARNING)
    if not row then
        row = {}
        -- A borderless-looking button: the box clips its sides, the next row
        -- covers its bottom, and the fill leaves 1 px of its top border as the
        -- separator, the way an EdgeTX list draws it.
        row.button = lvgl.button(state.box, {
            x = -2,
            y = (index - 1) * h - 1,
            w = state.rowWidth + 4,
            h = h + 2,
            text = "",
            cornerRadius = 0,
            press = function()
                if host.debriefHistory == state and row.enabled and not state.action and not state.closing then
                    state.action = { kind = "menu", name = row.name, header = row.header }
                end
                return 0
            end,
        })
        -- Children sit in the button's content area, 4 px below its top.
        row.fill = lvgl.rectangle(row.button, {
            x = -16,
            y = -3,
            w = state.rowWidth + 32,
            h = h + 4,
            filled = true,
            color = fill,
        })
        row.accent = lvgl.rectangle(row.button, stripe)
        row.left = lvgl.label(row.button, leftText)
        row.right = lvgl.label(row.button, rightText)
        state.rows[index] = row
    else
        if row.hidden then
            lvgl.show(row.button)
            row.hidden = nil
        end
        if row.current ~= current then
            row.fill:set({ color = fill })
        end
        row.accent:set(stripe)
        row.left:set(leftText)
        row.right:set(rightText)
    end
    row.name, row.header, row.enabled, row.current = name, header, enabled, current
end

--- Show the message, or the rows, and the saving status above them.
local function render(host, state)
    local message = state.message
    if not message and state.names and #state.names == 0 then
        message = MESSAGES.empty
    end
    if state.shownMessage ~= (message or false) then
        state.shownMessage = message or false
        state.messageLabel:set({ text = message and table.concat(wrap(host, message, state.textWidth), "\n") or "" })
        if message then
            lvgl.show(state.messageLabel)
            lvgl.hide(state.box)
        else
            lvgl.hide(state.messageLabel)
            lvgl.show(state.box)
        end
    end
    -- The list starts under the title; a status line pushes it down.
    local status = state.saving and "Saving a flight..." or ""
    if state.shownStatus ~= status then
        local top = status ~= "" and state.lineHeight or 0
        state.status:set({ text = status })
        state.boxHeight = state.body - top
        state.box:set({ y = top, h = state.boxHeight })
        state.messageLabel:set({ y = 4 + top, h = state.body - 8 - top })
        state.shownStatus = status
    end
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
    local bar = deps.bar(host)
    if bar and bar.savedPath == path then
        -- The flight on the bar goes with its file.
        deps.setBar(host, nil)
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

--- Read headers and add or repaint rows, newest first, within `allowance`.
local function advanceRows(host, state, allowance)
    -- The bar's flight is highlighted, like a list's current entry; when it
    -- changes, the rows are painted again.
    local bar = deps.bar(host)
    if bar ~= state.barResult then
        state.barResult, state.scan = bar, 1
    end
    local spent, target = 0, rowTarget(state)
    local path = bar and bar.savedPath
    local barName = path
        and string.sub(path, 1, #state.folder + 1) == state.folder .. "/"
        and string.sub(path, #state.folder + 2)
    while state.scan <= target do
        local index = state.scan
        local name = state.names[index]
        local header = state.headers[name]
        local cost = ROW_COST + (header == nil and HEADER_COST or 0)
        if spent > 0 and spent + cost > allowance then
            return
        end
        spent = spent + cost
        if header == nil then
            header = readHeader(host, state, name)
            if not header then
                drop(state, name)
                target = rowTarget(state)
            else
                state.headers[name] = header
            end
        end
        if header then
            paintRow(host, state, index, barName)
            state.scan = index + 1
        end
    end
end

--- Start decoding the selected file. If the estimate doesn't fit, the cached
--- flights go, then the saved flights held for the bar; the flight is loaded
--- even if it still doesn't fit.
local function load(host, state, selected)
    local nav, ops, path = state.nav, selected.ops, selected.path
    -- A step keeps only where it came from; the previous flight reopens if
    -- the step falls back to it.
    local from = nav.from
    if from and from.result then
        local name = from.name or liveName(state, from.result)
        nav.from = { name = name, path = from.path or from.result.savedPath, live = from.live }
    end
    if host.debrief then
        view.destroy(host)
    end
    local evicted = reserve(host, state, selected.size)
    -- Current heap includes the held latest. File size estimates the extra
    -- decode and view heap: TX16S loads grew about 240 KiB plus 12 times the
    -- file's size, with some margin here.
    local extra = 256 + selected.size * 14 / 1024
    if evicted or collectgarbage("count") + extra > HEAP_KIB then
        collectgarbage()
    end
    -- Still short: drop the whole cache and the saved flights held for the
    -- bar together, then collect once more. A result without its file can't
    -- be read back, so it stays. The flight loads even if it still doesn't fit.
    if collectgarbage("count") + extra > HEAP_KIB then
        local freed = nav.recent[1] ~= nil
        while nav.recent[1] do
            uncache(state, nav.recent[1])
        end
        for _, held in ipairs(heldResults(host)) do
            if held.savedPath and not held.released and ops.stat(held.savedPath) then
                held.tiles, held.marks, held.released = nil, nil, true
                freed = true
            end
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
end

--- Load a released result again from its saved file.
local function reload(host, state, result)
    state.ops, state.codec = state.ops or verifiedFile.operations(), state.codec or deps.codec()
    state.nav = state.nav or { cache = {}, recent = {}, bytes = 0 }
    local path = result.savedPath
    local info = state.ops.stat(path)
    local selected = {
        name = state.folder and liveName(state, result),
        path = path,
        ops = state.ops,
        progress = 0,
        size = math.max(1, info and info.size or 1),
        live = result == deps.latest(host),
        reload = result,
    }
    choose(host, state, selected)
    load(host, state, selected)
end

--- Browse from the flight on the bar, opened or about to be reloaded.
function history.browse(host, result)
    host.debriefBrowse = {
        generation = deps.generation(host),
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
        reload(host, host.debriefBrowse, result)
    else
        host.debriefSelected = { opened = true, result = result, live = result == deps.latest(host) }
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
    local selected = { name = name, path = path, ops = ops, progress = 0, size = math.max(1, info.size or 1) }
    for _, held in ipairs(heldResults(host)) do
        if held.savedPath == path then
            if held.released then
                reload(host, state, held)
                return true
            end
            selected.result, selected.live, selected.progress = held, held == deps.latest(host), 50
        end
    end
    if not selected.result then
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

--- Open a flight from the dialog: the dialog closes and the flight opens on
--- the debrief bar, browsing with the names already listed.
local function openFromDialog(host, state, name)
    if not state.ops.stat(state.folder .. "/" .. name) then
        drop(state, name)
        return
    end
    closeDialog(host, state)
    host.debriefHistory = nil
    local browse = {
        generation = deps.generation(host),
        pageRoot = state.pageRoot,
        layout = state.layout,
        modelFilename = state.modelFilename,
        width = state.width,
        height = state.height,
        headers = state.headers,
        names = state.names,
        folder = state.folder,
        id = state.id,
        ops = state.ops,
        codec = state.codec,
        saving = state.saving,
        listedSaves = state.listedSaves,
        pollAt = state.pollAt,
    }
    host.debriefBrowse = browse
    if not startOpen(host, browse, name) then
        host.debriefBrowse = nil
    end
end

--- End browsing; the flight last opened stays on the bar.
local function finishOpen(host, state)
    releaseLatest(host, state)
    cancelOpen(host)
    state.nav, state.endBrowse = nil, nil
    host.debriefBrowse = nil
    host.touchTapHandled = true
end

local function cannotOpen(host, state, selected, reason, detail)
    local name, path = selected.name, selected.path
    local missing = path and not state.ops.stat(path)
    if selected.reload then
        -- The released result can't come back; its bar goes away.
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
        -- A deleted flight just goes; other failures are reported.
        if selected.reload and not missing then
            error((path or "latest debrief") .. ": " .. reason, 0)
        end
    end
end

local ARROW = { [1] = "older", [-1] = "newer" }

local function firstNeighbor(state, selected, direction)
    local names = state.names
    local name = selected.name or selected.result and liveName(state, selected.result)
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
        elseif not (previous.name and startOpen(host, state, previous.name)) then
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
        reload(host, state, selected.result)
        return
    end
    if selected.result then
        if host.debriefFailure == selected.result then
            cannotOpen(host, state, selected, "cannot build debrief")
        elseif sheet and sheet.result == selected.result and host.debriefModule.ready(sheet) then
            host.debriefModule.open(host, selected.result)
            selected.opened = true
            -- The bar keeps the last flight viewed.
            if deps.bar(host) ~= selected.result then
                deps.setBar(host, selected.result)
            end
            state.nav.from, state.nav.direction = nil, nil
            resetArrows(state)
            if not selected.live then
                remember(host, state, selected)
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
        local held = selected.reload
        if held then
            if held.released then
                held.tiles, held.marks, held.released = result.tiles, result.marks, nil
            end
            result = held
        else
            -- A flight read from its file can be let go and read again.
            result.savedPath, result.savedSize = selected.path, selected.size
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
            if state.names and (nav.older == nil or nav.newer == nil) then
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
    return state.rows ~= nil
        and (
            state.scan <= rowTarget(state)
            or wantsMore(state)
            or state.names ~= nil and not state.message and deps.bar(host) ~= state.barResult
        )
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
        if type(action) == "table" and state.headers[action.name] == action.header then
            local name, header = action.name, action.header
            for _, row in ipairs(state.rows) do
                if row.name == name then
                    if savePending(host) then
                        state.saving, state.dirty = true, true
                    elseif action.kind == "menu" then
                        showRowMenu(host, state, name, header)
                    elseif action.kind == "Open" then
                        openFromDialog(host, state, name)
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
                state.saving, state.dirty, state.scan = saving, true, 1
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
                state.scan = 1
                for index = #names + 1, #state.rows do
                    hideRow(state.rows[index])
                end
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
    elseif selected and state.names and host.debrief then
        local direction = nav.older == nil and 1 or nav.newer == nil and -1
        if direction then
            probe(host, state, selected, direction, allowance)
        end
    elseif state.rows and state.names and not state.message then
        if wantsMore(state) then
            state.wanted = state.wanted + BATCH
        end
        advanceRows(host, state, allowance)
    end
    if state.rows and state.dirty and host.debriefHistory == state then
        render(host, state)
    elseif not state.rows then
        state.dirty = nil
    end
    if host.debrief and host.debrief.shown and state.nav then
        view.navigation(host, not not state.nav.older, not not state.nav.newer)
    end
end

function history.handle(host, event)
    local state = history.state(host)
    if not state then
        return false
    end
    -- The dialog takes its own input; a flight that loads can be cancelled.
    if matches(event, "EVT_VIRTUAL_EXIT") or matches(event, "EVT_EXIT_BREAK") then
        state.closing = true
    end
    return true
end

return history
