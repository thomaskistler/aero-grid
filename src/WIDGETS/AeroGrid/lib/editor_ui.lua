-- SPDX-License-Identifier: GPL-2.0-only

local uiModule = {}

local function label(parent, rect, text, color, font)
    return lvgl.label(parent, {
        x = rect.x,
        y = rect.y,
        w = rect.w,
        h = rect.h,
        text = text,
        color = color,
        font = function()
            return font or SMLSIZE
        end,
    })
end

local function visible(object, show)
    if show then
        lvgl.show(object)
    else
        lvgl.hide(object)
    end
end

local function matches(event, name)
    return _G[name] ~= nil and event == _G[name]
end

local function keyMatches(event, name)
    local key = _G[name]
    if type(key) ~= "number" then
        return false
    end
    for _, kind in ipairs({ "EVT_KEY_FIRST", "EVT_KEY_REPT" }) do
        if type(_G[kind]) == "function" and event == _G[kind](key) then
            return true
        end
    end
    return false
end

local function placementRect(state, placement)
    local columns = state.session.draft.grid.columns
    local first = state.cells[placement.row * columns + placement.col + 1].rect
    local last = state.cells[(placement.row + placement.rowSpan - 1) * columns + placement.col + placement.colSpan].rect
    return { x = first.x, y = first.y, w = last.x + last.w - first.x, h = last.y + last.h - first.y }
end

local function syncControls(state)
    local placements = state.session.draft.panels
    local count = math.max(state.panelCount or 0, #placements)
    local changed = state.panelCount ~= #placements
    state.panelCount = #placements
    for index = 1, count do
        local preview = state.previews[index]
        local placement = placements[index]
        local existing = placement and state.existing[placement.id] == placement.type
        local placeholder = placement ~= nil and not existing
        if preview.visible ~= placeholder then
            visible(preview.background, placeholder)
            visible(preview.text, placeholder)
            preview.visible = placeholder
        end
        local controls = state.controls[index]
        if placement then
            local previous = controls.placement
            if
                not previous
                or previous.id ~= placement.id
                or previous.col ~= placement.col
                or previous.row ~= placement.row
                or previous.colSpan ~= placement.colSpan
                or previous.rowSpan ~= placement.rowSpan
            then
                changed = true
                local rect = placementRect(state, placement)
                controls.rect = rect
                controls.placement = {
                    id = placement.id,
                    col = placement.col,
                    row = placement.row,
                    colSpan = placement.colSpan,
                    rowSpan = placement.rowSpan,
                }
            end
            if not existing then
                local rect = controls.rect
                preview.background:set(rect)
                preview.text:set({
                    x = rect.x + 4,
                    y = rect.y + 4,
                    w = math.max(1, rect.w - 8),
                    h = rect.h - 8,
                    text = "NEW: " .. string.sub(placement.type, 1, 6),
                })
            end
        else
            controls.placement, controls.rect = nil, nil
        end
    end
    if changed then
        local first = state.handlers.editor.availablePositions(state.session, 1, 1)[1]
        state.addRect = first and placementRect(state, first) or nil
    end
end

local function render(context, state)
    if state.debrief then
        return
    end
    local previewed, previewError, more = state.handlers.preview(state.session.draft)
    state.geometryPending = more or nil
    if not previewed then
        state.status, state.statusError = tostring(previewError), true
        state.handlers.logError("preview geometry", previewError)
    end
    syncControls(state)
    visible(state.addPanel.root, state.addRect ~= nil and state.mode == "menu")
    if state.addRect then
        context.primitives.resizePanel(state.addPanel, state.addRect)
        state.addLabel:set({
            x = math.floor((state.addRect.w - state.addSymbolWidth) / 2),
            y = math.floor((state.addRect.h - state.addSymbolHeight) / 2),
        })
    end
    state.statusLabel:set({
        text = state.previewError and state.status == state.previewError and "Panel preview failed; see error details."
            or state.status,
    })
    visible(state.statusLabel, state.statusError == true)
end

local function openDrawer(context, state, mode)
    state.drag = nil
    context.editorDrawerModule.open(context, state, mode)
    render(context, state)
end

--- Save the draft to `name`, or to this dashboard's own layout when nil.
local function saveAndClose(context, state, name)
    if state.saving then
        return
    end
    if not state.session.dirty and not name then
        state.handlers.close(false)
        return
    end
    if name == state.handlers.layoutName() then
        name = nil
    end
    context.editorDrawerModule.close(state)
    state.previewPending, state.previewRefresh = nil, nil
    state.mode = "menu"
    state.saveFailed = false
    state.saving = { index = 1, accepted = {}, identifiers = {}, name = name }
    state.status, state.statusError = "", false
    render(context, state)
end

function uiModule.open(context, session, handlers)
    -- Closing only clears the screen, so reuse it while the page it was built
    -- over lives; a rebuilt page is created above it. Its old children stay
    -- valid until the callback ends, so a screen cleared in this callback
    -- cannot host new ones.
    local reused = context.editorScreen
    local screen = reused and reused.page == context.page and not reused.clearing and reused.box
    if not screen then
        screen = lvgl.box(context.root, { x = 0, y = 0, w = context.zone.w, h = context.zone.h })
        context.editorScreen = { page = context.page, box = screen }
    end
    local state = {
        session = session,
        handlers = handlers,
        screen = screen,
        mode = "menu",
        buildStage = 1,
        buildLimit = session.draft.grid.columns * session.draft.grid.rows / 2 + 1,
        cells = {},
        previews = {},
        controls = {},
        existing = {},
        status = "",
        statusLabel = label(
            screen,
            { x = 8, y = context.zone.h - 22, w = context.zone.w - 16, h = 20 },
            "",
            context.theme.color.amber
        ),
    }
    for _, entry in ipairs(context.panels) do
        state.existing[entry.placement.id] = entry.placement.type
    end
    lvgl.hide(screen)
    if handlers.debrief then
        -- The Flight debrief page is native dialogs over the dashboard; no grid.
        -- The empty screen still hosts the dialogs, and EdgeTX only updates
        -- their controls (such as `active`) while it is shown.
        state.debrief, state.buildStage = true, nil
        state.drawerPending = { action = "open" }
        lvgl.show(screen)
    end
    context.editorUi = state
    return state
end

function uiModule.advance(context)
    local state = context.editorUi
    if not state then
        return false
    end
    if state.session.copying then
        state.handlers.editor.copyPanel(state.session)
        return true
    end
    if state.resetGrid then
        -- Clear in one callback and rebuild on the cleared screen in the next.
        if state.resetGrid ~= "cleared" then
            uiModule.close(context)
            context.editorUi, state.resetGrid = state, "cleared"
            return true
        end
        uiModule.open(context, state.session, state.handlers)
        return true
    end
    if state.renderPending then
        state.renderPending = nil
        render(context, state)
        return true
    end
    if state.geometryPending then
        local previewed, previewError, more = state.handlers.preview(state.session.draft)
        state.geometryPending = more or nil
        if not previewed then
            state.status, state.statusError = tostring(previewError), true
            state.handlers.logError("preview geometry", previewError)
            render(context, state)
        end
        return true
    end
    local pending = state.drag and state.drag.pending
    if pending then
        local editor = state.handlers.editor
        -- A move step tests a whole grid row; a resize step tests one span.
        local step, steps = pending.move and editor.stepMove or editor.stepResize, pending.move and 2 or 8
        for _ = 1, steps do
            if step(pending) then
                state.drag.positions, state.drag.pending = pending.positions, nil
                break
            end
        end
        return true
    end
    if state.nativeInput then
        context.editorDrawerModule.applyNative(context, state)
    end
    if state.previewPending then
        state.previewPending = nil
        state.previewRefresh = state.handlers.startPreview(state.session.draft)
        return true
    end
    if state.previewRefresh then
        local done, previewError = state.handlers.advancePreview(state.previewRefresh)
        if done then
            state.previewRefresh = nil
            state.existing = {}
            for _, entry in ipairs(context.panels) do
                state.existing[entry.placement.id] = entry.placement.type
            end
            if state.previewError and state.status == state.previewError then
                state.status, state.statusError = "", false
            end
            local previousError = state.previewError
            state.previewError = previewError
            if previewError then
                state.status, state.statusError = previewError, true
                state.handlers.logError("preview", previewError)
                if previewError ~= previousError then
                    lvgl.message({
                        title = "Panel preview failed",
                        message = "Check the panel settings.",
                        details = previewError,
                    })
                end
            end
            render(context, state)
        end
        return true
    end
    local command = state.exitCommand
    if command then
        state.exitCommand = nil
        local drawerModule, handlers = context.editorDrawerModule, state.handlers
        if command.action == "save" then
            saveAndClose(context, state)
        elseif command.action == "save-as" then
            drawerModule.openName(context, state, handlers.suggestName())
        elseif command.action == "exit" then
            drawerModule.openExit(context, state)
        elseif command.action == "discard" then
            drawerModule.close(state)
            handlers.close(false)
        elseif command.action == "name" then
            local valid, nameError = handlers.validName(command.name)
            if not valid then
                drawerModule.openName(context, state, command.name or "", nameError)
            elseif handlers.exists(command.name) then
                drawerModule.confirmOverwrite(context, state, command.name)
            else
                saveAndClose(context, state, command.name)
            end
        elseif command.action == "write" then
            saveAndClose(context, state, command.name)
        end
        return true
    end
    if state.drawerBuild ~= nil or state.drawerPending then
        local module = state.debrief and context.debriefPageModule or context.editorDrawerModule
        module.advance(context, state)
        if state.drawerBuild == nil and not state.resetGrid then
            render(context, state)
        end
        return true
    end
    if state.saving then
        local saving, editor, session = state.saving, state.handlers.editor, state.session
        local function failed(message)
            state.status, state.saveFailed, state.statusError = tostring(message), true, true
            state.handlers.logError("save", message)
            state.saving = nil
            state.drawerPending = state.debrief and { action = "list" } or nil
            render(context, state)
        end
        if not saving.store then
            local placement = session.draft.panels[saving.index]
            if placement then
                local valid, panelError = session.layout.validatePanel(
                    placement,
                    saving.index,
                    session.grid,
                    saving.accepted,
                    saving.identifiers,
                    session.draft.grid
                )
                if not valid then
                    failed(panelError)
                    return true
                end
                local single = {}
                for key, value in pairs(session.draft) do
                    single[key] = value
                end
                single.panels = { placement }
                -- The store validates debrief tiles incrementally. Including
                -- them here repeats the entire debrief for every panel.
                single.debrief = nil
                local checked, errors = editor.validate({
                    draft = single,
                    layout = session.layout,
                    grid = session.grid,
                    panelHost = session.panelHost,
                    loadPanel = session.loadPanel,
                })
                if not checked then
                    failed(table.concat(errors, "; "))
                    return true
                end
                saving.accepted[#saving.accepted + 1] = placement
                saving.identifiers[placement.id] = true
                saving.index = saving.index + 1
            else
                saving.store = state.handlers.startSave(session.draft, saving.name)
            end
        else
            local done, saved, saveError = state.handlers.advanceSave(saving.store)
            if done then
                state.saving = nil
                if saved and saving.name then
                    -- Lua cannot change widget options, so this dashboard keeps
                    -- its own layout; the new name is listed after a restart.
                    state.handlers.close(false)
                    if type(lvgl.message) == "function" then
                        lvgl.message({
                            title = "Saved as " .. saving.name,
                            message = "Restart the radio, then select "
                                .. saving.name
                                .. " in the widget's Layout setting.",
                        })
                    end
                elseif saved then
                    state.handlers.close(true)
                else
                    failed(saveError)
                end
            end
        end
        return true
    end
    local stage = state.buildStage
    if not stage then
        return false
    end
    local dimensions = state.session.draft.grid
    local count = dimensions.columns * dimensions.rows
    local batches = count / 4
    if stage <= batches then
        for index = (stage - 1) * 4 + 1, stage * 4 do
            local col, row = (index - 1) % dimensions.columns, math.floor((index - 1) / dimensions.columns)
            state.cells[index] = {
                col = col,
                row = row,
                rect = assert(
                    context.grid.rect(
                        context.zone,
                        { col = col, row = row, colSpan = 1, rowSpan = 1 },
                        dimensions.columns,
                        dimensions.rows,
                        4
                    )
                ),
            }
        end
    elseif stage <= batches * 2 then
        for index = (stage - batches - 1) * 4 + 1, (stage - batches) * 4 do
            state.previews[index] = {
                visible = false,
                background = lvgl.rectangle(state.screen, {
                    x = 0,
                    y = 0,
                    w = 1,
                    h = 1,
                    color = context.theme.color.surface,
                    filled = true,
                }),
                text = label(state.screen, { x = 0, y = 0, w = 1, h = 1 }, "", context.theme.color.text),
            }
            state.controls[index] = {}
            lvgl.hide(state.previews[index].background)
            lvgl.hide(state.previews[index].text)
        end
    elseif stage == batches * 2 + 1 then
        state.addPanel = context.primitives.panel(
            state.screen,
            { x = 0, y = 0, w = 115, h = 63 },
            context.theme,
            { accent = context.theme.color.textMuted, border = context.theme.color.border, borderWidth = 0 }
        )
        state.addSymbolWidth = context.themeBuilder.measureText(MIDSIZE, "+")
        state.addSymbolHeight = context.themeBuilder.fontHeight(MIDSIZE)
        state.addLabel = label(
            state.addPanel.root,
            { x = 0, y = 0, w = state.addSymbolWidth, h = state.addSymbolHeight },
            "+",
            context.theme.color.textMuted,
            MIDSIZE
        )
    elseif stage == batches * 2 + 2 then
        -- EdgeTX reports FIRST/SLIDE relative to the deepest clickable Window,
        -- but TAP is dashboard-local. Keep the gesture in one coordinate space.
        state.input = lvgl.box(state.screen, {
            x = 0,
            y = 0,
            w = context.zone.w,
            h = context.zone.h,
            opacity = 0,
            scrollDir = 0,
        })
        -- Dense grids cannot also lay out every control in the final render.
        syncControls(state)
    else
        render(context, state)
        state.buildStage = nil
        lvgl.show(state.screen)
        -- A resumed draft differs from the committed dashboard just rebuilt.
        state.previewPending = state.handlers.resumed or nil
        return true
    end
    state.buildStage = stage + 1
    return true
end

function uiModule.close(context)
    local state = context.editorUi
    if not state then
        return
    end
    context.editorDrawerModule.close(state)
    state.screen:clear()
    lvgl.hide(state.screen)
    if context.editorScreen and context.editorScreen.box == state.screen then
        context.editorScreen.clearing = true
    end
    lvgl.show(context.page)
    context.editorUi = nil
end

function uiModule.saveFailure(context, message)
    local state = context.editorUi
    state.saving = nil
    state.saveFailed, state.statusError = true, true
    state.status = "Cannot save layout: " .. tostring(message)
    state.handlers.logError("save", message)
    if state.debrief then
        state.drawerPending = { action = "list" }
        return
    end
    state.statusLabel:set({ text = state.status })
    lvgl.show(state.statusLabel)
end

local function hit(rect, x, y)
    return x >= rect.x and x < rect.x + rect.w and y >= rect.y and y < rect.y + rect.h
end

local function coordinates(context, touch)
    if type(touch) ~= "table" or type(touch.x) ~= "number" or type(touch.y) ~= "number" then
        return
    end
    local x, y = touch.x, touch.y
    local left, top = context.left or 0, context.top or 0
    if x >= left and x < left + context.zone.w and y >= top and y < top + context.zone.h then
        x, y = x - left, y - top
    end
    return x, y
end

local function panelIndex(state, x, y)
    for index, controls in ipairs(state.controls) do
        local rect = index <= #state.session.draft.panels and controls.rect
        if rect and hit(rect, x, y) then
            return index
        end
    end
end

local function drag(context, state, event, touch)
    if matches(event, "EVT_TOUCH_BREAK") then
        state.drag = nil
        return true
    end
    local x, y = coordinates(context, touch)
    if not x then
        return false
    end
    if matches(event, "EVT_TOUCH_FIRST") then
        for index, controls in ipairs(state.controls) do
            local rect = index <= #state.session.draft.panels and controls.rect
            if rect and hit(rect, x, y) then
                state.handlers.editor.select(state.session, index)
                state.keyAdd = false
                -- Each outer third of a corner resizes from it; the rest moves.
                local cornerWidth, cornerHeight = rect.w / 3, rect.h / 3
                local left, right = x < rect.x + cornerWidth, x >= rect.x + rect.w - cornerWidth
                local top, bottom = y < rect.y + cornerHeight, y >= rect.y + rect.h - cornerHeight
                if (left or right) and (top or bottom) then
                    local pending, err = state.handlers.editor.beginResize(state.session, left, top)
                    if not pending then
                        state.status, state.statusError = tostring(err), true
                        state.handlers.logError("resize", err)
                        render(context, state)
                        return true
                    end
                    state.drag = {
                        x = x,
                        y = y,
                        resize = true,
                        left = left,
                        top = top,
                        offsetX = x - (left and rect.x or rect.x + rect.w),
                        offsetY = y - (top and rect.y or rect.y + rect.h),
                        positions = {},
                        pending = pending,
                    }
                    return true
                end
                state.drag = {
                    x = x,
                    y = y,
                    offsetX = x - rect.x,
                    offsetY = y - rect.y,
                    positions = {},
                    pending = assert(state.handlers.editor.beginMove(state.session)),
                }
                return true
            end
        end
    elseif matches(event, "EVT_TOUCH_SLIDE") and state.drag then
        local drag = state.drag
        -- Jitter within a tap's slop must not move or resize the panel.
        if
            not drag.started
            and math.abs(x - drag.x) <= context.gesture.SLOP
            and math.abs(y - drag.y) <= context.gesture.SLOP
        then
            return true
        end
        drag.started = true
        local nearest, distance
        local columns = state.session.draft.grid.columns
        for _, position in ipairs(state.drag.positions) do
            local first = state.cells[position.row * columns + position.col + 1].rect
            local edgeX, edgeY = first.x, first.y
            if state.drag.resize then
                local last =
                    state.cells[(position.row + position.rowSpan - 1) * columns + position.col + position.colSpan].rect
                edgeX = state.drag.left and edgeX or last.x + last.w
                edgeY = state.drag.top and edgeY or last.y + last.h
            end
            local dx, dy = x - state.drag.offsetX - edgeX, y - state.drag.offsetY - edgeY
            local candidate = dx * dx + dy * dy
            if not distance or candidate < distance then
                nearest, distance = position, candidate
            end
        end
        if nearest then
            local p = state.session.draft.panels[state.session.selected]
            local moved, err
            if state.drag.resize then
                moved, err = state.handlers.editor.resize(
                    state.session,
                    nearest.colSpan - p.colSpan,
                    nearest.rowSpan - p.rowSpan,
                    nearest.col,
                    nearest.row
                )
            else
                moved, err = state.handlers.editor.move(state.session, nearest.col - p.col, nearest.row - p.row)
            end
            if not moved then
                state.status, state.statusError = tostring(err), true
                state.handlers.logError(state.drag.resize and "resize" or "move", err)
            end
            state.renderPending = true
        end
        return true
    end
    return false
end

--- Open the grid size picker when the editor is idle on its grid.
function uiModule.openGridSize(context)
    local state = context.editorUi
    if
        not state
        or state.debrief
        or state.mode ~= "menu"
        or state.buildStage
        or state.saving
        or state.previewPending
        or state.previewRefresh
        or state.exitCommand
        or state.nativeInput
        or state.drawerPending
        or state.drawerBuild ~= nil
    then
        return false
    end
    state.drag = nil
    state.drawerPending = { action = "grid" }
    return true
end

function uiModule.handle(context, event, touch)
    local state = context.editorUi
    if
        not state
        or state.buildStage
        or state.saving
        or state.previewPending
        or state.previewRefresh
        or state.exitCommand
        or state.nativeInput
    then
        return false
    end
    -- Modal input, including picker/keyboard RTN, belongs to native LVGL.
    if state.mode ~= "menu" or state.debrief then
        return true
    end
    local tap
    if context.gesture.touch(event) then
        state.press, tap = context.gesture.track(state.press, event, touch)
    end
    local x, y = coordinates(context, tap)
    local target = x and (state.addRect and hit(state.addRect, x, y) and "add" or panelIndex(state, x, y))
    if target == "add" then
        openDrawer(context, state, "add")
        return true
    elseif target then
        state.handlers.editor.select(state.session, target)
        openDrawer(context, state, "configure")
        return true
    end
    if drag(context, state, event, touch) then
        return true
    end
    if matches(event, "EVT_TOUCH_TAP") then
        return false
    elseif matches(event, "EVT_VIRTUAL_EXIT") then
        if state.session.dirty then
            context.editorDrawerModule.openExit(context, state)
        else
            state.handlers.close(false)
        end
        return true
    elseif matches(event, "EVT_VIRTUAL_ENTER") then
        openDrawer(context, state, (state.keyAdd or #state.session.draft.panels == 0) and "add" or "configure")
        return true
    else
        local previous = matches(event, "EVT_VIRTUAL_PREV")
            or matches(event, "EVT_ROT_LEFT")
            or keyMatches(event, "KEY_LEFT")
        local nextPanel = matches(event, "EVT_VIRTUAL_NEXT")
            or matches(event, "EVT_ROT_RIGHT")
            or keyMatches(event, "KEY_RIGHT")
        if previous or nextPanel then
            local count = #state.session.draft.panels
            local total = count + (state.addRect and 1 or 0)
            if total > 0 then
                local index = state.keyAdd and count + 1 or state.session.selected
                index = ((index - 1 + (previous and -1 or 1)) % total) + 1
                state.keyAdd = index > count
                if not state.keyAdd then
                    state.handlers.editor.select(state.session, index)
                end
                state.status = state.keyAdd and "Add panel: ENTER"
                    or (state.session.draft.panels[index].id .. ": ENTER for settings")
                state.statusError = true
                render(context, state)
            end
            return true
        end
    end
    return false
end

return uiModule
