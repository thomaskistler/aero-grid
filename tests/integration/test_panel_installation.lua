-- SPDX-License-Identifier: GPL-2.0-only

local root = assert(...)
local hostIo = io
local fixture = assert(loadfile(root .. "/tests/support/widget_fixture.lua"))().new()
local editor = fixture.module("lib/editor.lua")
local definition = fixture.module("main.lua")
local path = root .. "/build/test-widget-fixture/"
local name = "installation"
local context, panelType
local originalPrint = print
local errorLogs = {}

print = function(...)
    local values = {}
    for index = 1, select("#", ...) do
        values[index] = tostring(select(index, ...))
    end
    local message = table.concat(values, " ")
    if string.find(message, "[AeroGrid] ERROR", 1, true) then
        errorLogs[#errorLogs + 1] = message
    else
        originalPrint(...)
    end
end

-- EdgeTX luaGetFieldInfo (radio/src/lua/api_general.cpp) uses luaL_checkstring
-- after its numeric-id branch. In particular, a blank new list entry is not
-- a valid argument. Keep this suite faithful even before the shared mock fix.
local fieldInfo = getFieldInfo
getFieldInfo = function(source)
    assert(
        type(source) == "string" or type(source) == "number",
        tostring(panelType) .. ": getFieldInfo requires a name or id"
    )
    return fieldInfo(source)
end
getSourceName = function(index)
    local info = getFieldInfo(index)
    return info and info.name or ""
end
getSourceIndex = function(source)
    local info = getFieldInfo(source)
    return info and info.id or 0
end
CHAR_UP, CHAR_DOWN = string.char(192), string.char(193)

EVT_TOUCH_FIRST, EVT_TOUCH_BREAK, EVT_TOUCH_TAP = 9101, 9102, 9103
EVT_VIRTUAL_EXIT = 9104
fixture.lvglMock.setAppMode(true)
fixture.lvglMock.setFullScreen(true)

local firstObject
local function healthy()
    assert(#errorLogs == 0, panelType .. ": " .. table.concat(errorLogs, "\n"))
    assert(#context.errors == 0, panelType .. ": " .. table.concat(context.errors, "\n"))
    assert(#context.rejected == 0, panelType .. ": rejected panel")
    local state = context.editorUi
    assert(not state or not state.previewError, panelType .. ": " .. tostring(state and state.previewError))
    for _, entry in ipairs(context.panels) do
        assert(not entry.failed, panelType .. ": failed panel")
    end
end

local function frame(event, touch, draining)
    if not draining then
        fixture.tick(20)
    end
    definition.refresh(context, event, touch)
    fixture.lvglMock.settle()
    -- The mock stores dynamic LVGL properties but does not run callRefs.
    -- Evaluate display getters, not input/action callbacks, each frame.
    for index = firstObject, #fixture.lvglMock.objects do
        local object = fixture.lvglMock.objects[index]
        local current, retired = object, false
        while current do
            if current.invalid or current.cleared then
                retired = true
                break
            end
            current = current.parent
        end
        if not retired then
            for _, key in ipairs({ "text", "value", "get", "font", "color", "textColor", "visible", "active" }) do
                local getter = object.properties[key]
                if type(getter) == "function" then
                    getter()
                end
            end
        end
    end
    healthy()
    if not draining then
        for _ = 1, 100 do
            if
                not context.inputQueue
                and not context.openRequest
                and not (
                    context.hostTask
                    and context.scheduler.state(context.hostTask).refused == context.scheduler.callbacks
                )
            then
                break
            end
            frame(nil, nil, true)
        end
        assert(not context.inputQueue, "queued input did not receive a grant")
    end
end

local function untilReady(predicate, message)
    for _ = 1, 500 do
        frame()
        if predicate() then
            return
        end
    end
    error(panelType .. ": " .. message)
end

local function drawerReady()
    untilReady(function()
        local state = assert(context.editorUi, "editor closed unexpectedly")
        return not state.buildStage
            and not state.drawerPending
            and not state.nativeInput
            and not state.drawerBuild
            and not state.previewPending
            and not state.previewRefresh
    end, "editor/drawer did not settle")
end

local function tap(x, y)
    frame(EVT_TOUCH_FIRST, { x = x, y = y })
    frame(EVT_TOUCH_BREAK, { x = x, y = y })
    frame(EVT_TOUCH_TAP, { x = x, y = y })
end

local function action(kind, key)
    for _, row in ipairs(context.editorUi.drawerControls) do
        if row.field.action == kind and row.field.key == key then
            return row.object.properties
        end
    end
    error(panelType .. ": missing drawer action " .. kind .. "/" .. key)
end

local function control(key, leaf)
    for _, row in ipairs(context.editorUi.drawerControls) do
        local field = row.field
        if field.key == key and (not leaf or field.path and field.path[#field.path] == leaf) then
            return row.object.properties
        end
    end
    error(panelType .. ": missing control " .. key .. "/" .. tostring(leaf))
end

local function back()
    lvgl.close(context.editorUi.nativeDrawer)
    drawerReady()
end

local function same(actual, expected)
    assert(type(actual) == type(expected), panelType .. ": persisted value changed type")
    if type(expected) ~= "table" then
        assert(actual == expected, panelType .. ": persisted value changed")
        return
    end
    for key, value in pairs(expected) do
        same(actual[key], value)
    end
    for key in pairs(actual) do
        assert(expected[key] ~= nil, panelType .. ": unexpected persisted key " .. tostring(key))
    end
end

-- The loaded document carries a debrief derived from its panels; the file does not.
local function loaded()
    assert(context.debriefGenerated and context.document.debrief, panelType .. ": debrief was not derived")
    local document = {}
    for key, value in pairs(context.document) do
        document[key] = value
    end
    document.debrief = nil
    return document
end

local function running()
    healthy()
    assert(#context.panels == 1, panelType .. ": panel was not built")
    local entry = context.panels[1]
    assert(entry.placement.type == panelType and entry.instance and entry.container, panelType .. ": missing instance")
    assert(entry.container.properties.w > 0 and entry.container.properties.h > 0, panelType .. ": empty bounds")
    for _ = 1, 20 do
        frame()
    end
    assert(not entry.failed, panelType .. ": panel failed while refreshing")
end

for catalogIndex, item in ipairs(editor.CATALOG) do
    panelType = item.type
    fixture.reset()
    errorLogs = {}
    firstObject = #fixture.lvglMock.objects + 1
    local savedPath = path .. "AEROGRID/layouts/" .. name .. ".yaml"
    os.remove(savedPath)
    os.remove(savedPath .. ".bak")
    local file = assert(hostIo.open(path .. "layouts/" .. name .. ".yaml", "w"))
    file:write("version: 3\ngrid:\n  columns: 4\n  rows: 4\npanels: []\n")
    file:close()
    context = fixture.createLoaded(nil, { Layout = name, Theme = "modern-dark" }, path)
    local add, wrapped = context.scheduler.add, {}
    context.scheduler.add = function(task)
        if task.kind == "editor" and not wrapped[task] then
            wrapped[task] = true
            local step = task.step
            task.step = function(work, now, slots, hidden)
                local state = work.kind == "editor" and context.editorUi or {}
                local building = state.drawerBuild
                    and not state.nativeInput
                    and not state.drawerPending
                    and not state.previewPending
                    and not state.previewRefresh
                    and not state.exitCommand
                    and not state.saving
                local row = building and state.drawerBuild
                local field = row and state.drawerFields[row]
                if building then
                    assert(slots == (field and 4 or 32), panelType .. ": incorrect drawer reservation")
                elseif state.nativeInput or state.drawerPending then
                    assert(slots == 32, panelType .. ": drawer commands must retain full grants")
                end
                local used, again = step(work, now, slots, hidden)
                if row then
                    assert(
                        field and state.drawerBuild == row + 1 or not field and not state.drawerBuild,
                        panelType .. ": drawer advancement must build at most one row"
                    )
                end
                return used, again
            end
        end
        return add(task)
    end
    healthy()
    assert(#context.document.panels == 0 and #context.panels == 0, "installation must start empty")

    frame(EVT_TOUCH_FIRST, { x = 50, y = 40 })
    fixture.tick(150)
    untilReady(function()
        return context.editorUi ~= nil
    end, "long press did not open the editor")
    drawerReady()
    frame(EVT_TOUCH_BREAK)
    local add = assert(context.editorUi.addRect, "empty grid has no Add button")
    tap(add.x + add.w / 2, add.y + add.h / 2)
    local menu = fixture.lvglMock.menu()
    assert(menu.title == "Select panel" and menu.values[catalogIndex] == item.label, "catalog/picker mismatch")
    menu.set(catalogIndex)
    drawerReady()
    local session = context.editorSession
    assert(#session.draft.panels == 1, panelType .. ": picker failed to add panel")
    assert(context.editorUi.mode == "configure", panelType .. ": picker did not open configuration")
    local placement = session.draft.panels[1]
    assert(placement.type == panelType, "picker added the wrong panel")
    local module = fixture.module("panels/" .. panelType .. ".lua")
    local supported = module.supportedSpans == nil
    for _, span in ipairs(module.supportedSpans or {}) do
        supported = supported or span == "any" or span == placement.colSpan .. "x" .. placement.rowSpan
    end
    assert(supported, panelType .. ": added at an unsupported size")

    if panelType == "chart" then
        for _, row in ipairs(context.editorUi.drawerControls) do
            if row.field.key == "range" then
                assert(row.row.hidden, "the obsolete panel-wide range selector must stay hidden")
            end
        end
    end
    if panelType == "metric" or panelType == "chart" then
        assert(#placement.config.metrics == 0, panelType .. " must start with an empty list")
        action("append", "metrics").press()
        drawerReady()
        assert(#placement.config.metrics == 1 and placement.config.metrics[1].source == nil, "first metric is blank")
        assert(action("item", "metrics").text == "Metric 1", "blank metric shows its list position")
        action("item", "metrics").press()
        drawerReady()
        assert(fixture.lvglMock.menu().values[1] == "Edit", "a list item offers Edit first")
        fixture.lvglMock.menu().set(1)
        drawerReady()
        control("metrics", "source").set(getFieldInfo("Alt").id)
        drawerReady()
        control("metrics", "label").set("Installed altitude")
        drawerReady()
        if panelType == "chart" then
            local entry = placement.config.metrics[1]
            local minimum, maximum = control("metrics", "rangeMin"), control("metrics", "rangeMax")
            assert(minimum.value == "" and maximum.value == "", "automatic bounds must start blank")
            assert(entry.rangeMin == nil and entry.rangeMax == nil, "Auto must not store a numeric bound")
            minimum.set("0")
            drawerReady()
            maximum.set("200")
            drawerReady()
            assert(entry.rangeMin == 0 and entry.rangeMax == 200, "entered bounds must be retained")
            maximum.set("")
            drawerReady()
            assert(entry.rangeMin == 0 and entry.rangeMax == nil, "Auto must clear only the selected bound")
            minimum.set("")
            drawerReady()
            assert(entry.rangeMin == nil and entry.rangeMax == nil, "both bounds can be automatic")
            minimum.set("-10")
            drawerReady()
            maximum.set("200")
            drawerReady()
            assert(entry.rangeMin == -10 and entry.rangeMax == 200, "negative bounds must remain editable")
            minimum.set("")
            drawerReady()
            assert(entry.rangeMin == nil and entry.rangeMax == 200, "one-sided bounds must survive saving")
            assert(minimum.value == "", "automatic minimum must remain blank")
        end
        back()
    end
    back()
    assert(#context.document.panels == 0, "preview must not commit the draft")
    running()
    local expected = editor.clone(session.draft)

    frame(EVT_VIRTUAL_EXIT)
    menu = fixture.lvglMock.menu()
    assert(menu.title == "Unsaved changes", "installation must offer to save")
    local saveIndex
    for index, label in ipairs(menu.values) do
        if label == "Save" then
            saveIndex = index
        end
    end
    menu.set(assert(saveIndex, "Save missing"))
    untilReady(function()
        return not context.editorUi
            and not context.stage
            and not context.reloadState
            and not context.debriefDerivePending
    end, "save/apply did not finish")
    same(loaded(), expected)
    running()
    local saved = assert(hostIo.open(savedPath, "r"), "Save did not write a user layout")
    local document = assert(context.yaml.parse(saved:read("*a")))
    saved:close()
    same(document, expected)

    firstObject = #fixture.lvglMock.objects + 1
    context = fixture.createLoaded(nil, { Layout = name, Theme = "modern-dark" }, path)
    fixture.pumpUntil(context, function(host)
        return not host.debriefDerivePending
    end, 200, 5)
    same(loaded(), expected)
    running()
    if panelType == "metric" or panelType == "chart" then
        assert(context.panels[1].settings.metrics[1].source == "Alt", "configured metric source did not reload")
    end
    if panelType == "chart" then
        local entry = context.panels[1].settings.metrics[1]
        assert(entry.rangeMin == nil and entry.rangeMax == 200, "Auto and explicit bounds did not reload")
    end
end

print = originalPrint
