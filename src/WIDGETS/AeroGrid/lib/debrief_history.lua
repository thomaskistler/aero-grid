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
    host.debriefSelected = nil
    return selected
end

--- Drop the history's state when its page goes away.
function history.release(host)
    cancelOpen(host)
    host.debriefHistory = nil
end

function history.close(host)
    if host.debriefHistoryOverlay then
        host.debriefHistoryOverlay:clear()
        lvgl.hide(host.debriefHistoryOverlay)
        host.debriefHistoryOverlay:set({ w = 0, h = 0 })
    end
    history.release(host)
    host.touchTapHandled = true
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

local function drop(state, name)
    local names = state.names
    for index = 1, #names do
        if names[index] == name then
            table.remove(names, index)
            break
        end
    end
    state.headers[name] = nil
    local last = math.max(0, (#names - 1) // pageSize(state))
    state.page = math.min(state.page, last)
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
    if damagedSet(host)[path] then
        return { reason = "Damaged" }
    end
    local ops = state.ops
    local handle = ops.open(path, "r")
    if not handle then
        if not ops.stat(path) then
            return nil
        end
        return { reason = "Damaged" }
    end
    local bytes = ops.read(handle, state.codec.HEADER_SIZE)
    ops.close(handle)
    local header, reason = state.codec.header(type(bytes) == "string" and bytes or "")
    return header or { reason = reason }
end

--- Begin opening `name`; a missing file is dropped instead.
local function startOpen(host, state, name)
    local path, ops = state.folder .. "/" .. name, state.ops
    local info = ops.stat(path)
    if not info then
        drop(state, name)
        return
    end
    local selected = { name = name, path = path, ops = ops, progress = 0, size = math.max(1, info.size or 1) }
    local handle = ops.open(path, "r")
    selected.handle = handle
    local function read(limit)
        return ops.read(selected.handle, limit)
    end
    local function rewind()
        ops.close(selected.handle)
        selected.handle = ops.open(path, "r")
        return selected.handle ~= nil, "cannot reopen file"
    end
    selected.decoder = handle and state.codec.decoder(read, rewind)
    host.debriefSelected = selected
    state.dirty = true
    host.debriefHistoryOverlay:set({ h = state.height - state.barHeight })
end

local function finishOpen(host, state, reason, detail)
    local selected = cancelOpen(host)
    host.debriefHistoryOverlay:set({ h = state.height })
    lvgl.show(host.debriefHistoryOverlay)
    if reason and selected then
        damagedSet(host)[selected.path] = true
        local header = state.headers[selected.name]
        state.headers[selected.name] = { reason = "Damaged", flight = header and header.flight }
        print(
            "[AeroGrid] ERROR debrief history: "
                .. selected.path
                .. ": "
                .. tostring(reason)
                .. (detail and ": " .. tostring(detail) or "")
        )
    end
    state.dirty = true
end

--- Step the selected flight: decode, wait for its view, open it, and come back.
local function advanceSelected(host, state, selected, allowance)
    if selected.opened then
        if not (host.debrief and host.debrief.shown) then
            finishOpen(host, state)
        end
        return
    end
    if selected.result then
        local view = host.debrief
        if host.debriefFailure == selected.result then
            finishOpen(host, state, "cannot build debrief")
        elseif view and view.result == selected.result and host.debriefModule.ready(view) then
            host.debriefModule.open(host, selected.result)
            selected.opened = true
            lvgl.hide(host.debriefHistoryOverlay)
        end
        return
    end
    if not selected.decoder then
        if not state.ops.stat(selected.path) then
            finishOpen(host, state)
            drop(state, selected.name)
        else
            finishOpen(host, state, "Read failed", "cannot open file")
        end
        return
    end
    local decoder = selected.decoder
    local result, reason, detail = decoder:step(allowance)
    if result then
        state.ops.close(selected.handle)
        selected.handle, selected.decoder, selected.result, selected.progress = nil, nil, result, 50
    elseif result == nil then
        if not state.ops.stat(selected.path) then
            finishOpen(host, state)
            drop(state, selected.name)
        else
            finishOpen(host, state, reason, detail)
        end
    else
        local done = decoder.verified and selected.size + (decoder.size or 0) or (decoder.size or 0)
        selected.progress = math.min(49, done * 25 // selected.size)
    end
end

--- Whether `advance` has work to do now.
function history.busy(host, now)
    local state = host.debriefHistory
    if not state then
        return false
    end
    local selected = host.debriefSelected
    if selected then
        if selected.opened then
            return not (host.debrief and host.debrief.shown)
        elseif selected.result then
            local view = host.debrief
            return host.debriefFailure == selected.result
                or view ~= nil and view.result == selected.result and host.debriefModule.ready(view)
        end
        return true
    end
    if state.dirty or state.action or state.lister or state.temporary or not state.folder and not state.message then
        return true
    end
    if state.pollAt and (now or getTime()) >= state.pollAt then
        return true
    end
    for _, name in ipairs(pageNames(state)) do
        if state.headers[name] == nil then
            return true
        end
    end
    return false
end

function history.advance(host, allowance)
    local state = host.debriefHistory
    local now = getTime()
    local selected = host.debriefSelected
    if selected then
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
            state.page = math.min(state.page, math.max(0, (#names - 1) // pageSize(state)))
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
    elseif state.names and not state.dirty then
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
    if state.dirty and host.debriefHistory == state then
        render(host, state)
    end
end

function history.handle(host, event, touch)
    local state = host.debriefHistory
    if not state then
        return false
    end
    if matches(event, "EVT_VIRTUAL_EXIT") or matches(event, "EVT_EXIT_BREAK") then
        state.closing = true
    elseif host.debriefSelected then
        -- While a flight loads only Close works.
        if host.gesture.touch(event) then
            local tap
            state.press, tap = host.gesture.track(state.press, event, touch)
            if tap then
                if inside(tap, state.closeButton.rect) then
                    state.closing = true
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
