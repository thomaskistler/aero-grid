-- SPDX-License-Identifier: GPL-2.0-only

local root = (... and ... ~= "" and ...) or "."
local moduleLoader = assert(loadfile(root .. "/tests/support/module_loader.lua"))(root)
local editor = assert(loadfile(root .. "/src/WIDGETS/AeroGrid/lib/editor.lua"))()
local grid = assert(loadfile(root .. "/src/WIDGETS/AeroGrid/lib/grid.lua"))()
local layout = assert(loadfile(root .. "/src/WIDGETS/AeroGrid/lib/layout.lua"))(function()
    return assert(loadfile(root .. "/src/WIDGETS/AeroGrid/lib/debrief_config.lua"))()
end)
local panelHost = assert(loadfile(root .. "/src/WIDGETS/AeroGrid/lib/panel_host.lua"))()
panelHost.SLOTS = assert(loadfile(root .. "/src/WIDGETS/AeroGrid/lib/scheduler.lua"))().SLOTS

local modules = {
    sample = {
        id = "sample",
        supportedSpans = { "1x1", "2x1", "1x2" },
        settings = {
            { key = "label", type = "string", default = "SAMPLE" },
            { key = "enabled", type = "boolean", default = true },
            { key = "scale", type = "number", min = 0, max = 10, default = 1 },
            { key = "mode", type = "string", choices = { "bar", "none" }, default = "bar" },
        },
        validateSettings = function(settings)
            if settings.label == "" then
                return { "label must not be empty" }
            end
            return {}
        end,
        create = function()
            return {}
        end,
    },
}
modules["rx-battery"] = assert(loadfile(root .. "/src/WIDGETS/AeroGrid/panels/rx-battery.lua"))()

local function loadPanel(typeName)
    return modules[typeName], modules[typeName] and nil or "missing module"
end

local function document()
    return {
        version = layout.VERSION,
        grid = { columns = 4, rows = 4 },
        panels = {
            {
                id = "first",
                type = "sample",
                col = 0,
                row = 0,
                colSpan = 1,
                rowSpan = 1,
                config = { label = "First", futureOption = "preserved" },
            },
            {
                id = "second",
                type = "sample",
                col = 1,
                row = 0,
                colSpan = 1,
                rowSpan = 1,
                config = { label = "Second" },
            },
        },
    }
end

local function newSession(input)
    return assert(editor.new(input or document(), grid, layout, panelHost, loadPanel))
end

local function testCatalogAlphabeticalOrder()
    local previous = ""
    local rxIndex
    for index, entry in ipairs(editor.CATALOG) do
        local label = string.lower(entry.label)
        assert(previous < label, "panel types must be ordered alphabetically by label")
        previous = label
        if entry.type == "rx-battery" then
            rxIndex = index
        end
    end
    assert(rxIndex and editor.CATALOG[rxIndex - 1].type == "navigation")
    assert(editor.CATALOG[rxIndex + 1].type == "state")
end

local function testWorkingCopyCancelAndApply()
    local session = newSession()
    local moved = editor.move(session, -1, 0)
    assert(not moved)
    assert(not session.dirty, "rejected movement must not alter the draft")

    editor.select(session, 2)
    assert(editor.setValue(session, "scale", 3))
    assert(editor.setValue(session, "enabled", false))
    assert(editor.setValue(session, "mode", "none"))
    assert(editor.setValue(session, "label", "Changed"))
    local applied, result = editor.apply(session)
    assert(applied, table.concat(result or {}, "; "))
    assert(not session.dirty)
    assert(result.panels[2].config.scale == 3)
    assert(result.panels[2].config.enabled == false)
    assert(result.panels[1].config.futureOption == "preserved")

    assert(editor.setValue(session, "label", "temporary"))
    assert(editor.cancel(session))
    assert(session.draft.panels[2].config.label == "Changed")
    assert(not session.dirty)
end

local function testPlacementRulesAndResizeAnchor()
    local session = newSession()
    assert(editor.move(session, 0, 1))
    assert(session.draft.panels[1].col == 0 and session.draft.panels[1].row == 1)
    assert(editor.resize(session, 1, 0))
    assert(session.draft.panels[1].col == 0 and session.draft.panels[1].row == 1)
    assert(session.draft.panels[1].colSpan == 2)

    editor.select(session, 2)
    local neighbour = editor.clone(session.draft.panels[2])
    neighbour.id, neighbour.col = "third", 0
    session.draft.panels[3] = neighbour
    local moved, conflict = editor.move(session, 0, 1)
    assert(not moved and string.find(conflict, "overlaps", 1, true))
    local resized, spanError = editor.resize(session, 2, 0)
    assert(not resized and string.find(spanError, "does not support", 1, true))
end

local function testAddRemoveAndStrictSettings()
    local session = newSession()
    local added, addError = editor.add(session, "sample")
    assert(added, addError)
    assert(session.draft.panels[3].id == "sample-1")
    assert(session.draft.panels[3].config.label == "SAMPLE")
    assert(not editor.setValue(session, "scale", 11))
    assert(not editor.setValue(session, "mode", "circle"))
    assert(not editor.setValue(session, "unlisted", "x"))
    assert(editor.remove(session))
    assert(#session.draft.panels == 2)

    editor.select(session, 1)
    assert(editor.setValue(session, "label", ""))
    local valid, errors = editor.validate(session)
    assert(not valid and string.find(table.concat(errors, "\n"), "label must not be empty", 1, true))
end

local function testDebriefDraft()
    local session = newSession()
    assert(not editor.editDebrief(session, "removeTile", 1), "a layout without a debrief has no tiles")
    assert(session.draft.debrief == nil and not session.dirty)
    assert(editor.editDebrief(session, "addTile") == 1 and session.dirty)
    local valid, errors = editor.validate(session)
    assert(not valid and string.find(table.concat(errors, "\n"), "series 1: source is required", 1, true))
    assert(editor.editDebrief(session, "setSeriesValue", 1, 1, "source", "VCel"))
    local applied, saved = editor.apply(session)
    assert(applied, table.concat(saved or {}, "; "))
    assert(saved.debrief.tiles[1].title == "Tile 1")

    assert(editor.editDebrief(session, "removeTile", 1))
    assert(editor.cancel(session))
    assert(#session.draft.debrief.tiles == 1, "cancel restores the debrief")

    session.draft.debrief.tiles[1].futureTile = "preserved"
    session.draft.debrief.tiles[1].series[1].futureSeries = "preserved"
    local normalized
    valid, normalized = editor.validate(session)
    assert(valid, table.concat(normalized, "\n"))
    assert(normalized.debrief.tiles[1].futureTile == "preserved")
    assert(normalized.debrief.tiles[1].series[1].futureSeries == "preserved")

    session.draft.debrief.tiles[1].series[1].statistic = "last"
    valid, errors = editor.validate(session)
    assert(not valid and string.find(table.concat(errors, "\n"), "debrief tile 1", 1, true))
    session.draft.debrief = "invalid"
    valid, errors = editor.validate(session)
    assert(not valid and string.find(table.concat(errors, "\n"), "debrief must be a mapping", 1, true))
end

local function testDerivedDebrief()
    local session = newSession()
    assert(not editor.deriveDebrief(session, { tiles = {} }), "a layout's own debrief is never derived")
    assert(session.draft.debrief == nil)

    editor.setDebriefDerived(session, true)
    assert(editor.deriveDebrief(session, { tiles = {} }) and type(session.draft.debrief) == "table")
    assert(session.debriefDerived and not session.dirty, "deriving is not an edit")

    assert(editor.editDebrief(session, "addTile"))
    assert(session.debriefDerived == false and session.dirty, "an edit makes the debrief the layout's own")
    assert(editor.cancel(session))
    assert(session.debriefDerived and session.draft.debrief == nil, "cancel restores the derived state")

    -- Fill creates the section, even when the panels map to no tiles.
    local filled = newSession()
    filled.draft.panels = {}
    assert(editor.editDebrief(filled, "fill", filled.draft.panels) == 0)
    assert(filled.draft.debrief and #filled.draft.debrief.tiles == 0 and filled.dirty)
end

local function testAddChannelOutput()
    modules.output = assert(loadfile(root .. "/src/WIDGETS/AeroGrid/panels/output.lua"))(
        assert(loadfile(root .. "/src/WIDGETS/AeroGrid/lib/scheduler.lua"))().new().budget
    )
    local session = newSession({ version = layout.VERSION, grid = { columns = 4, rows = 4 }, panels = {} })
    local added, addError = editor.add(session, "output")
    assert(added, addError)
    local panel = session.draft.panels[1]
    assert(panel.col == 0 and panel.row == 0 and panel.colSpan == 1 and panel.rowSpan == 1)
    assert(panel.config.label == "CHANNEL OUTPUT" and panel.config.firstChannel == 1)
    assert(panel.config.channelCount == nil and panel.config.showNames and panel.config.showTrim)
    assert(editor.resize(session, 1, 1), "an unrestricted panel must remain resizable")
    local applied, saved = editor.apply(session)
    assert(applied, table.concat(saved or {}, "; "))
    local reopened = newSession(saved)
    assert(reopened.draft.panels[1].type == "output")
    assert(reopened.draft.panels[1].colSpan == 2 and reopened.draft.panels[1].rowSpan == 2)

    local input = { version = layout.VERSION, grid = { columns = 4, rows = 4 }, panels = {} }
    for row = 0, 3 do
        for col = 0, 3 do
            if row ~= 3 or col ~= 3 then
                input.panels[#input.panels + 1] = {
                    id = "sample-" .. tostring(#input.panels + 1),
                    type = "sample",
                    col = col,
                    row = row,
                    colSpan = 1,
                    rowSpan = 1,
                    config = {},
                }
            end
        end
    end
    session = newSession(input)
    added, addError = editor.add(session, "output")
    assert(added, addError)
    panel = session.draft.panels[16]
    assert(panel.col == 3 and panel.row == 3 and panel.colSpan == 1 and panel.rowSpan == 1)
    assert(#input.panels == 15, "adding must only change the working copy")
    applied, saved = editor.apply(session)
    assert(applied, table.concat(saved or {}, "; "))
    added, addError = editor.add(session, "output")
    assert(not added and addError == "no free grid cells support this panel")
    assert(#session.draft.panels == 16 and not session.dirty, "a full grid must reject addition atomically")
end

local function testAddSpanDeclarations()
    for _, case in ipairs({
        { spans = { "2x2" }, size = 2 },
        { spans = { "2x2", "any" }, size = 1 },
        { spans = { "any", "2x2" }, size = 1 },
        { size = 1 },
        { spans = {} },
    }) do
        local module = editor.clone(modules.sample)
        module.supportedSpans = case.spans
        local session = assert(
            editor.new(
                { version = layout.VERSION, grid = { columns = 4, rows = 4 }, panels = {} },
                grid,
                layout,
                panelHost,
                function()
                    return module
                end
            )
        )
        local added, addError = editor.add(session, "sample")
        if case.size then
            assert(added, addError)
            local panel = session.draft.panels[1]
            assert(panel.colSpan == case.size and panel.rowSpan == case.size)
        else
            assert(not added and addError == "no free grid cells support this panel")
            assert(#session.draft.panels == 0 and not session.dirty)
        end
    end
end

local function testCatalogPanelSizes()
    for _, entry in ipairs(editor.CATALOG) do
        local module = moduleLoader("panels/" .. entry.type .. ".lua")
        modules[entry.type] = module
        local isChart = entry.type == "chart"
        local restricted = isChart or entry.type == "host-diagnostics" or entry.type == "service-probe"
        if not restricted then
            assert(#module.supportedSpans == 1 and module.supportedSpans[1] == "any", entry.type)
        end
        for rows = 1, 4 do
            for columns = 1, 4 do
                local session = newSession({ version = layout.VERSION, grid = { columns = 4, rows = 4 }, panels = {} })
                local added, addError = editor.add(session, entry.type)
                assert(added, entry.type .. ": " .. tostring(addError))
                local panel = session.draft.panels[1]
                local minimumColumns, minimumRows = restricted and 2 or 1, restricted and not isChart and 2 or 1
                assert(panel.colSpan == minimumColumns and panel.rowSpan == minimumRows, entry.type)
                local allowed = isChart and columns >= 2 and rows <= columns
                    or not isChart and (not restricted or (columns >= 2 and rows >= 2))
                local span = tostring(columns) .. "x" .. tostring(rows)
                local offered = false
                for _, size in ipairs(editor.sizes(session)) do
                    offered = offered or size == span
                end
                assert(offered == allowed, entry.type .. ": size picker " .. span)
                local resized, resizeError = editor.resize(session, columns - minimumColumns, rows - minimumRows)
                assert(resized == allowed, entry.type .. ": " .. tostring(resizeError))
                if allowed then
                    assert(panel.colSpan == columns and panel.rowSpan == rows)
                    assert(editor.move(session, 4 - columns, 4 - rows), entry.type .. ": move to grid edge")
                    local applied, saved = editor.apply(session)
                    assert(applied, table.concat(saved or {}, "; "))
                    local reopened = newSession(saved)
                    assert(reopened.draft.panels[1].colSpan == columns)
                    assert(reopened.draft.panels[1].rowSpan == rows)
                end
            end
        end
    end
    local showcase = assert(loadfile(root .. "/tests/fixtures/panels/theme-showcase.lua"))()
    for rows = 1, 4 do
        for columns = 1, 4 do
            assert(panelHost.supportsSpan(showcase, columns, rows) == (columns == 4 and rows == 4))
        end
    end
end

local function testRxBatteryFormAndSourceDrawers()
    local input = { version = layout.VERSION, grid = { columns = 4, rows = 4 }, panels = {} }
    local session = newSession(input)
    local added, addError = editor.add(session, "rx-battery")
    assert(added, addError)
    local config = session.draft.panels[1].config
    assert(config.cells == 0 and config.source == "RxBat" and config.sourceType == nil)
    assert(config.reading == "cell")
    assert(
        config.cellFull == 4.2 and config.cellWarning == 3.6 and config.cellCritical == 3.4 and config.cellEmpty == 3.2
    )
    -- Supporting details are preferences shed by size, never a size error, so
    -- a new panel states them like any other default.
    assert(config.showPack == true and config.showCount == true and config.showDelta == false)

    local fields = assert(editor.formFields(session))
    assert(fields[1].key == "label", "Label is not the first editor control")
    local flatOrder = {}
    for _, field in ipairs(fields) do
        if field.key then
            flatOrder[#flatOrder + 1] = field.key
        end
    end
    for index, key in ipairs({
        "label",
        "source",
        "cells",
        "reading",
        "cellFull",
        "cellWarning",
        "cellCritical",
        "cellEmpty",
        "visual",
        "showPack",
        "showCount",
        "showDelta",
        "accent",
    }) do
        assert(flatOrder[index] == key, "flat RX drawer order: " .. key)
    end
    local indices = {}
    for index, field in ipairs(fields) do
        if field.key then
            indices[field.key] = index
        end
    end
    assert(
        indices.cellFull < indices.cellWarning
            and indices.cellWarning < indices.cellCritical
            and indices.cellCritical < indices.cellEmpty
    )
    assert(fields[indices.cellFull].label == "Full (V/cell)")
    assert(fields[indices.cellWarning].label == "Warning (V/cell)")
    assert(fields[indices.cellCritical].label == "Critical (V/cell)")
    assert(fields[indices.cellEmpty].label == "Empty (V/cell)")
    assert(fields[indices.showPack].label == "Show alt reading")
    assert(fields[indices.cells].label == "Cell count (0 = auto)")
    assert(fields[indices.showDelta].label == "Show cell delta" and fields[indices.showDelta].value == false)
    assert(fields[indices.showPack].visibleWhen.value == "battery" and fields[indices.showPack].visibleWhen.invert)
    assert(fields[indices.showCount].visibleWhen.value == "battery" and fields[indices.showCount].visibleWhen.invert)
    local visual = fields[indices.visual]
    assert(visual.choices[3] == "none" and visual.choiceLabels[3] == "details")
    assert(fields[indices.cellFull].visibleWhen.invert and fields[indices.cellEmpty].visibleWhen.invert)
    for _, field in ipairs(fields) do
        assert(field.type ~= "drawer" and field.key ~= "sourceType", "RX source subdrawers must be absent")
    end
    assert(editor.setValue(session, "cells", 6))
    assert(editor.setValue(session, "showDelta", true))
    assert(session.draft.panels[1].config.cells == 6)
    local valid, validationErrors = editor.validate(session)
    assert(valid, table.concat(validationErrors or {}, "; "))
end

local function testSinglePrecisionVoltageSteps()
    local session = newSession({ version = layout.VERSION, grid = { columns = 4, rows = 4 }, panels = {} })
    assert(editor.add(session, "rx-battery"))
    local settings = modules["rx-battery"].settings
    local critical
    for _, setting in ipairs(settings) do
        if setting.key == "cellCritical" then
            critical = setting
            break
        end
    end
    local step = critical.step
    critical.step = 0.009999999776482582
    local accepted, message = editor.setValue(session, "cellCritical", 3.4000000953674316)
    critical.step = step
    assert(accepted, message)
    assert(editor.setValue(session, "cellFull", 4.199999809265137))
    assert(editor.setValue(session, "cellWarning", 3.5999999046325684))
    assert(editor.setValue(session, "cellEmpty", 3.200000047683716))
    local valid, errors = editor.validate(session)
    assert(valid, table.concat(errors or {}, "; "))
    assert(not editor.setValue(session, "cellCritical", 3.405), "half-step values must still be rejected")
    assert(not editor.setValue(session, "cellCritical", 3.4001), "real off-step values must still be rejected")
    assert(not editor.setValue(session, "cells", 1.001), "integer steps must still be enforced")
end

local function testDeclaredEntryFieldsAreAlwaysOffered()
    modules.listed = {
        id = "listed",
        supportedSpans = { "1x1" },
        settings = {
            {
                key = "items",
                type = "table",
                minItems = 1,
                maxItems = 3,
                fields = {
                    { key = "source", label = "Source", type = "string", required = true },
                    { key = "limit", label = "Limit", type = "number", min = 0, max = 5 },
                    { path = { "positions", "middle" }, label = "Middle", type = "string" },
                },
                default = { { source = "A", positions = {} } },
            },
        },
        create = function()
            return {}
        end,
    }
    local input = document()
    input.panels[1].type = "listed"
    input.panels[1].config = { items = { { source = "A", positions = {} }, { source = "B", positions = {} } } }
    local session = newSession(input)
    local fields = assert(editor.formFields(session))
    local offered = {}
    for _, field in ipairs(fields) do
        if field.path then
            offered[#offered + 1] = field.path[1] .. ":" .. field.entryLabel
        end
    end
    assert(
        table.concat(offered, ",") == "1:Source,1:Limit,1:Middle,2:Source,2:Limit,2:Middle",
        "unset declared entry fields must still be offered: " .. table.concat(offered, ",")
    )
    assert(editor.setPath(session, "items", { 2, "limit" }, 4))
    assert(session.draft.panels[1].config.items[2].limit == 4)
    assert(not editor.setPath(session, "items", { 2, "limit" }, 6), "declared ranges are enforced")
    assert(not editor.setPath(session, "items", { 2, "source" }, nil), "required entry fields cannot be removed")
    assert(editor.setPath(session, "items", { 2, "limit" }, nil), "optional entry fields can be removed")
    assert(session.draft.panels[1].config.items[2].limit == nil)
    assert(editor.setPath(session, "items", { 1, "positions", "middle" }, "MID"))
    assert(session.draft.panels[1].config.items[1].positions.middle == "MID")
    modules.listed = nil
end

local function testResizePreservesSpanDependentSettings()
    local flightMode = assert(loadfile(root .. "/src/WIDGETS/AeroGrid/panels/flight-mode.lua"))()
    local input = document()
    input.panels = { input.panels[1] }
    local panel = input.panels[1]
    panel.type, panel.rowSpan, panel.config = "flight-mode", 2, { showIndex = true }
    local session = assert(editor.new(input, grid, layout, panelHost, function()
        return flightMode
    end))
    local compactSize, compactPosition = false, false
    for _, size in ipairs(editor.sizes(session)) do
        compactSize = compactSize or string.match(size, "x1$") ~= nil
    end
    for _, position in ipairs(editor.resizePositions(session, false, false)) do
        compactPosition = compactPosition or position.rowSpan == 1
    end
    assert(compactSize, "picker must include spans that shed optional detail")
    assert(compactPosition, "corner candidates must include compact spans")
    assert(editor.resize(session, 0, -1), "optional detail must not prevent a single-row resize")
    assert(session.draft.panels[1].rowSpan == 1 and session.dirty)
    assert(session.draft.panels[1].config.showIndex == true, "resize must preserve optional detail")
    assert(editor.resize(session, 0, 1), "enlargement must restore room for detail")
    assert(session.draft.panels[1].rowSpan == 2)
    assert(session.draft.panels[1].config.showIndex == true)

    flightMode.validateSettings = function()
        error("broken validator")
    end
    local resized, message = editor.resize(session, 1, 0)
    assert(not resized and string.find(message, "validateSettings raised", 1, true))
end

local function testCompatibleSwaps()
    local original = document()
    local session = newSession(original)
    assert(editor.move(session, 0, 0))
    assert(not session.dirty, "no-op movement does not dirty the draft")
    assert(#editor.movePositions(session) == 16, "equal-sized occupied cell is a move candidate")
    assert(editor.move(session, 1, 0))
    assert(session.draft.panels[1].col == 1 and session.draft.panels[2].col == 0)
    assert(session.draft.panels[1].config.label == "First")
    assert(session.draft.panels[2].config.label == "Second")
    assert(original.panels[1].col == 0 and original.panels[2].col == 1, "swap remains isolated")
    assert(editor.move(session, -1, 0), "swapping back restores origins")

    original.panels[1].colSpan = 2
    original.panels[2].col = 2
    session = newSession(original)
    assert(editor.move(session, 2, 0), "different spans can swap when both fit")
    assert(session.draft.panels[1].col == 1 and session.draft.panels[1].colSpan == 2)
    assert(session.draft.panels[2].col == 0 and session.draft.panels[2].colSpan == 1)
    session = newSession(original)
    editor.select(session, 2)
    assert(editor.move(session, -1, 0), "smaller panel can move into its adjacent wider neighbour")
    assert(session.draft.panels[1].col == 1 and session.draft.panels[2].col == 0)

    original.panels[1].col, original.panels[1].colSpan = 3, 1
    original.panels[2].col, original.panels[2].colSpan = 0, 2
    session = newSession(original)
    assert(not editor.move(session, -3, 0), "displaced panel must fit inside the grid")
    assert(not session.dirty)
    original.panels[1].col, original.panels[1].colSpan = 0, 2
    original.panels[2].col, original.panels[2].colSpan = 2, 1
    original.panels[3] = editor.clone(original.panels[2])
    original.panels[3].id, original.panels[3].col = "third", 3
    session = newSession(original)
    assert(not editor.move(session, 2, 0), "multiple occupied panels cannot be displaced")
    assert(not session.dirty)
    original.panels[1].colSpan = 1
    original.panels[2].col, original.panels[2].row, original.panels[2].colSpan = 0, 2, 2
    original.panels[3].col, original.panels[3].row = 1, 0
    session = newSession(original)
    assert(not editor.move(session, 0, 2), "displaced panel must not overlap a later-listed neighbour")
    assert(not session.dirty)
end

local function testDirectionalReordering()
    for _, vertical in ipairs({ true, false }) do
        for firstSpan = 1, 3 do
            for secondSpan = 1, 4 - firstSpan do
                local input = document()
                local first, second = input.panels[1], input.panels[2]
                first.colSpan = vertical and 2 or firstSpan
                first.rowSpan = vertical and firstSpan or 1
                second.col = vertical and 0 or firstSpan
                second.row = vertical and firstSpan or 0
                second.colSpan = vertical and 2 or secondSpan
                second.rowSpan = vertical and secondSpan or 1
                local neighbour = editor.clone(first)
                neighbour.id, neighbour.col, neighbour.row = "unrelated", vertical and 2 or 0, vertical and 0 or 1
                input.panels[3] = neighbour
                local session = newSession(input)
                local candidates = editor.movePositions(session)
                local offered = false
                for _, position in ipairs(candidates) do
                    if
                        position.col == (vertical and 0 or secondSpan)
                        and position.row == (vertical and secondSpan or 0)
                    then
                        offered = true
                    end
                end
                assert(offered, "unequal-size directional reorder must be a drag candidate")
                assert(editor.move(session, vertical and 0 or secondSpan, vertical and secondSpan or 0))
                local a, b = session.draft.panels[1], session.draft.panels[2]
                assert(a.col == (vertical and 0 or secondSpan) and a.row == (vertical and secondSpan or 0))
                assert(b.col == 0 and b.row == 0)
                assert(not grid.overlaps(a, b))
                assert(a.colSpan == first.colSpan and a.rowSpan == first.rowSpan)
                assert(b.colSpan == second.colSpan and b.rowSpan == second.rowSpan)
                assert(a.config.label == "First" and b.config.label == "Second")
                assert(session.draft.panels[3].col == neighbour.col and session.draft.panels[3].row == neighbour.row)
                assert(input.panels[1].col == 0 and input.panels[1].row == 0, "reorder stays in draft")
                assert(editor.move(session, vertical and 0 or -secondSpan, vertical and -secondSpan or 0))
                assert(a.col == 0 and a.row == 0, "reverse reorder restores selected origin")
                assert(b.col == second.col and b.row == second.row, "reverse reorder restores neighbour origin")
            end
        end
    end
end

local function testReorderingWithEmptySpace()
    for _, vertical in ipairs({ true, false }) do
        for offset = 0, 1 do
            for largeSpan = 1, 3 do
                local input = document()
                local first, second = input.panels[1], input.panels[2]
                first.col, first.row = vertical and offset or 0, vertical and 0 or offset
                second.col, second.row = vertical and 0 or 1, vertical and 1 or 0
                second.colSpan, second.rowSpan = vertical and 2 or largeSpan, vertical and largeSpan or 2
                for selected = 1, 2 do
                    local session = newSession(input)
                    editor.select(session, selected)
                    local delta = selected == 1 and largeSpan or -1
                    local wantedCol = vertical and (selected == 1 and offset or 0) or (selected == 1 and largeSpan or 0)
                    local wantedRow = vertical and (selected == 1 and largeSpan or 0) or (selected == 1 and offset or 0)
                    local offered = false
                    for _, candidate in ipairs(editor.movePositions(session)) do
                        if candidate.col == wantedCol and candidate.row == wantedRow then
                            offered = true
                        end
                    end
                    assert(offered, "empty adjacent space permits either panel's drag")
                    assert(editor.move(session, vertical and 0 or delta, vertical and delta or 0))
                    local a, b = session.draft.panels[1], session.draft.panels[2]
                    assert(a.col == (vertical and offset or largeSpan))
                    assert(a.row == (vertical and largeSpan or offset))
                    assert(b.col == 0 and b.row == 0)
                    assert(a.colSpan == 1 and a.rowSpan == 1)
                    assert(b.colSpan == second.colSpan and b.rowSpan == second.rowSpan)
                    assert(not grid.overlaps(a, b))
                    assert(input.panels[2].col == second.col and input.panels[2].row == second.row)
                    assert(editor.move(session, vertical and 0 or -delta, vertical and -delta or 0))
                    assert(a.col == first.col and a.row == first.row)
                    assert(b.col == second.col and b.row == second.row)
                end
                local blocker = editor.clone(first)
                blocker.id = "blocker"
                blocker.col, blocker.row = vertical and (1 - offset) or 0, vertical and 0 or (1 - offset)
                input.panels[3] = blocker
                for selected = 1, 2 do
                    local session = newSession(input)
                    editor.select(session, selected)
                    local delta = selected == 1 and largeSpan or -1
                    assert(not editor.move(session, vertical and 0 or delta, vertical and delta or 0))
                    assert(not session.dirty, "occupied adjacent space blocks the reorder atomically")
                    assert(session.draft.panels[1].col == first.col and session.draft.panels[1].row == first.row)
                    assert(session.draft.panels[2].col == second.col and session.draft.panels[2].row == second.row)
                end
            end
        end
    end
end

local function testNestedStateLists()
    local statePanel = moduleLoader("panels/state.lua")
    modules.state = statePanel
    local input = document()
    input.panels[1].type = "state"
    input.panels[1].config = {
        entries = {
            { label = "MODE", states = { { switch = "SF^", text = "OFF" } } },
        },
    }
    local session = newSession(input)
    local fields = assert(editor.formFields(session))
    local offered = {}
    for _, field in ipairs(fields) do
        if field.path then
            offered[table.concat(field.path, ".")] = field
        end
    end
    assert(offered["1.states"].type == "table-list")
    assert(offered["1.states"].value == 1)
    assert(offered["1.states.1.switch"].entryLabel == "When")
    assert(offered["1.states.1.background"].value == "normal", "omitted nested fields expose their default")
    assert(not session.dirty)
    assert(editor.setPath(session, "entries", { 1, "states", 1, "background" }, "critical"))
    assert(not editor.setPath(session, "entries", { 1, "states", 1, "background" }, "red"))
    assert(not editor.setPath(session, "entries", { 1, "states", 1, "switch" }, nil))
    assert(not editor.setPath(session, "entries", { 1, "states", 1, "text" }, 1))
    assert(editor.appendItem(session, "entries", { 1, "states" }))
    assert(editor.appendItem(session, "entries", { 1, "states" }))
    assert(not editor.appendItem(session, "entries", { 1, "states" }), "condition maximum is enforced")
    assert(not editor.appendItem(session, "entries", { 1, "label" }), "scalar paths cannot be appended")
    assert(not editor.appendItem(session, "entries", { 2, "states" }), "missing list paths cannot be appended")
    local entries = session.draft.panels[1].config.entries
    assert(entries[1].states[1].background == "critical")
    assert(entries[1].states[2].background == nil, "append uses a fresh condition, not the winner's background")
    assert(editor.setPath(session, "entries", { 1, "states", 2, "text" }, "SECOND"))
    assert(entries[1].states[3].text == nil, "new conditions start blank and never alias each other")
    assert(editor.removeItem(session, "entries", 1, { 1, "states" }))
    assert(entries[1].states[1].text == "SECOND", "removing preserves priority of remaining conditions")
    assert(editor.appendItem(session, "entries"))
    assert(editor.setPath(session, "entries", { 2, "states", 1, "text" }, "COPY"))
    assert(entries[1].states[1].text == "SECOND", "duplicated entries deep-copy their conditions")
    assert(input.panels[1].config.entries[1].states[1].background == nil, "nested edits stay in the working copy")
    local applied, saved = editor.apply(session)
    assert(applied, table.concat(saved or {}, "; "))
    local reopened = newSession(saved)
    assert(reopened.draft.panels[1].config.entries[2].states[1].text == "COPY", "nested lists survive applying")
    local blank = newSession({ version = layout.VERSION, grid = { columns = 4, rows = 4 }, panels = {} })
    assert(editor.add(blank, "state"))
    local blankEntries = blank.draft.panels[1].config.entries
    assert(#blankEntries == 0, "new state panels have no entries")
    assert(editor.apply(blank), "empty state panels can be saved")
    assert(editor.appendItem(blank, "entries"))
    blankEntries = blank.draft.panels[1].config.entries
    assert(blankEntries[1].label == nil and #blankEntries[1].states == 0, "first entry starts blank")
    assert(editor.apply(blank), "empty state entries can be saved")
    assert(editor.appendItem(blank, "entries", { 1, "states" }))
    blankEntries = blank.draft.panels[1].config.entries
    assert(next(blankEntries[1].states[1]) == nil, "new states have no switch or text")
    assert(editor.apply(blank), "unfinished states can be saved")
    assert(editor.removeItem(blank, "entries", 1, { 1, "states" }), "last condition can be removed")
    assert(editor.removeItem(blank, "entries", 1), "last entry can be removed")
    assert(editor.apply(blank), "cleared state panels can be saved")
    modules.state = nil
end

local function testAllPanelDrawersStartWithLabel()
    local expectedOrder = {
        output = { "label", "firstChannel", "channelCount", "showNames", "showTrim", "accent" },
        chart = { "label", "metrics", "timeRange", "duration", "scaling", "range", "accent" },
        ["flight-counter"] = {
            "label",
        },
        ["flight-mode"] = { "label", "showIndex", "accent" },
        ["flight-timer"] = { "label", "timer", "warning", "critical", "accent" },
        ["host-diagnostics"] = { "label", "section", "maxEntries", "accent" },
        ["link-status"] = {
            "label",
            "rssiSource",
            "qualitySource",
            "modeSource",
            "snrSource",
            "powerSource",
            "protocol",
            "reading",
            "extrema",
            "extremaSource",
            "qualityWarning",
            "qualityCritical",
            "marginWarning",
            "marginCritical",
            "rssiWarning",
            "rssiCritical",
            "barMin",
            "barMax",
            "visual",
            "accent",
        },
        metric = { "metrics", "visual", "accent" },
        ["model-identity"] = { "label", "presentation", "showLabels", "accent" },
        navigation = {
            "label",
            "source",
            "homeMode",
            "satelliteSource",
            "satelliteWarning",
            "satelliteCritical",
            "showTape",
            "bearingFormat",
            "showCoordinates",
            "showSatellites",
            "accent",
        },
        ["rx-battery"] = {
            "label",
            "source",
            "cells",
            "reading",
            "cellFull",
            "cellWarning",
            "cellCritical",
            "cellEmpty",
            "visual",
            "showPack",
            "showCount",
            "showDelta",
            "accent",
        },
        ["service-probe"] = { "label", "service", "source", "index", "accent" },
        state = { "entries", "accent" },
        ["tx-battery"] = {
            "label",
            "packEmpty",
            "packFull",
            "warning",
            "critical",
            "visual",
            "showPercent",
            "accent",
        },
        ["trim-panel"] = { "label", "trim1", "trim2", "trim4", "scale", "readout", "accent" },
    }
    for _, entry in ipairs(editor.CATALOG) do
        local module = moduleLoader("panels/" .. entry.type .. ".lua")
        modules[entry.type] = module
        local input = document()
        input.panels[1].type = entry.type
        input.panels[1].config = {}
        local session = newSession(input)
        local fields = assert(editor.formFields(session))
        local actualOrder = {}
        for _, field in ipairs(fields) do
            if field.key and not field.path then
                actualOrder[#actualOrder + 1] = field.key
            end
        end
        local expected = assert(expectedOrder[entry.type], entry.type .. " has no drawer order")
        assert(#actualOrder == #expected, entry.type .. " drawer has an unexpected setting count")
        for index, key in ipairs(expected) do
            assert(actualOrder[index] == key, entry.type .. " drawer order at " .. index .. " should be " .. key)
        end
        local hasLabel = false
        for _, setting in ipairs(module.settings or {}) do
            hasLabel = hasLabel or setting.key == "label"
        end
        if hasLabel then
            assert(fields[1].key == "label", entry.type .. " drawer must start with Label")
            local count = 0
            for _, field in ipairs(fields) do
                if field.key == "label" then
                    count = count + 1
                end
            end
            assert(count == 1, entry.type .. " drawer must not duplicate Label")
        end
    end
end

--- Drawer labels share the row with their control. "Critical below
--- satellites" is the longest that fits at the drawer's label width.
local function testDrawerLabelsFit()
    local longest = #"Critical below satellites"
    local function check(kind, settings)
        for _, setting in ipairs(settings or {}) do
            if type(setting.label) == "string" then
                assert(#setting.label <= longest, kind .. " label is truncated in the drawer: " .. setting.label)
            end
            check(kind, setting.fields)
        end
    end
    for _, entry in ipairs(editor.CATALOG) do
        local module = moduleLoader("panels/" .. entry.type .. ".lua")
        check(entry.type, module.settings)
    end
end

--- A number that may be left unset needs a drawer step that unsets it again;
--- without one, the drawer shows 0 and a cleared alarm cannot be restored.
local function testOptionalNumbersCanBeCleared()
    for _, entry in ipairs(editor.CATALOG) do
        local module = moduleLoader("panels/" .. entry.type .. ".lua")
        modules[entry.type] = module
        local input = document()
        input.panels[1].type = entry.type
        input.panels[1].config = {}
        local fields = assert(editor.formFields(newSession(input)))
        local byKey = {}
        for _, field in ipairs(fields) do
            if field.key and not field.path then
                byKey[field.key] = field
            end
        end
        for _, setting in ipairs(module.settings) do
            if setting.type == "number" and setting.default == nil and not setting.drawerField then
                assert(setting.empty, entry.type .. " " .. setting.key .. " cannot be cleared in the drawer")
                assert(
                    type(setting.min) == "number",
                    entry.type .. " " .. setting.key .. " needs a minimum below which it is unset"
                )
                local field = assert(byKey[setting.key], entry.type .. " " .. setting.key .. " is not in the drawer")
                assert(
                    field.empty == setting.empty,
                    entry.type .. " " .. setting.key .. " loses its unset step in the drawer"
                )
            end
        end
    end
end

local function testGridSizes()
    for _, size in ipairs({ 4, 6, 8 }) do
        local session = newSession()
        assert(editor.setGridSize(session, size))
        assert(session.dirty == (size ~= 4))
        assert(session.original.grid.columns == 4, "grid changes must not mutate the saved layout")
        assert(session.draft.panels[2].col == 1, "grid changes preserve cell coordinates")
        assert(#editor.availablePositions(session, 1, 1) == size * size - 2)
        assert(editor.move(session, size - 1, size - 1))
        assert(session.draft.panels[1].col == size - 1 and session.draft.panels[1].row == size - 1)
        assert(#editor.movePositions(session) == size * size, "every cell is a distinct move or swap destination")
        assert(not editor.move(session, 1, 0), "moves must respect the selected grid boundary")
        if size > 4 then
            session.dirty = false
            local changed, message = editor.setGridSize(session, 4)
            assert(not changed and string.find(message, "first", 1, true))
            assert(session.draft.grid.columns == size and not session.dirty, "rejected shrink is atomic")
        end
        local valid, saved = editor.apply(session)
        assert(valid, table.concat(saved or {}, "; "))
        assert(saved.grid.columns == size and saved.panels[1].row == size - 1)
        assert(editor.move(session, -(size - 1), -(size - 1)))
        assert(editor.setGridSize(session, 4))
        editor.cancel(session)
        assert(session.draft.grid.columns == size, "cancel restores the saved grid")
    end
    local session = newSession()
    for _, invalid in ipairs({ 0, 5, 7, 9, "6" }) do
        assert(not editor.setGridSize(session, invalid))
        assert(not session.dirty and session.draft.grid.columns == 4)
    end
    for _, typeName in ipairs({ "metric", "chart", "host-diagnostics" }) do
        for _, size in ipairs({ 6, 8 }) do
            session = newSession({ version = layout.VERSION, grid = { columns = size, rows = size }, panels = {} })
            assert(editor.add(session, typeName))
            local placement = session.draft.panels[1]
            local offered = false
            for _, span in ipairs(editor.sizes(session)) do
                offered = offered or span == size .. "x" .. size
            end
            assert(offered, typeName .. " must support the full grid")
            assert(editor.resize(session, size - placement.colSpan, size - placement.rowSpan))
            assert(#editor.resizePositions(session, false, false) > 0)
            local valid, saved = editor.apply(session)
            assert(valid, table.concat(saved or {}, "; "))
            assert(saved.panels[1].colSpan == size)
        end
    end
    for _, size in ipairs({ 6, 8 }) do
        session = newSession({ version = layout.VERSION, grid = { columns = size, rows = size }, panels = {} })
        for _ = 1, size * size do
            assert(editor.add(session, "metric"), "all grid cells must be available")
        end
        assert(not editor.add(session, "metric"), "full grids reject additional panels")
        assert(session.draft.panels[size * size].col == size - 1)
        assert(session.draft.panels[size * size].row == size - 1)
    end
    -- A 320 px screen offers 4 x 4 and 6 x 6 only.
    LCD_W = 320
    session = newSession()
    local changed, message = editor.setGridSize(session, 8)
    assert(not changed and string.find(message, "480 pixels", 1, true), tostring(message))
    assert(session.draft.grid.columns == 4 and not session.dirty)
    assert(editor.setGridSize(session, 6))
    LCD_W = nil
end

local function testIncrementalResize()
    local calls = 0
    modules["resize-test"] = {
        id = "resize-test",
        supportedSpans = { "any" },
        settings = {},
        create = function()
            return {}
        end,
        validateSettings = function(_, span)
            calls = calls + 1
            return span.colSpan < span.rowSpan and { "width must cover height" } or {}
        end,
    }
    for _, size in ipairs({ 4, 6, 8 }) do
        local session = newSession({
            version = layout.VERSION,
            grid = { columns = size, rows = size },
            panels = {
                { id = "selected", type = "resize-test", col = 1, row = 1, colSpan = 2, rowSpan = 2 },
                { id = "neighbour", type = "sample", col = 0, row = 0, colSpan = 1, rowSpan = 1 },
            },
        })
        for _, left in ipairs({ false, true }) do
            for _, top in ipairs({ false, true }) do
                local job = assert(editor.beginResize(session, left, top))
                local done
                repeat
                    calls = 0
                    done = editor.stepResize(job)
                    assert(calls <= 1, "one resize step validates at most one candidate")
                until done
                local expected = {}
                for height = 1, size do
                    for width = 1, size do
                        local candidate = {
                            col = left and 3 - width or 1,
                            row = top and 3 - height or 1,
                            colSpan = width,
                            rowSpan = height,
                        }
                        if
                            grid.validatePlacement(candidate, size, size)
                            and not grid.overlaps(candidate, session.draft.panels[2])
                            and width >= height
                        then
                            expected[#expected + 1] = candidate
                        end
                    end
                end
                assert(#job.positions == #expected, "staged resizing must retain every legal span")
                for index, position in ipairs(job.positions) do
                    for key, value in pairs(position) do
                        assert(value == expected[index][key], "staged resizing must preserve anchors and span order")
                    end
                end
                assert(not session.dirty, "preparing candidates must not edit the draft")
            end
        end
    end
end

local function testAddOnFullGridStaysCheap()
    -- A wide panel that fits nowhere must not search every span it declares.
    local spans = {}
    for rows = 1, 8 do
        for columns = math.max(2, rows), 8 do
            spans[#spans + 1] = columns .. "x" .. rows
        end
    end
    modules.wide = { id = "wide", supportedSpans = spans, settings = {}, create = function() end }
    local panels = {}
    for index = 0, 62 do
        panels[#panels + 1] = {
            id = "p" .. index,
            type = "sample",
            col = index % 8,
            row = index // 8,
            colSpan = 1,
            rowSpan = 1,
            config = { label = "P" },
        }
    end
    local session = newSession({ version = layout.VERSION, grid = { columns = 8, rows = 8 }, panels = panels })
    local ticks = 0
    debug.sethook(function()
        ticks = ticks + 1
    end, "", 200)
    local added = editor.add(session, "wide")
    debug.sethook()
    modules.wide = nil
    assert(not added, "a wide panel cannot fit in one free cell")
    assert(ticks * 200 < 12000, "adding to a full grid used " .. ticks * 200 .. " instructions")
end

local function testMoveOnMixedDenseGridIsStaged()
    -- Wide, tall and single panels fill an 8x8 grid; each move step must stay small.
    local panels = {}
    local function add(id, col, row, colSpan, rowSpan)
        panels[#panels + 1] =
            { id = id, type = "sample", col = col, row = row, colSpan = colSpan, rowSpan = rowSpan, config = {} }
    end
    for col = 0, 6, 2 do
        add("w" .. col, col, 0, 2, 1)
        add("x" .. col, col, 1, 2, 1)
    end
    for col = 0, 7 do
        add("t" .. col, col, 2, 1, 2)
    end
    for row = 4, 7 do
        for col = 0, 7 do
            add("s" .. row .. col, col, row, 1, 1)
        end
    end
    local session = newSession({ version = layout.VERSION, grid = { columns = 8, rows = 8 }, panels = panels })
    session.selected = #panels
    local expected = #editor.movePositions(session)
    local job = assert(editor.beginMove(session))
    local worst, done = 0, false
    while not done do
        local ticks = 0
        debug.sethook(function()
            ticks = ticks + 1
        end, "", 200)
        done = editor.stepMove(job)
        debug.sethook()
        worst = math.max(worst, ticks * 200)
    end
    assert(#job.positions == expected and expected == 32, "staged moves find " .. #job.positions)
    assert(worst <= 2000, "one move step used " .. worst .. " instructions")
end

testIncrementalResize()
testAllPanelDrawersStartWithLabel()
testCatalogAlphabeticalOrder()
testNestedStateLists()
testReorderingWithEmptySpace()
testDirectionalReordering()
testCompatibleSwaps()
testWorkingCopyCancelAndApply()
testPlacementRulesAndResizeAnchor()
testAddRemoveAndStrictSettings()
testDebriefDraft()
testDerivedDebrief()
testAddChannelOutput()
testAddSpanDeclarations()
testCatalogPanelSizes()
testRxBatteryFormAndSourceDrawers()
testSinglePrecisionVoltageSteps()
testDeclaredEntryFieldsAreAlwaysOffered()
testResizePreservesSpanDependentSettings()
testOptionalNumbersCanBeCleared()
testDrawerLabelsFit()
testGridSizes()
testAddOnFullGridStaysCheap()
testMoveOnMixedDenseGridIsStaged()
