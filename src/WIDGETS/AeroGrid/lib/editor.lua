-- SPDX-License-Identifier: GPL-2.0-only

--- In-memory dashboard editing and all-or-nothing layout validation.

local editor = {}

editor.CATALOG = {
    { type = "output", label = "Channel output" },
    { type = "chart", label = "Chart" },
    { type = "flight-counter", label = "Flight counter" },
    { type = "flight-mode", label = "Flight mode" },
    { type = "flight-timer", label = "Flight timer" },
    { type = "host-diagnostics", label = "Host diagnostics" },
    { type = "link-status", label = "Link status" },
    { type = "metric", label = "Metric" },
    { type = "model-identity", label = "Model identity" },
    { type = "navigation", label = "Navigation" },
    { type = "rx-battery", label = "RX battery" },
    { type = "state", label = "State" },
    { type = "trim-panel", label = "Trim" },
    { type = "tx-battery", label = "TX battery" },
}

local function copy(value, seen)
    if type(value) ~= "table" then
        return value
    end
    seen = seen or {}
    if seen[value] then
        return seen[value]
    end
    local result = {}
    seen[value] = result
    for key, child in pairs(value) do
        result[copy(key, seen)] = copy(child, seen)
    end
    return result
end

local function safeIdentifier(value)
    return type(value) == "string" and string.match(value, "^[%w_-]+$") ~= nil
end

local function supportsSpan(module, colSpan, rowSpan)
    local spans = module.supportedSpans
    if spans == nil then
        return true
    end
    local name = tostring(colSpan) .. "x" .. tostring(rowSpan)
    for _, span in ipairs(spans) do
        if span == "any" or span == name then
            return true
        end
    end
    return false
end

local function overlapsAny(grid, placements, placement, except)
    for index, existing in ipairs(placements) do
        if index ~= except and grid.overlaps(existing, placement) then
            return existing
        end
    end
    return nil
end

local function validateSetting(setting, value)
    if value == nil then
        return setting.required ~= true, setting.key .. " is required"
    end
    if setting.type and type(value) ~= setting.type then
        return false, setting.key .. " must be a " .. setting.type
    end
    if type(value) == "number" and (value ~= value or value == math.huge or value == -math.huge) then
        return false, setting.key .. " must be a finite number"
    end
    if type(value) == "number" then
        if type(setting.min) == "number" and value < setting.min then
            return false, setting.key .. " must be at least " .. tostring(setting.min)
        end
        if type(setting.max) == "number" and value > setting.max then
            return false, setting.key .. " must be at most " .. tostring(setting.max)
        end
        if type(setting.step) == "number" and setting.step > 0 and type(setting.min) == "number" then
            local steps = (value - setting.min) / setting.step
            -- Radio Lua uses single-precision numbers; decimal steps accumulate
            -- rounding error proportional to the number of steps.
            local tolerance = 0.000001 * math.max(1, math.abs(steps))
            if math.abs(steps - math.floor(steps + 0.5)) > tolerance then
                return false, setting.key .. " must use steps of " .. tostring(setting.step)
            end
        end
    end
    if setting.choices then
        for _, choice in ipairs(setting.choices) do
            if value == choice then
                return true
            end
        end
        return false, setting.key .. " must be one of " .. table.concat(setting.choices, ", ")
    end
    return true
end

local function settingsFor(module, config)
    local values, knownConfig, errors = {}, {}, {}
    for _, setting in ipairs(module.settings or {}) do
        if type(setting) ~= "table" or type(setting.key) ~= "string" then
            errors[#errors + 1] = "panel has a malformed setting declaration"
        else
            local value = config[setting.key]
            if value == nil then
                value = setting.default
            end

            values[setting.key] = copy(value)
            if config[setting.key] ~= nil then
                knownConfig[setting.key] = copy(config[setting.key])
            end
            local valid, message = validateSetting(setting, value)
            if not valid then
                errors[#errors + 1] = message
            end
        end
    end
    return values, knownConfig, errors
end

local function validatePanelSettings(module, settings, knownConfig, span)
    if type(module.validateSettings) ~= "function" then
        return true
    end
    local ok, reported = pcall(module.validateSettings, settings, span, knownConfig)
    if not ok then
        return false, "validateSettings raised: " .. tostring(reported)
    end
    if type(reported) == "table" and #reported > 0 then
        return false, table.concat(reported, "; ")
    end
    return true
end

--- Create an editor session from a validated layout document.
---@param document table
---@param grid table Grid module.
---@param layout table Layout validator.
---@param panelHost table Panel contract implementation.
---@param loadPanel fun(typeName: string): table?, string?
---@param staged? boolean Copy panels incrementally during editor startup.
---@return table? session
---@return string? error
function editor.new(document, grid, layout, panelHost, loadPanel, staged)
    if type(document) ~= "table" or type(document.panels) ~= "table" then
        return nil, "cannot edit an invalid layout"
    end
    local header = document
    if staged then
        header = {}
        for key, value in pairs(document) do
            if key ~= "panels" then
                header[key] = value
            end
        end
        header.panels = {}
    end
    local session = {
        original = copy(header),
        draft = copy(header),
        copying = staged and document.panels or nil,
        grid = grid,
        layout = layout,
        panelHost = panelHost,
        loadPanel = loadPanel,
        selected = #document.panels > 0 and 1 or 0,
        dirty = false,
        errors = {},
    }
    return session
end

function editor.copyPanel(session)
    local index = #session.draft.panels + 1
    local placement = session.copying[index]
    if placement then
        session.original.panels[index] = copy(placement)
        session.draft.panels[index] = copy(placement)
    else
        session.copying = nil
    end
end

function editor.clone(value)
    return copy(value)
end

function editor.setGridSize(session, size)
    if size ~= 4 and size ~= 6 and size ~= 8 then
        return false, "grid must be 4 x 4, 6 x 6, or 8 x 8"
    end
    local screenError = session.grid.sizeError(size)
    if screenError then
        return false, screenError
    end
    for _, placement in ipairs(session.draft.panels) do
        local valid = session.grid.validatePlacement(placement, size, size)
        if not valid then
            return false, "Move or resize panel " .. placement.id .. " before choosing a smaller grid."
        end
    end
    local dimensions = session.draft.grid
    if dimensions.columns ~= size or dimensions.rows ~= size then
        dimensions.columns, dimensions.rows = size, size
        session.dirty = true
    end
    return true
end

function editor.select(session, index)
    local count = #session.draft.panels
    if count == 0 then
        session.selected = 0
        return false, "layout has no panels"
    end
    if type(index) ~= "number" or index % 1 ~= 0 then
        return false, "panel selection must be an integer"
    end
    session.selected = ((index - 1) % count) + 1
    return true
end

local function getPanelModule(session, typeName)
    local module, moduleError = session.loadPanel(typeName)
    if not module then
        return nil, moduleError or ("cannot load panel " .. tostring(typeName))
    end
    local valid, validationError = session.panelHost.validateModule(module, typeName)
    if not valid then
        return nil, validationError
    end
    return module
end

--- Cells covered by panels other than `excluded`, keyed by row * columns + col.
local function occupancy(session, excluded)
    local occupied, columns = {}, session.draft.grid.columns
    for index, panel in ipairs(session.draft.panels) do
        if index ~= excluded then
            for row = panel.row, panel.row + panel.rowSpan - 1 do
                for col = panel.col, panel.col + panel.colSpan - 1 do
                    occupied[row * columns + col] = true
                end
            end
        end
    end
    return occupied
end

local function areaFree(occupied, columns, col, row, colSpan, rowSpan)
    for y = row, row + rowSpan - 1 do
        for x = col, col + colSpan - 1 do
            if occupied[y * columns + x] then
                return false
            end
        end
    end
    return true
end

local function freePlacement(session, colSpan, rowSpan, occupied)
    local columns = session.draft.grid.columns
    for row = 0, session.draft.grid.rows - rowSpan do
        for col = 0, columns - colSpan do
            if areaFree(occupied, columns, col, row, colSpan, rowSpan) then
                return { col = col, row = row, colSpan = colSpan, rowSpan = rowSpan }
            end
        end
    end
    return nil
end

local function candidateSpans(module)
    local result, seen = {}, {}
    local spans = module.supportedSpans
    if type(spans) == "table" then
        for _, span in ipairs(spans) do
            if span == "any" then
                return { { 1, 1 } }
            end
            local width, height
            if type(span) == "string" then
                width, height = string.match(span, "^(%d+)x(%d+)$")
            end
            width, height = tonumber(width), tonumber(height)
            if width and height and not seen[span] then
                result[#result + 1] = { width, height }
                seen[span] = true
            end
        end
    end
    if #result == 0 and spans == nil then
        result[1] = { 1, 1 }
    end
    table.sort(result, function(first, second)
        local firstArea, secondArea = first[1] * first[2], second[1] * second[2]
        if firstArea ~= secondArea then
            return firstArea < secondArea
        end
        if first[2] ~= second[2] then
            return first[2] < second[2]
        end
        return first[1] < second[1]
    end)
    return result
end

function editor.availablePositions(session, colSpan, rowSpan, excluded)
    local positions, occupied = {}, occupancy(session, excluded)
    local columns, rows = session.draft.grid.columns, session.draft.grid.rows
    for row = 0, rows - rowSpan do
        for col = 0, columns - colSpan do
            if areaFree(occupied, columns, col, row, colSpan, rowSpan) then
                positions[#positions + 1] = { col = col, row = row, colSpan = colSpan, rowSpan = rowSpan }
            end
        end
    end
    return positions
end

function editor.sizes(session)
    local placement = session.draft.panels[session.selected]
    if not placement then
        return {}
    end
    local module, moduleError = getPanelModule(session, placement.type)
    if not module then
        return nil, moduleError
    end
    local settings, knownConfig = settingsFor(module, placement.config or {})
    local sizes, occupied, columns = {}, occupancy(session, session.selected), session.draft.grid.columns
    for rowSpan = 1, session.draft.grid.rows do
        for colSpan = 1, columns do
            local candidate = {
                col = placement.col,
                row = placement.row,
                colSpan = colSpan,
                rowSpan = rowSpan,
            }
            if
                supportsSpan(module, colSpan, rowSpan)
                and placement.col + colSpan <= columns
                and placement.row + rowSpan <= session.draft.grid.rows
                and areaFree(occupied, columns, placement.col, placement.row, colSpan, rowSpan)
                and validatePanelSettings(module, settings, knownConfig, candidate)
            then
                sizes[#sizes + 1] = tostring(colSpan) .. "x" .. tostring(rowSpan)
            end
        end
    end
    return sizes
end
function editor.add(session, typeName)
    if not safeIdentifier(typeName) then
        return false, "invalid panel type"
    end
    local module, moduleError = getPanelModule(session, typeName)
    if not module then
        return false, moduleError
    end
    local placement
    local occupied = occupancy(session)
    -- A span that contains one that did not fit cannot fit either.
    local failed = {}
    for _, span in ipairs(candidateSpans(module)) do
        local width, height, contained = span[1], span[2], false
        for _, smaller in ipairs(failed) do
            if width >= smaller[1] and height >= smaller[2] then
                contained = true
                break
            end
        end
        if not contained then
            placement = freePlacement(session, width, height, occupied)
            if placement then
                break
            end
            failed[#failed + 1] = span
        end
    end
    if not placement then
        return false, "no free grid cells support this panel"
    end

    local used = {}
    for _, item in ipairs(session.draft.panels) do
        used[item.id] = true
    end
    local suffix, id = 1, typeName .. "-1"
    while used[id] do
        suffix = suffix + 1
        id = typeName .. "-" .. tostring(suffix)
    end

    local config = {}
    for _, setting in ipairs(module.settings or {}) do
        if
            type(setting) == "table"
            and type(setting.key) == "string"
            and setting.default ~= nil
            and not setting.drawerField
        then
            config[setting.key] = copy(setting.default)
        end
    end
    placement.id = id
    placement.type = typeName
    placement.config = config
    session.draft.panels[#session.draft.panels + 1] = placement
    session.selected = #session.draft.panels
    session.dirty = true
    return true
end

function editor.remove(session, index)
    index = index or session.selected
    if index < 1 or index > #session.draft.panels then
        return false, "no panel is selected"
    end
    table.remove(session.draft.panels, index)
    if #session.draft.panels == 0 then
        session.selected = 0
    else
        session.selected = math.min(index, #session.draft.panels)
    end
    session.dirty = true
    return true
end

local function findSelected(session)
    local index = session.selected
    local placement = session.draft.panels[index]
    if not placement then
        return nil, nil, "no panel is selected"
    end
    return placement, index
end

local function moveTarget(session, placement, index, col, row, occupied)
    local moved = { col = col, row = row, colSpan = placement.colSpan, rowSpan = placement.rowSpan }
    if not occupied then
        local valid, placementError =
            session.grid.validatePlacement(moved, session.draft.grid.columns, session.draft.grid.rows)
        if not valid then
            return nil, placementError
        end
    end
    local conflict, conflictIndex
    if occupied then
        local columns = session.draft.grid.columns
        for y = row, row + placement.rowSpan - 1 do
            for x = col, col + placement.colSpan - 1 do
                local otherIndex = occupied[y * columns + x]
                if otherIndex then
                    if conflictIndex and otherIndex ~= conflictIndex then
                        return nil, "overlaps panel " .. session.draft.panels[otherIndex].id
                    end
                    conflictIndex = otherIndex
                end
            end
        end
        conflict = conflictIndex and session.draft.panels[conflictIndex]
    else
        for otherIndex, other in ipairs(session.draft.panels) do
            if otherIndex ~= index and session.grid.overlaps(other, moved) then
                if conflict then
                    return nil, "overlaps panel " .. other.id
                end
                conflict, conflictIndex = other, otherIndex
            end
        end
    end
    if conflict then
        if
            conflict.col == col
            and conflict.row == row
            and conflict.colSpan == placement.colSpan
            and conflict.rowSpan == placement.rowSpan
        then
            return moved, nil, conflict, placement
        end
        local displaced = {
            col = placement.col,
            row = placement.row,
            colSpan = conflict.colSpan,
            rowSpan = conflict.rowSpan,
        }
        local reordered = false
        if col == placement.col then
            if conflict.row == placement.row + placement.rowSpan then
                displaced.col = conflict.col
                moved.row = placement.row + conflict.rowSpan
                reordered = true
            elseif placement.row == conflict.row + conflict.rowSpan then
                displaced.col = conflict.col
                moved.row = conflict.row
                displaced.row = conflict.row + placement.rowSpan
                reordered = true
            end
        elseif row == placement.row then
            if conflict.col == placement.col + placement.colSpan then
                displaced.row = conflict.row
                moved.col = placement.col + conflict.colSpan
                reordered = true
            elseif placement.col == conflict.col + conflict.colSpan then
                displaced.row = conflict.row
                moved.col = conflict.col
                displaced.col = conflict.col + placement.colSpan
                reordered = true
            end
        end
        if not reordered and (conflict.col ~= col or conflict.row ~= row) then
            return nil, "overlaps panel " .. conflict.id
        end
        local columns, rows = session.draft.grid.columns, session.draft.grid.rows
        if
            not session.grid.validatePlacement(displaced, columns, rows)
            or not session.grid.validatePlacement(moved, columns, rows)
            or session.grid.overlaps(displaced, moved)
        then
            return nil, "overlaps panel " .. conflict.id .. "; panels cannot swap"
        end
        if occupied then
            for _, area in ipairs({ displaced, moved }) do
                for y = area.row, area.row + area.rowSpan - 1 do
                    for x = area.col, area.col + area.colSpan - 1 do
                        local otherIndex = occupied[y * columns + x]
                        if otherIndex and otherIndex ~= conflictIndex then
                            return nil,
                                "overlaps panel " .. session.draft.panels[otherIndex].id .. "; panels cannot swap"
                        end
                    end
                end
            end
        else
            for otherIndex, other in ipairs(session.draft.panels) do
                if
                    otherIndex ~= index
                    and otherIndex ~= conflictIndex
                    and (session.grid.overlaps(other, displaced) or session.grid.overlaps(other, moved))
                then
                    return nil, "overlaps panel " .. other.id .. "; panels cannot swap"
                end
            end
        end
        return moved, nil, conflict, displaced
    end
    return moved, nil, conflict
end

--- Start collecting the positions the selected panel can move to.
--- Dense grids test many candidates, so `stepMove` spreads them over callbacks.
function editor.beginMove(session)
    local placement, index, selectionError = findSelected(session)
    if not placement then
        return nil, selectionError
    end
    local occupied, columns = {}, session.draft.grid.columns
    for otherIndex, other in ipairs(session.draft.panels) do
        if otherIndex ~= index then
            for row = other.row, other.row + other.rowSpan - 1 do
                for col = other.col, other.col + other.colSpan - 1 do
                    occupied[row * columns + col] = otherIndex
                end
            end
        end
    end
    return {
        move = true,
        session = session,
        placement = placement,
        index = index,
        occupied = occupied,
        row = 0,
        seen = {},
        positions = {},
    }
end

--- Test one grid row of move candidates; returns true once every row is done.
function editor.stepMove(job)
    local session, placement = job.session, job.placement
    local columns, rows = session.draft.grid.columns, session.draft.grid.rows
    local row = job.row
    if row > rows - placement.rowSpan then
        return true
    end
    for col = 0, columns - placement.colSpan do
        local moved = moveTarget(session, placement, job.index, col, row, job.occupied)
        if moved then
            local key = moved.row * columns + moved.col
            if not job.seen[key] then
                job.seen[key] = true
                job.positions[#job.positions + 1] = moved
            end
        end
    end
    job.row = row + 1
    return job.row > rows - placement.rowSpan
end

function editor.movePositions(session)
    local job, message = editor.beginMove(session)
    if not job then
        return nil, message
    end
    while not editor.stepMove(job) do
    end
    return job.positions
end

function editor.move(session, colDelta, rowDelta)
    local placement, index, selectionError = findSelected(session)
    if not placement then
        return false, selectionError
    end
    local moved, placementError, displaced, displacedPosition =
        moveTarget(session, placement, index, placement.col + colDelta, placement.row + rowDelta)
    if not moved then
        return false, placementError
    end
    if moved.col == placement.col and moved.row == placement.row then
        return true
    end
    if displaced then
        assert(displacedPosition, "swapped panel has no destination")
        displaced.col, displaced.row = displacedPosition.col, displacedPosition.row
    end
    placement.col, placement.row = moved.col, moved.row
    session.dirty = true
    return true
end

function editor.resize(session, colDelta, rowDelta, col, row)
    local placement, _, selectionError = findSelected(session)
    if not placement then
        return false, selectionError
    end
    local resized = copy(placement)
    resized.colSpan = resized.colSpan + colDelta
    resized.rowSpan = resized.rowSpan + rowDelta
    resized.col, resized.row = col or resized.col, row or resized.row
    local valid, placementError =
        session.grid.validatePlacement(resized, session.draft.grid.columns, session.draft.grid.rows)
    if not valid then
        return false, placementError
    end
    local module, moduleError = getPanelModule(session, placement.type)
    if not module then
        return false, moduleError
    end
    if not supportsSpan(module, resized.colSpan, resized.rowSpan) then
        return false, "panel does not support span " .. tostring(resized.colSpan) .. "x" .. tostring(resized.rowSpan)
    end
    local settings, knownConfig = settingsFor(module, placement.config or {})
    local compatible, settingError = validatePanelSettings(module, settings, knownConfig, resized)
    if not compatible then
        return false, settingError
    end
    local conflict = overlapsAny(session.grid, session.draft.panels, resized, session.selected)
    if conflict then
        return false, "overlaps panel " .. conflict.id
    end
    if
        resized.col == placement.col
        and resized.row == placement.row
        and resized.colSpan == placement.colSpan
        and resized.rowSpan == placement.rowSpan
    then
        return true
    end
    placement.col, placement.row = resized.col, resized.row
    placement.colSpan, placement.rowSpan = resized.colSpan, resized.rowSpan
    session.dirty = true
    return true
end

function editor.beginResize(session, left, top)
    local placement, index, selectionError = findSelected(session)
    if not placement then
        return nil, selectionError
    end
    local module, moduleError = getPanelModule(session, placement.type)
    if not module then
        return nil, moduleError
    end
    local settings, knownConfig = settingsFor(module, placement.config or {})
    local occupied = occupancy(session, index)
    local columns, rows = session.draft.grid.columns, session.draft.grid.rows
    return {
        placement = placement,
        module = module,
        settings = settings,
        config = knownConfig,
        occupied = occupied,
        columns = columns,
        width = left and placement.col + placement.colSpan or columns - placement.col,
        height = top and placement.row + placement.rowSpan or rows - placement.row,
        left = left,
        top = top,
        colSpan = 1,
        rowSpan = 1,
        positions = {},
    }
end

function editor.stepResize(job)
    if job.rowSpan > job.height then
        return true
    end
    local placement = job.placement
    local colSpan, rowSpan = job.colSpan, job.rowSpan
    local candidate = {
        col = job.left and placement.col + placement.colSpan - colSpan or placement.col,
        row = job.top and placement.row + placement.rowSpan - rowSpan or placement.row,
        colSpan = colSpan,
        rowSpan = rowSpan,
    }
    local clear = supportsSpan(job.module, colSpan, rowSpan)
    if clear then
        for row = candidate.row, candidate.row + rowSpan - 1 do
            for col = candidate.col, candidate.col + colSpan - 1 do
                if job.occupied[row * job.columns + col] then
                    clear = false
                    break
                end
            end
            if not clear then
                break
            end
        end
    end
    if clear and validatePanelSettings(job.module, job.settings, job.config, candidate) then
        job.positions[#job.positions + 1] = candidate
    end
    job.colSpan = colSpan + 1
    if job.colSpan > job.width then
        job.colSpan, job.rowSpan = 1, rowSpan + 1
    end
    return job.rowSpan > job.height
end

function editor.resizePositions(session, left, top)
    local job, message = editor.beginResize(session, left, top)
    if not job then
        return nil, message
    end
    while not editor.stepResize(job) do
    end
    return job.positions
end

function editor.setValue(session, key, value)
    local placement, _, selectionError = findSelected(session)
    if not placement then
        return false, selectionError
    end
    local module, moduleError = getPanelModule(session, placement.type)
    if not module then
        return false, moduleError
    end
    local setting
    for _, candidate in ipairs(module.settings or {}) do
        if candidate.key == key then
            setting = candidate
            break
        end
    end
    if not setting then
        return false, "unknown setting " .. tostring(key)
    end
    local valid, settingError = validateSetting(setting, value)
    if not valid then
        return false, settingError
    end
    placement.config = type(placement.config) == "table" and placement.config or {}
    placement.config[key] = copy(value)
    session.dirty = true
    return true
end

--- Path of a declared entry field, relative to its entry.
local function entryPath(field)
    return field.path or { field.key }
end

--- One control per declared field of every entry, whether or not it is set.
local function entryFields(setting, entries, result, rootKey, prefix)
    rootKey, prefix = rootKey or setting.key, prefix or {}
    for index = 1, #entries do
        for _, field in ipairs(setting.fields) do
            local relative = entryPath(field)
            local path = copy(prefix)
            path[#path + 1] = index
            for _, key in ipairs(relative) do
                path[#path + 1] = key
            end
            result[#result + 1] = {
                key = rootKey,
                path = path,
                label = (setting.label or setting.key) .. "[" .. index .. "]." .. table.concat(relative, "."),
                entryLabel = field.label,
                itemLabel = field.itemLabel,
                -- Shown when the entry omits the field; never the live value,
                -- which the drawer reads from the draft.
                value = field.default,
                type = field.fields and "table-list" or field.type,
                choices = field.choices,
                min = field.min,
                max = field.max,
                step = field.step,
                required = field.required,
                empty = field.empty,
                within = field.within,
                minItems = field.minItems,
                maxItems = field.maxItems,
            }
            if field.fields then
                local value = entries[index]
                for _, key in ipairs(relative) do
                    value = type(value) == "table" and value[key] or nil
                end
                result[#result].value = type(value) == "table" and #value or 0
                entryFields(field, value or {}, result, rootKey, path)
            end
        end
    end
end

--- Declared entry field addressed by a nested path, if the setting has any.
local function declaredEntryField(setting, path)
    for _, field in ipairs(setting.fields or {}) do
        local relative = entryPath(field)
        if #relative == #path - 1 then
            local matches = true
            for index, key in ipairs(relative) do
                if path[index + 1] ~= key then
                    matches = false
                    break
                end
            end
            if matches then
                return field
            end
        elseif field.fields and #path > #relative + 1 then
            local matches = true
            for index, key in ipairs(relative) do
                if path[index + 1] ~= key then
                    matches = false
                    break
                end
            end
            if matches then
                local nested = {}
                for index = #relative + 2, #path do
                    nested[#nested + 1] = path[index]
                end
                return declaredEntryField(field, nested)
            end
        end
    end
end

local function resolvePath(value, path)
    local parent = value
    for index = 1, #path - 1 do
        if type(parent) ~= "table" then
            return nil, nil
        end
        parent = parent[path[index]]
    end
    if type(parent) ~= "table" or #path == 0 then
        return nil, nil
    end
    return parent, path[#path]
end

function editor.setPath(session, key, path, value)
    local placement, _, selectionError = findSelected(session)
    if not placement then
        return false, selectionError
    end
    if type(path) ~= "table" or #path == 0 then
        return false, "nested setting path is required"
    end
    local module, moduleError = getPanelModule(session, placement.type)
    if not module then
        return false, moduleError
    end
    local declared
    for _, setting in ipairs(module.settings or {}) do
        if setting.key == key and setting.type == "table" then
            declared = setting
            break
        end
    end
    if not declared then
        return false, "setting is not a structured table"
    end
    local field = declaredEntryField(declared, path)
    if field then
        local valid, fieldError = validateSetting({
            key = field.label or field.key,
            type = field.type,
            choices = field.choices,
            min = field.min,
            max = field.max,
            step = field.step,
            required = field.required,
        }, value)
        if not valid then
            return false, fieldError
        end
    elseif value == nil then
        return false, "nested setting value is required"
    end
    local target, targetKey = resolvePath(placement.config and placement.config[key], path)
    if not target or targetKey == nil then
        return false, "nested setting path does not exist"
    end
    local current = target[targetKey]
    if value ~= nil and current ~= nil and type(current) ~= type(value) then
        return false, "nested setting value has the wrong type"
    end
    target[targetKey] = copy(value)
    session.dirty = true
    return true
end

local function tableSetting(session, key, path)
    local placement, _, selectionError = findSelected(session)
    if not placement then
        return nil, nil, selectionError
    end
    local module, moduleError = getPanelModule(session, placement.type)
    if not module then
        return nil, nil, moduleError
    end
    for _, setting in ipairs(module.settings or {}) do
        if setting.key == key and setting.type == "table" then
            local value = placement.config and placement.config[key]
            if type(value) ~= "table" then
                return nil, nil, key .. " is not a table"
            end
            if path then
                setting = declaredEntryField(setting, path)
                local target, leaf = resolvePath(value, path)
                value = target and target[leaf]
            end
            if not setting or setting.type ~= "table" or type(value) ~= "table" then
                return nil, nil, "nested list does not exist"
            end
            return setting, value
        end
    end
    return nil, nil, "unknown table setting " .. tostring(key)
end

function editor.appendItem(session, key, path)
    local setting, value, err = tableSetting(session, key, path)
    if not setting or type(value) ~= "table" then
        return false, err
    end
    if #value >= (setting.maxItems or 3) then
        return false, key .. " already has the maximum number of entries"
    end
    -- An empty list has nothing to copy, so it starts from a blank entry
    -- whose required fields the drawer then asks for.
    local item = setting.itemDefault or value[#value] or {}
    item = copy(item)
    for _, field in ipairs(setting.fields or {}) do
        if field.type == "table" and item[field.key] == nil and field.default ~= nil then
            item[field.key] = copy(field.default)
        end
    end
    value[#value + 1] = item
    session.dirty = true
    return true
end

function editor.removeItem(session, key, index, path)
    local setting, value, err = tableSetting(session, key, path)
    if not setting or type(value) ~= "table" then
        return false, err
    end
    if type(index) ~= "number" or index % 1 ~= 0 or index < 1 or index > #value then
        return false, "table entry does not exist"
    end
    if #value <= (setting.minItems or 0) then
        return false, key .. " must keep at least " .. tostring(setting.minItems or 0) .. " entries"
    end
    table.remove(value, index)
    session.dirty = true
    return true
end

--- Swap a list entry with the one above (`delta` -1) or below (`delta` 1).
function editor.moveItem(session, key, index, delta, path)
    local setting, value, err = tableSetting(session, key, path)
    if not setting or type(value) ~= "table" then
        return false, err
    end
    local target = type(index) == "number" and index + delta or nil
    if not target or value[index] == nil or value[target] == nil then
        return false, "table entry cannot move there"
    end
    value[index], value[target] = value[target], value[index]
    session.dirty = true
    return true
end

local function flattenFields(value, path, label, result)
    local valueType = type(value)
    if valueType ~= "table" then
        local relativePath = {}
        for index = 2, #path do
            relativePath[#relativePath + 1] = path[index]
        end
        result[#result + 1] = {
            key = path[1],
            path = relativePath,
            label = label,
            value = value,
            type = valueType,
        }
        return
    end
    local keys = {}
    for key in pairs(value) do
        keys[#keys + 1] = key
    end
    table.sort(keys, function(first, second)
        if type(first) ~= type(second) then
            return type(first) < type(second)
        end
        return first < second
    end)
    for _, key in ipairs(keys) do
        path[#path + 1] = key
        local suffix = type(key) == "number" and ("[" .. tostring(key) .. "]") or ("." .. tostring(key))
        flattenFields(value[key], path, label .. suffix, result)
        path[#path] = nil
    end
end

function editor.orderFields(fields, entry)
    for index, field in ipairs(fields) do
        local key = entry and field.path and field.path[#field.path] or field.key
        if key == "label" then
            table.insert(fields, 1, table.remove(fields, index))
            break
        end
    end
    return fields
end

function editor.formFields(session)
    local settings, config, module = editor.settings(session)
    if not settings or type(config) ~= "table" or not module then
        return nil, config
    end
    local fields = {}
    for _, setting in ipairs(settings) do
        if type(setting) == "table" and type(setting.key) == "string" then
            local value = config[setting.key]
            if setting.section then
                fields[#fields + 1] = { label = setting.section, type = "section" }
            end
            if setting.drawerField then
                -- These values remain flat in YAML, but are edited in the
                -- source-specific subdrawer declared by the panel.
            elseif setting.type == "table" and type(value) == "table" then
                fields[#fields + 1] = {
                    key = setting.key,
                    label = (setting.label or setting.key) .. " entries",
                    value = #value,
                    type = "table-list",
                    itemLabel = setting.itemLabel,
                    minItems = setting.minItems,
                    maxItems = setting.maxItems,
                    visibleWhen = setting.visibleWhen,
                }
                if type(setting.fields) == "table" then
                    entryFields(setting, value, fields)
                else
                    flattenFields(value, { setting.key }, setting.label or setting.key, fields)
                end
            else
                fields[#fields + 1] = {
                    key = setting.key,
                    label = setting.label or setting.key,
                    value = value,
                    default = setting.default,
                    type = setting.type or type(value),
                    choices = setting.choices,
                    choiceLabels = setting.choiceLabels,
                    step = setting.step,
                    min = setting.min,
                    max = setting.max,
                    empty = setting.empty,
                    tableSetting = setting.type == "table",
                    minItems = setting.minItems,
                    maxItems = setting.maxItems,
                    visibleWhen = setting.visibleWhen,
                }
            end
            if setting.key == "sourceType" then
                for _, group in ipairs(module.drawerGroups or {}) do
                    fields[#fields + 1] = {
                        key = group.key,
                        label = group.label,
                        type = "drawer",
                        action = "group",
                        drawerGroup = group.key,
                        text = editor.drawerSummary(session, group.key),
                        visibleWhen = { key = "sourceType", value = group.sourceType },
                    }
                end
            end
        end
    end
    return editor.orderFields(fields), config, module
end

--- Build flat-setting controls for one metadata-defined source drawer.
function editor.drawerFields(session, groupKey)
    local settings, config, module = editor.settings(session)
    if not settings or type(config) ~= "table" or not module then
        return nil, config
    end
    local group
    for _, candidate in ipairs(module.drawerGroups or {}) do
        if candidate.key == groupKey then
            group = candidate
            break
        end
    end
    if not group then
        return nil, "unknown settings drawer " .. tostring(groupKey)
    end
    local byKey = {}
    for _, setting in ipairs(settings) do
        byKey[setting.key] = setting
    end
    local fields = {}
    for _, key in ipairs(group.fields or {}) do
        local setting = byKey[key]
        if setting then
            fields[#fields + 1] = {
                key = key,
                label = setting.label or key,
                value = config[key],
                default = setting.default,
                type = setting.type or type(config[key]),
                choices = setting.choices,
                choiceLabels = setting.choiceLabels,
                step = setting.step,
                min = setting.min,
                max = setting.max,
                visibleWhen = setting.visibleWhen,
            }
        end
    end
    return fields, config, group
end

--- Short live summary shown on the source-specific drawer row.
function editor.drawerSummary(session, groupKey)
    local settings, config, module = editor.settings(session)
    if not settings or type(config) ~= "table" or not module then
        return "--"
    end
    for _, group in ipairs(module.drawerGroups or {}) do
        if group.key == groupKey then
            local source = tostring(config.source or "--")
            if group.sourceType == "pack" then
                local count = config.cells == 0 and "Auto" or (tostring(config.cells) .. "S")
                return source .. "  " .. count
            end
            return source
        end
    end
    return "--"
end

function editor.settings(session)
    local placement, _, selectionError = findSelected(session)
    if not placement then
        return nil, selectionError
    end
    local module, moduleError = getPanelModule(session, placement.type)
    if not module then
        return nil, moduleError
    end
    local config = copy(placement.config or {})
    for _, setting in ipairs(module.settings or {}) do
        if config[setting.key] == nil then
            config[setting.key] = copy(setting.default)
        end
    end
    local fields = {}
    for _, setting in ipairs(module.settings or {}) do
        fields[#fields + 1] = setting
    end
    return fields, config, module
end

function editor.cancel(session)
    session.draft = copy(session.original)
    session.debriefDerived = session.originalDebriefDerived
    session.selected = #session.draft.panels > 0 and 1 or 0
    session.dirty = false
    session.errors = {}
    return true
end

--- Apply one debrief_config draft operation, such as "moveTile", to the
--- draft's debrief. Only adding a tile or a fill creates the section: an
--- absent debrief and an empty one are different things. Any edit makes a
--- derived debrief the layout's own, so Save writes it.
---@return any result The operation's result; false when it failed.
---@return string? error
function editor.editDebrief(session, operation, ...)
    local module, loadError = session.layout.debrief()
    if not module then
        return false, loadError
    end
    local section = session.draft.debrief
    if not section and operation ~= "addTile" and operation ~= "fill" then
        return false, "the layout has no debrief"
    end
    section = section or { tiles = {} }
    local result, message = module[operation](section, ...)
    if result then
        session.draft.debrief = section
        session.dirty = true
        session.debriefDerived = false
    end
    return result, message
end

--- Mark the draft's debrief as derived from its panels rather than saved in
--- the layout. Save leaves a derived debrief out of the file.
---@param session table
---@param derived boolean
function editor.setDebriefDerived(session, derived)
    session.debriefDerived = derived == true
    session.originalDebriefDerived = session.debriefDerived
end

--- Replace a derived debrief with one rebuilt from the draft's panels,
--- which may have changed since it was derived. Not an edit, so the draft
--- stays clean.
---@param session table
---@param section table From debrief_config's `stepDerive`.
---@return boolean rebuilt
function editor.deriveDebrief(session, section)
    if not session.debriefDerived then
        return false
    end
    session.draft.debrief = section
    return true
end

--- Validate the entire working copy without dropping bad panels or keys.
function editor.validate(session)
    local document = copy(session.draft)
    local normalized, errors = session.layout.validateCurrentHeader(document)
    if not normalized then
        session.errors = errors
        return false, copy(errors)
    end
    for _, message in ipairs(session.layout.validateDebrief(document)) do
        errors[#errors + 1] = message
    end
    if type(document.panels) ~= "table" then
        session.errors = { "panels must be a sequence" }
        return false, copy(session.errors)
    end

    local identifiers, accepted = {}, {}
    for index, placement in ipairs(document.panels) do
        local valid, panelError =
            session.layout.validatePanel(placement, index, session.grid, accepted, identifiers, document.grid)
        if not valid then
            errors[#errors + 1] = panelError
        else
            identifiers[placement.id] = true
            accepted[#accepted + 1] = placement
            local module, moduleError = getPanelModule(session, placement.type)
            if not module then
                errors[#errors + 1] = "panel " .. placement.id .. ": " .. moduleError
            else
                if not supportsSpan(module, placement.colSpan, placement.rowSpan) then
                    errors[#errors + 1] = "panel "
                        .. placement.id
                        .. ": unsupported span "
                        .. tostring(placement.colSpan)
                        .. "x"
                        .. tostring(placement.rowSpan)
                end

                local settings, knownConfig, settingErrors = settingsFor(module, placement.config or {})
                for _, settingError in ipairs(settingErrors) do
                    errors[#errors + 1] = "panel " .. placement.id .. ": " .. settingError
                end
                if type(module.validateSettings) == "function" then
                    local ok, reported = pcall(
                        module.validateSettings,
                        settings,
                        { colSpan = placement.colSpan, rowSpan = placement.rowSpan },
                        knownConfig
                    )
                    if not ok then
                        errors[#errors + 1] = "panel "
                            .. placement.id
                            .. ": validateSettings raised: "
                            .. tostring(reported)
                    elseif type(reported) == "table" then
                        for _, message in ipairs(reported) do
                            errors[#errors + 1] = "panel " .. placement.id .. ": " .. tostring(message)
                        end
                    end
                end
            end
        end
    end

    session.errors = errors
    if #errors > 0 then
        return false, copy(errors)
    end
    return true, document
end

function editor.apply(session)
    local valid, result = editor.validate(session)
    if not valid then
        return false, result
    end
    session.original = copy(result)
    session.draft = copy(result)
    session.dirty = false
    session.errors = {}
    return true, copy(result)
end

return editor
