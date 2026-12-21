-- Editor work on a full 8x8 grid stays within the callback budget.
local root = assert(...)
local fixture = assert(loadfile(root .. "/tests/support/widget_fixture.lua"))(root).new()
fixture.reset()
fixture.lvglMock.setAppMode(true)
fixture.lvglMock.setFullScreen(true)

-- A full callback: 32 slots of 500 instructions plus the host's base cost.
local LIMIT = 17000

local SOURCES = { "Alt", "RxBt", "Curr" }

--- A full 8x8 layout of 1x1 panels. `options.kind` picks the panel type and
--- `options.readings` how many fully configured metric readings each has.
local function layout(options)
    options = options or {}
    local explicit = options.explicit
    local lines = { "version: 5", "grid:", "  columns: 8", "  rows: 8", "panels:" }
    local function add(line)
        lines[#lines + 1] = line
    end
    for index = 1, 64 do
        add("  - id: m" .. index)
        add("    type: " .. (options.kind or "metric"))
        add("    col: " .. (index - 1) % 8)
        add("    row: " .. (index - 1) // 8)
        add("    colSpan: 1")
        add("    rowSpan: 1")
        add("    config:")
        if options.kind == "navigation" then
            add("      source: GPS")
            add("      label: Nav")
        elseif options.readings then
            add("      metrics:")
            for reading = 1, options.readings do
                add("        - source: " .. SOURCES[reading])
                add("          label: R" .. reading)
                add("          unit: m")
                add("          precision: 1")
                add("          rangeMin: 0")
                add("          rangeMax: 100")
                add("          warning: 80")
                add("          critical: 90")
            end
        else
            add("      metrics:")
            add("        - source: Alt")
            add("          warning: 80")
            add("          critical: 90")
        end
    end
    if explicit then
        add("debrief:")
        add("  enabled: true")
        add("  tiles:")
        add("    - title: Alt")
        add("      colSpan: 2")
        add("      rowSpan: 2")
        add("      series:")
        add("        - source: Alt")
        add("          statistic: max")
    end
    return table.concat(lines, "\n") .. "\n"
end

local definition = fixture.module("main.lua")

local function load(name, text)
    local file = assert(fixture.hostIo.open(fixture.path .. "layouts/" .. name .. ".yaml", "w"))
    file:write(text)
    file:close()
    local context = fixture.createLoaded(nil, { Layout = name, Theme = "modern-dark" }, nil, definition)
    fixture.pump(context, 80)
    assert(#context.errors == 0, table.concat(context.errors, "\n"))
    return context
end

--- Pump until `ready`, returning the costliest callback.
local function worstUntil(context, ready)
    local refresh, worst = definition.refresh, 0
    definition.refresh = function(...)
        local count = 0
        fixture.lvglMock.setPropertyValidation(false)
        fixture.lvglMock.setCallCounting(false)
        fixture.lcdMock.setTextMeasurement(false)
        debug.sethook(function()
            count = count + 1
        end, "", 200)
        refresh(...)
        debug.sethook()
        worst = math.max(worst, count * 200)
    end
    local reached = fixture.pumpUntil(context, ready, 400)
    definition.refresh = refresh
    return reached, worst
end

-- Opening the debrief page, with and without a saved debrief.
for _, case in ipairs({ { false }, { true }, { false, 3 }, { true, 3 } }) do
    local explicit, readings = case[1], case[2]
    local name = (explicit and "dense-explicit" or "dense-derived") .. (readings or "")
    local context = load(name, layout({ explicit = explicit, readings = readings }))
    context.aeroMenuHandlers.debrief()
    local opened, worst = worstUntil(context, function(host)
        local ui = host.editorUi
        return ui and ui.nativeDrawer and not ui.drawerBuild and not ui.drawerPending
    end)
    assert(opened, name .. ": debrief page never opened")
    assert(worst <= LIMIT, string.format("%s: worst callback %d exceeds %d", name, worst, LIMIT))
    local tiles = context.editorUi.session.draft.debrief.tiles
    assert(#tiles > 0, name .. ": debrief has no tiles")
end

-- Loading derives the debrief a few panels per callback, even when every
-- reading's sensor is missing.
do
    local file = assert(fixture.hostIo.open(fixture.path .. "layouts/dense-load.yaml", "w"))
    file:write(layout({ readings = 3 }))
    file:close()
    local fieldInfo, refresh, worst, steps = getFieldInfo, definition.refresh, 0, 0
    getFieldInfo = function()
        return nil
    end
    definition.refresh = function(context, ...)
        if context.stage or not context.debriefDerivePending then
            return refresh(context, ...)
        end
        local count = 0
        fixture.lvglMock.setPropertyValidation(false)
        fixture.lvglMock.setCallCounting(false)
        fixture.lcdMock.setTextMeasurement(false)
        debug.sethook(function()
            count = count + 1
        end, "", 200)
        refresh(context, ...)
        debug.sethook()
        worst, steps = math.max(worst, count * 200), steps + 1
    end
    local context = fixture.createLoaded(nil, { Layout = "dense-load", Theme = "modern-dark" }, nil, definition)
    fixture.pumpUntil(context, function(host)
        return not host.debriefDerivePending
    end, 400, 5)
    definition.refresh, getFieldInfo = refresh, fieldInfo
    assert(#context.errors == 0, table.concat(context.errors, "\n"))
    assert(steps > 2 and context.document.debrief, "no debrief was derived after the load")
    assert(worst <= LIMIT, string.format("worst debrief derive callback %d exceeds %d", worst, LIMIT))
end

-- Switching between foreground and background enrols the panel tasks a
-- batch per callback.
do
    local context = load("dense-switch", layout({ kind = "navigation" }))
    local function measure(callback)
        local count = 0
        fixture.lvglMock.setPropertyValidation(false)
        fixture.lvglMock.setCallCounting(false)
        fixture.lcdMock.setTextMeasurement(false)
        debug.sethook(function()
            count = count + 1
        end, "", 200)
        callback(context)
        debug.sethook()
        return count * 200
    end
    local worst = 0
    for _ = 1, 3 do
        for _ = 1, 4 do
            fixture.tick()
            worst = math.max(worst, measure(definition.background))
        end
        for _ = 1, 4 do
            fixture.tick()
            worst = math.max(worst, measure(definition.refresh))
        end
    end
    assert(#context.errors == 0, table.concat(context.errors, "\n"))
    assert(worst <= LIMIT, string.format("switch: worst callback %d exceeds %d", worst, LIMIT))
end

-- Leaving the editor restores every panel whose size the preview changed.
do
    local context = load("dense-restore", layout())
    context.aeroMenuHandlers.uiSetup()
    assert(fixture.pumpUntil(context, function(host)
        local ui = host.editorUi
        return ui and not ui.build and not ui.drawerBuild
    end, 400))
    for _, entry in ipairs(context.panels) do
        local preview = {}
        for key, value in pairs(entry.placement) do
            preview[key] = value
        end
        preview.colSpan = 2
        entry.placement = preview
    end
    context.editorPreviewChanged = true
    context.editorUi.handlers.close(false)
    local restored, worst = worstUntil(context, function(host)
        return not host.editorRestore
    end)
    assert(restored, "restore never finished")
    assert(worst <= LIMIT, string.format("restore: worst callback %d exceeds %d", worst, LIMIT))
end

-- A touch on the last panel finds it without measuring every panel.
do
    local context = load("dense-hit", layout())
    fixture.lvglMock.setPropertyValidation(false)
    fixture.lvglMock.setCallCounting(false)
    local count = 0
    debug.sethook(function()
        count = count + 1
    end, "", 200)
    local touch = { x = context.zone.w - 1, y = context.zone.h - 1 }
    local hit = context.editorController.editorEntryHit(context, _G.EVT_TOUCH_FIRST, touch, true)
    debug.sethook()
    assert(hit, "the last panel must be hit")
    assert(count * 200 <= 5000, string.format("hit test cost %d", count * 200))
end

-- A dashboard tap between dense panels does not measure every panel.
do
    _G.EVT_TOUCH_FIRST, _G.EVT_TOUCH_TAP, _G.EVT_TOUCH_BREAK = 9101, 9103, 9104
    local context = load("dense-tap", layout({ kind = "navigation" }))
    local first = assert(context.grid.rect(context.zone, { col = 0, row = 0, colSpan = 1, rowSpan = 1 }, 8, 8, 4))
    local touch = { x = first.x + first.w + 1, y = first.y + math.floor(first.h / 2) }
    local refresh, worst = definition.refresh, 0
    fixture.lvglMock.setPropertyValidation(false)
    fixture.lvglMock.setCallCounting(false)
    fixture.lcdMock.setTextMeasurement(false)
    for _, event in ipairs({ _G.EVT_TOUCH_FIRST, _G.EVT_TOUCH_TAP }) do
        local count = 0
        debug.sethook(function()
            count = count + 1
        end, "", 200)
        refresh(context, event, touch)
        debug.sethook()
        worst = math.max(worst, count * 200)
    end
    fixture.lvglMock.setPropertyValidation(true)
    fixture.lvglMock.setCallCounting(true)
    fixture.lcdMock.setTextMeasurement(true)
    local pumps = 0
    local _, pumped = worstUntil(context, function()
        pumps = pumps + 1
        return pumps > 10
    end)
    worst = math.max(worst, pumped)
    assert(worst <= LIMIT, string.format("gutter tap: worst callback %d exceeds %d", worst, LIMIT))
    assert(not context.openRequest, "a gutter tap opens nothing")
end

-- Comparing fully configured panels for a preview, and restoring them.
do
    local context = load("dense-full", layout({ readings = 3 }))
    context.aeroMenuHandlers.uiSetup()
    assert(fixture.pumpUntil(context, function(host)
        local ui = host.editorUi
        return ui and not ui.buildStage and not ui.drawerBuild and not ui.previewPending
    end, 400))
    local state = context.editorUi
    state.session.draft.panels[33].config.accent = "green"
    state.previewPending = true
    local previewed, worst = worstUntil(context, function()
        return not state.previewPending and not state.previewRefresh
    end)
    assert(previewed, "preview never finished")
    assert(worst <= LIMIT, string.format("full preview: worst callback %d exceeds %d", worst, LIMIT))
    state.handlers.close(false)
    local restored, restoreWorst = worstUntil(context, function(host)
        return not host.editorRestore
    end)
    assert(restored, "full restore never finished")
    assert(restoreWorst <= LIMIT, string.format("full restore: worst callback %d exceeds %d", restoreWorst, LIMIT))
end
