-- SPDX-License-Identifier: GPL-2.0-only

local module = {}

--- Bind host operations once; callbacks retain their original work limits.
---@param dependencies table
---@return table
function module.new(dependencies)
    local addError = dependencies.addError
    local logError = dependencies.logError
    local showErrors = dependencies.showErrors
    local loadModule = dependencies.loadModule
    local isFullScreen = dependencies.isFullScreen
    local buildPanel = dependencies.buildPanel
    local registerThresholds = dependencies.registerThresholds
    local updateEmptyHint = dependencies.updateEmptyHint

    -- Panel updates per call; a grid change moves every panel, which cannot
    -- happen in one callback on dense grids.
    local GEOMETRY_UPDATES = 1
    -- A full 4 x 4 layout.
    local ADOPT_PANELS = 16

    --- Move live panels to the document's geometry, a few at a time.
    ---@return boolean ok
    ---@return string? error
    ---@return boolean? more Panels still need moving.
    local function previewLayout(context, document)
        local dimensions = document.grid
        local updates = 0
        local placements = {}
        for _, placement in ipairs(document.panels) do
            placements[placement.id] = placement
        end
        for _, entry in ipairs(context.panels) do
            local placement = placements[entry.placement.id]
            local visible = placement ~= nil and placement.type == entry.placement.type
            if entry.editorVisible ~= visible then
                local visibility = visible and lvgl.show or lvgl.hide
                visibility(entry.container)
                entry.editorVisible = visible
            end
            if visible and not entry.failed then
                local previous = entry.editorPlacement or entry.placement
                if
                    previous.col ~= placement.col
                    or previous.row ~= placement.row
                    or previous.colSpan ~= placement.colSpan
                    or previous.rowSpan ~= placement.rowSpan
                    or (previous.columns or context.document.grid.columns) ~= dimensions.columns
                    or (previous.rows or context.document.grid.rows) ~= dimensions.rows
                then
                    if updates == GEOMETRY_UPDATES then
                        return true, nil, true
                    end
                    updates = updates + 1
                    local rect, rectError =
                        context.grid.rect(context.zone, placement, dimensions.columns, dimensions.rows, 4)
                    if not rect then
                        return false, rectError
                    end
                    entry.container:set({ x = rect.x, y = rect.y, w = rect.w, h = rect.h })
                    local at = entry.frameAt
                    if at and document == context.document then
                        at.placement, at.grid = entry.placement, nil
                    elseif at then
                        at.placement, at.grid = placement, dimensions
                    end
                    local ok, updateError = context.panelHost.dispatch(
                        entry,
                        "update",
                        { x = 0, y = 0, w = rect.w, h = rect.h },
                        entry.settings,
                        nil,
                        placement
                    )
                    if not ok then
                        return false, entry.placement.id .. ": preview: " .. tostring(updateError)
                    end
                    entry.rect = nil
                    context.editorGeometryChanged = true
                    entry.editorPlacement = {
                        col = placement.col,
                        row = placement.row,
                        colSpan = placement.colSpan,
                        rowSpan = placement.rowSpan,
                        columns = dimensions.columns,
                        rows = dimensions.rows,
                    }
                end
            end
        end
        return true
    end

    --- Move panels back to the committed geometry; false while more remain.
    local function finishRestoration(context)
        local restored, restoreError, more = previewLayout(context, context.document)
        if not restored then
            addError(context, restoreError)
            showErrors(context)
        elseif more then
            return false
        end
        for _, entry in ipairs(context.panels) do
            entry.editorPlacement = nil
            entry.editorVisible = nil
        end
        context.editorGeometryChanged = nil
        return true
    end

    -- Values sameConfig has compared, so batches can charge for nesting.
    local visits = 0

    local function sameConfig(left, right)
        visits = visits + 1
        if type(left) ~= "table" or type(right) ~= "table" then
            return left == right
        end
        for key, value in pairs(left) do
            if not sameConfig(value, right[key]) then
                return false
            end
        end
        for key in pairs(right) do
            if left[key] == nil then
                return false
            end
        end
        return true
    end

    --- Keep the previewed dashboard after a save instead of reloading it.
    --- Returns false whenever the preview is not exactly what a reload would build.
    local function adoptSavedLayout(context, document)
        local current = context.document
        if not document or not current or context.stage or #context.errors > 0 or #context.rejected > 0 then
            return false
        end
        -- Adoption checks and rebinds every panel in one callback; denser
        -- layouts take the staged reload instead.
        if #document.panels > ADOPT_PANELS then
            return false
        end
        for key, value in pairs(document) do
            if key ~= "panels" and key ~= "debrief" and not sameConfig(value, current[key]) then
                return false
            end
        end
        for key in pairs(current) do
            if key ~= "panels" and key ~= "debrief" and document[key] == nil then
                return false
            end
        end
        if #document.panels ~= #context.panels then
            return false
        end
        local entries = {}
        for _, entry in ipairs(context.panels) do
            if
                entry.failed
                or entry.editorVisible == false
                or entry.module.id == "chart" and entry.instance.preview and entry.instance.previewMissing
            then
                return false
            end
            entries[entry.placement.id] = entry
        end
        local ordered = {}
        for index, placement in ipairs(document.panels) do
            local entry = entries[placement.id]
            if
                not entry
                or entry.placement.type ~= placement.type
                or not sameConfig(placement.config, entry.placement.config)
            then
                return false
            end
            local shown = entry.editorPlacement or entry.placement
            if
                shown.col ~= placement.col
                or shown.row ~= placement.row
                or shown.colSpan ~= placement.colSpan
                or shown.rowSpan ~= placement.rowSpan
            then
                return false
            end
            -- Settings can depend on span, so a resized panel must resolve to the
            -- same settings a reload would give it.
            if entry.placement.colSpan ~= placement.colSpan or entry.placement.rowSpan ~= placement.rowSpan then
                local resolved, warnings = context.panelHost.resolveSettings(
                    entry.module,
                    placement.config,
                    { colSpan = placement.colSpan, rowSpan = placement.rowSpan }
                )
                if #warnings > 0 or not sameConfig(resolved, entry.settings) then
                    return false
                end
            end
            ordered[index] = entry
        end
        -- The saved draft is owned by the closing editor session, which is
        -- discarded, so it becomes the active document without a copy.
        -- Panel services captured the live placement table, so it is updated in
        -- place and becomes the document's entry.
        for index, entry in ipairs(ordered) do
            local placement = entry.placement
            for key in pairs(placement) do
                placement[key] = nil
            end
            for key, value in pairs(document.panels[index]) do
                placement[key] = value
            end
            document.panels[index] = placement
            entry.editorPlacement = nil
            entry.editorVisible = nil
            if entry.frameAt then
                entry.frameAt.placement, entry.frameAt.grid = placement, nil
            end
            if entry.module.id == "chart" and entry.instance.preview then
                entry.instance.history = context.serviceRuntime.byId.history
                if entry.instance.history then
                    for _, series in ipairs(entry.instance.series) do
                        entry.instance.history:retain(series.feed)
                    end
                end
                entry.instance.preview = false
            end
        end
        context.panels = ordered
        context.document = document
        context.editorGeometryChanged = nil
        -- Previews never register, so Save is where draft thresholds take over.
        local telemetry = context.serviceRuntime and context.serviceRuntime.byId.telemetry
        if telemetry then
            telemetry:clearThresholds()
            for _, entry in ipairs(ordered) do
                registerThresholds(context, entry.placement.id, entry.module, entry.settings)
            end
        end
        if context.configureFlight then
            context.configureFlight(context)
        end
        if context.configureDebrief then
            context.configureDebrief(context)
        end
        return true
    end

    -- Comparison work per callback: each panel costs 4, each compared
    -- settings value 1, and resolving settings for a new size 20 more.
    local COMPARE_BATCH = 240

    local function startPanelPreview(context, document, preview)
        local placements, entries = {}, {}
        for _, placement in ipairs(document.panels) do
            placements[placement.id] = placement
        end
        for index, entry in ipairs(context.panels) do
            entries[index] = entry
        end
        return {
            actions = {},
            index = 1,
            preview = preview ~= false,
            grid = document.grid,
            document = document,
            placements = placements,
            entries = entries,
            existing = {},
            compared = 0,
        }
    end

    --- Compare a batch of panels with the document, queueing an action for
    --- each changed or new panel.
    local function comparePanels(context, job)
        local entries, placements, existing = job.entries, job.placements, job.existing
        local work, start = 0, visits
        while job.compared < #entries and work + visits - start < COMPARE_BATCH do
            work = work + 4
            job.compared = job.compared + 1
            local entry = entries[job.compared]
            local placement = placements[entry.placement.id]
            existing[entry.placement.id] = true
            local changed = not placement
                or placement.type ~= entry.placement.type
                or not sameConfig(placement.config, entry.placement.config)
            if not changed and not job.preview then
                changed = entry.failed or type(entry.instance) == "table" and entry.instance.preview == true
                if
                    not changed
                    and (entry.placement.colSpan ~= placement.colSpan or entry.placement.rowSpan ~= placement.rowSpan)
                then
                    work = work + 20
                    local settings, warnings = context.panelHost.resolveSettings(
                        entry.module,
                        placement.config,
                        { colSpan = placement.colSpan, rowSpan = placement.rowSpan }
                    )
                    changed = #warnings > 0 or not sameConfig(settings, entry.settings)
                end
            end
            if changed then
                job.actions[#job.actions + 1] = { entry = entry, placement = placement }
            end
        end
        if job.compared < #entries then
            return
        end
        for _, placement in ipairs(job.document.panels) do
            if not existing[placement.id] then
                job.actions[#job.actions + 1] = { placement = placement }
            end
        end
        job.entries, job.placements, job.existing, job.document = nil, nil, nil, nil
    end

    local function advancePanelPreview(context, job)
        if job.entries then
            -- Rebuilds start in the callback after the comparison ends.
            comparePanels(context, job)
            return false
        end
        local action = job.actions[job.index]
        if not action then
            return true
        end
        if action.initialRefresh then
            local entry = action.initialRefresh
            local ok, message = context.panelHost.dispatch(entry, "refresh", false, context.scheduler.budget.slots)
            if not ok then
                return true, entry.placement.id .. ": preview refresh: " .. tostring(message)
            end
            entry.instance.initialRefresh = nil
            job.index = job.index + 1
            return false
        end
        if not action.retired then
            if job.preview then
                context.editorPreviewChanged = true
            end
            local entry = action.entry
            if entry then
                -- Retire callbacks before rebuilding, in a separate foreground callback.
                local ok, destroyError = context.panelHost.dispatch(entry, "destroy")
                if not ok and destroyError then
                    return true, entry.placement.id .. ": preview destroy: " .. destroyError
                end
                if not job.preview and not action.placement then
                    registerThresholds(context, entry.placement.id)
                end
                entry.container:clear()
                lvgl.hide(entry.container)
                context.editorPreviewContainers = context.editorPreviewContainers or {}
                context.editorPreviewContainers[#context.editorPreviewContainers + 1] = entry.container
                for index, current in ipairs(context.panels) do
                    if current == entry then
                        table.remove(context.panels, index)
                        context.tasksDirty = true
                        break
                    end
                end
            end
            action.retired = true
            if not action.placement then
                job.index = job.index + 1
            end
            return false
        end
        local pool = context.editorPreviewContainers or {}
        local container = table.remove(pool)
        local placement = job.preview and context.editorModule.clone(action.placement) or action.placement
        local entry, buildError, failedContainer = buildPanel(context, placement, container, job.preview, job.grid)
        if not entry then
            if failedContainer or container then
                context.editorPreviewContainers = pool
                pool[#pool + 1] = failedContainer or container
            end
            return true, placement.id .. ": preview: " .. tostring(buildError)
        end
        if entry.instance.initialRefresh then
            action.initialRefresh = entry
        else
            job.index = job.index + 1
        end
        return false
    end

    local function restorePreview(context)
        if context.editorRestore then
            return
        end
        if context.editorPreviewChanged then
            context.editorPreviewChanged = nil
            context.editorRestore = startPanelPreview(context, context.document, false)
        elseif context.editorGeometryChanged then
            context.editorRestore = { actions = {}, index = 1, preview = false }
        elseif not finishRestoration(context) then
            context.editorRestore = { actions = {}, index = 1, preview = false }
        end
    end

    local function advanceRestore(context)
        local job = context.editorRestore
        local done, restoreError = advancePanelPreview(context, job)
        if restoreError then
            addError(context, "editor restore: " .. restoreError)
            showErrors(context)
            job.index = job.index + 1
            return
        end
        if not done or not finishRestoration(context) then
            return
        end
        local entries, ordered = {}, {}
        for _, entry in ipairs(context.panels) do
            entries[entry.placement.id] = entry
        end
        for _, placement in ipairs(context.document.panels) do
            local entry = entries[placement.id]
            if entry then
                ordered[#ordered + 1] = entry
            end
        end
        context.panels = ordered
        context.editorRestore = nil
        updateEmptyHint(context)
    end

    -- Work units gathered per callback: each panel costs THRESHOLD_PANEL and
    -- each threshold it declares one more.
    local THRESHOLD_BATCH, THRESHOLD_PANEL = 24, 4

    --- Gather a draft's thresholds by sensor, as the telemetry registry would
    --- own them once saved, a few panels per callback. `job.panels` names the
    --- panels; each resolves through the module of a panel of its type already
    --- built for the editor. Returns true and the thresholds once every panel
    --- has been read.
    local function draftThresholds(context, job)
        local telemetry = context.serviceRuntime and context.serviceRuntime.byId.telemetry
        local panels = job.panels
        if not telemetry or type(panels) ~= "table" then
            return true, nil
        end
        if not job.modules then
            local modules = {}
            for _, entry in ipairs(context.panels or {}) do
                if type(entry.module) == "table" and entry.placement then
                    modules[entry.placement.type] = entry.module
                end
            end
            job.modules, job.map, job.index = modules, {}, 0
        end
        local modules, map, work = job.modules, job.map, 0
        local index = job.index
        while index < #panels and work < THRESHOLD_BATCH do
            index = index + 1
            work = work + THRESHOLD_PANEL
            local placement = panels[index]
            local panel = type(placement) == "table" and modules[placement.type]
            local hook = panel and rawget(panel, "thresholds")
            if type(hook) == "function" then
                local settings = context.panelHost.resolveSettings(
                    panel,
                    placement.config,
                    { colSpan = placement.colSpan, rowSpan = placement.rowSpan }
                )
                local ok, list = pcall(hook, settings)
                if ok and type(list) == "table" then
                    -- Draft order is layout order, so the first panel
                    -- setting a sensor owns it as telemetry.ownedThresholds
                    -- rules.
                    local owned = telemetry.ownedThresholds({ { id = 1 } }, { list })
                    for sensor, spec in pairs(owned) do
                        if map[sensor] == nil then
                            map[sensor] = spec
                        end
                        work = work + 1
                    end
                end
            end
        end
        job.index = index
        return index == #panels, map
    end

    --- Enter the editor while preserving the current dashboard until saving succeeds.
    ---@param context AeroGridContext
    ---@return boolean opened
    local function openEditor(context)
        -- true opens the Flight debrief page, false the layout grid, and nil
        -- resumes a set-aside draft where it stopped.
        local debriefRequest = context.editorDebriefRequest
        context.editorDebriefRequest = nil
        if
            not isFullScreen()
            or context.stage
            or context.reloadState
            or context.editorRestore
            or not context.document
        then
            return false
        end
        if not context.settingsUiModule then
            local module, moduleError = loadModule(context.path, "lib/settings_ui.lua")
            if not module then
                addError(context, "settings UI: " .. tostring(moduleError))
                showErrors(context)
                return false
            end
            context.settingsUiModule = module
        end
        if not context.editorModule then
            local module, moduleError = loadModule(context.path, "lib/editor.lua")
            if not module then
                addError(context, "editor: " .. tostring(moduleError))
                showErrors(context)
                return false
            end
            context.editorModule = module
        end
        if not context.editorUiModule then
            local module, moduleError = loadModule(context.path, "lib/editor_ui.lua")
            if not module then
                addError(context, "editor UI: " .. tostring(moduleError))
                showErrors(context)
                return false
            end
            context.editorUiModule = module
        end
        if not context.editorDrawerModule then
            local module, moduleError = loadModule(context.path, "lib/editor_drawer.lua")
            if not module then
                addError(context, "editor drawer: " .. tostring(moduleError))
                showErrors(context)
                return false
            end
            context.editorDrawerModule = module
        end
        local resumed = context.editorStash
        local debrief = debriefRequest
        if debrief == nil then
            debrief = resumed ~= nil and resumed.debriefMode == true
        end
        if debrief and not context.debriefPageModule then
            local module, moduleError = loadModule(context.path, "lib/debrief_page.lua")
            if not module then
                addError(context, "debrief page: " .. tostring(moduleError))
                showErrors(context)
                return false
            end
            context.debriefPageModule = module
        end

        context.editorPanelCache = context.editorPanelCache or {}
        local function loadPanel(typeName)
            if context.editorPanelCache[typeName] then
                return context.editorPanelCache[typeName]
            end
            if type(typeName) ~= "string" or not string.match(typeName, "^[%w_-]+$") then
                return nil, "invalid panel type"
            end
            local panel, panelError =
                loadModule(context.path, "panels/" .. typeName .. ".lua", context.scheduler.budget, context.armedConfig)
            if panel then
                context.editorPanelCache[typeName] = panel
            end
            return panel, panelError
        end

        -- A draft set aside when fullscreen was left resumes where it stopped.
        context.editorStash = nil
        local created, session, sessionError = true, resumed, nil
        if not resumed then
            local document = context.document
            if context.debriefGenerated and document then
                -- A derived debrief is rebuilt when its page opens, so the
                -- session need not copy it.
                document = {}
                for key, value in pairs(context.document) do
                    document[key] = value
                end
                document.debrief = nil
            end
            created, session, sessionError = pcall(
                context.editorModule.new,
                document,
                context.grid,
                context.layoutValidator,
                context.panelHost,
                loadPanel,
                true
            )
        end
        if not created or not session then
            addError(context, "editor: " .. tostring(sessionError or session))
            showErrors(context)
            return false
        end

        if not resumed then
            -- A debrief still being derived after the load counts as derived:
            -- the debrief page derives it from the draft itself.
            local deriving = context.debriefDerivePending ~= nil and session.draft.debrief == nil
            context.editorModule.setDebriefDerived(session, context.debriefGenerated or deriving)
        end
        context.editorSession = session
        session.debriefMode = debrief
        local handlers = {
            editor = context.editorModule,
            debriefThresholds = function(job)
                return draftThresholds(context, job)
            end,
            logError = function(operation, message)
                local placement = session.draft.panels[session.selected]
                logError(
                    context,
                    "editor "
                        .. tostring(operation)
                        .. (placement and (" panel=" .. placement.id .. " type=" .. placement.type) or "")
                        .. ": "
                        .. tostring(message)
                )
            end,
            resumed = resumed ~= nil,
            debrief = debrief,
            preview = function(document)
                return previewLayout(context, document)
            end,
            startPreview = function(document)
                return startPanelPreview(context, document)
            end,
            advancePreview = function(job)
                return advancePanelPreview(context, job)
            end,
            layoutName = function()
                return context.layoutName
            end,
            isEmpty = function(name)
                return context.layoutStore.isEmpty(name)
            end,
            validName = function(name)
                return context.layoutStore.validName(name)
            end,
            exists = function(name)
                return context.layoutStore.exists(context.path, name)
            end,
            suggestName = function()
                local info = model and model.getInfo and model.getInfo()
                return context.layoutStore.suggestName(context.path, info and info.name)
            end,
            startSave = function(document, name)
                name = name or context.layoutName
                if session.debriefDerived and document.debrief ~= nil then
                    -- A derived debrief is rebuilt from the saved panels.
                    local saved = {}
                    for key, value in pairs(document) do
                        saved[key] = value
                    end
                    saved.debrief = nil
                    document = saved
                end
                context.editorSavedDocument = document
                local state = context.layoutStore.startSave(
                    context.path,
                    name,
                    document,
                    context.yaml,
                    context.layoutValidator,
                    context.grid
                )
                state.name = name
                return state
            end,
            advanceSave = function(state)
                local done, saved, saveError = context.layoutStore.advanceSave(state)
                if saved and state.name == context.layoutName then
                    context.layoutPath = state.filename
                    context.layoutOrigin = "user"
                end
                return done, saved, saveError
            end,
            --- `saved` is true only when the dashboard's own layout was written;
            --- after Save As this dashboard keeps showing its committed layout.
            close = function(saved)
                context.editorUiModule.close(context)
                if not saved then
                    restorePreview(context)
                end
                context.editorSession = nil
                if saved then
                    context.editorPreviewChanged = nil
                    if not adoptSavedLayout(context, context.editorSavedDocument) then
                        context.reloadState = "clear"
                    end
                end
                context.editorSavedDocument = nil
            end,
        }
        local opened, openError = pcall(context.editorUiModule.open, context, session, handlers)
        if not opened then
            if context.editorUi then
                pcall(context.editorUiModule.close, context)
            end
            context.editorSession = nil
            lvgl.show(context.page)
            addError(context, "editor UI: " .. tostring(openError))
            showErrors(context)
            return false
        end
        context.touchTapHandled = true
        context.editorPress = nil
        updateEmptyHint(context)
        return true
    end

    --- Advance editor setup or saving without discarding a failed save's draft.
    local function advanceEditor(context)
        local saving = context.editorUi.saving ~= nil
        local advanced, advanceError = pcall(context.editorUiModule.advance, context)
        if not advanced then
            if saving then
                context.editorUiModule.saveFailure(context, advanceError)
            else
                context.editorUiModule.close(context)
                restorePreview(context)
                context.editorSession = nil
                addError(context, "editor UI: " .. tostring(advanceError))
                showErrors(context)
            end
        end
    end

    --- Whether input starts fullscreen editing.
    ---@param context AeroGridContext
    ---@param widgetEvent any
    ---@param touchState any
    ---@return boolean
    local function editorEntryHit(context, widgetEvent, touchState, held)
        if
            not isFullScreen()
            or context.stage
            or context.reloadState
            or context.editorRestore
            or context.editorUi
            or context.runtimeFailed
            or not context.document
        then
            return false
        end
        local enter = _G.EVT_VIRTUAL_ENTER
        if enter ~= nil and widgetEvent == enter then
            return true
        end
        if
            (not held and (not _G.EVT_TOUCH_LONG or widgetEvent ~= _G.EVT_TOUCH_LONG))
            or type(touchState) ~= "table"
            or type(touchState.x) ~= "number"
            or type(touchState.y) ~= "number"
        then
            return false
        end
        local x, y = touchState.x, touchState.y
        local left, top = context.left or 0, context.top or 0
        if x >= left and x < left + context.zone.w and y >= top and y < top + context.zone.h then
            x, y = x - left, y - top
        end
        local layout = context.document.grid
        local col, row, colGap, rowGap = context.grid.cellAt(context.zone, x, y, layout.columns, layout.rows, 4)
        if col then
            local covers = context.grid.covers
            for _, entry in ipairs(context.panels) do
                if covers(entry.placement, col, row, colGap, rowGap) then
                    return true
                end
            end
        end
        -- An empty dashboard must still offer a way to start adding panels.
        return #context.panels == 0 and x >= 0 and x < context.zone.w and y >= 0 and y < context.zone.h
    end

    return {
        restorePreview = restorePreview,
        advanceRestore = advanceRestore,
        openEditor = openEditor,
        advanceEditor = advanceEditor,
        editorEntryHit = editorEntryHit,
    }
end

return module
