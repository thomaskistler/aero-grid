-- SPDX-License-Identifier: GPL-2.0-only

local root = assert(...)
local hostIo = io
local originalPrint, errorLogs = print, {}
print = function(message)
    errorLogs[#errorLogs + 1] = message
end
local function logged(fragment)
    for _, message in ipairs(errorLogs) do
        if string.find(message, fragment, 1, true) then
            return message
        end
    end
end
local widget = assert(loadfile(root .. "/tests/support/widget_fixture.lua"))().new()
local path = root .. "/build/test-widgets/editor-ui/"
os.execute("mkdir -p '" .. path .. "'")
os.execute("cp -R '" .. root .. "/src/WIDGETS/AeroGrid/.' '" .. path .. "'")
-- User layouts are saved beside the copy, as /AEROGRID/ sits beside /WIDGETS/.
os.execute("rm -rf '" .. path .. "AEROGRID'")
local events = {
    EVT_TOUCH_FIRST = 9101,
    EVT_TOUCH_LONG = 9102,
    EVT_TOUCH_TAP = 9103,
    EVT_TOUCH_SLIDE = 9104,
    EVT_TOUCH_BREAK = 9105,
    EVT_VIRTUAL_EXIT = 9106,
    EVT_VIRTUAL_ENTER = 9107,
    EVT_VIRTUAL_NEXT = 9108,
}
local previous, oldMetatable = {}, getmetatable(_G)
for name in pairs(events) do
    previous[name] = rawget(_G, name)
    rawset(_G, name, nil)
end
setmetatable(_G, {
    __index = function(_, name)
        if events[name] then
            return events[name]
        end
        local index = oldMetatable and oldMetatable.__index
        if type(index) == "function" then
            return index(_G, name)
        end
        if type(index) == "table" then
            return index[name]
        end
    end,
})

local function equal(actual, expected, message)
    assert(actual == expected, message .. ": expected " .. tostring(expected) .. ", got " .. tostring(actual))
end
local function write(name, contents)
    local file = assert(hostIo.open(path .. "layouts/" .. name .. ".yaml", "w"))
    file:write(contents)
    file:close()
end
local function document(count, size)
    size = size or 4
    local lines = { "version: 1", "grid:", "  columns: " .. size, "  rows: " .. size, "panels:" }
    for index = 1, count do
        lines[#lines + 1] = string.format(
            "  - id: m%d\n    type: metric\n    col: %d\n    row: %d\n    colSpan: 1\n    rowSpan: 1\n    config:\n      metrics:\n        - source: Alt\n          label: ALT\n      visual: none",
            index,
            (index - 1) % size,
            math.floor((index - 1) / size)
        )
    end
    -- An explicit empty debrief keeps derived tiles, and the recording the
    -- scheduler budgets on the radio, out of these editor-only measurements.
    lines[#lines + 1] = "debrief:\n  tiles: []"
    return table.concat(lines, "\n")
end
write("edit-sparse", document(1))
write("edit-full", document(16))
write("edit-pair", document(2))
for _, vertical in ipairs({ true, false }) do
    write(
        vertical and "edit-vertical-swap" or "edit-horizontal-swap",
        table.concat({
            "version: 1\ngrid:\n  columns: 4\n  rows: 4\npanels:",
            "  - id: first\n    type: metric\n    col: 0\n    row: 0\n    colSpan: 2\n    rowSpan: 1\n    config:\n      visual: none",
            vertical
                    and "  - id: second\n    type: metric\n    col: 0\n    row: 1\n    colSpan: 2\n    rowSpan: 2\n    config:\n      visual: none"
                or "  - id: second\n    type: metric\n    col: 2\n    row: 0\n    colSpan: 1\n    rowSpan: 1\n    config:\n      visual: none",
            vertical
                    and "  - id: neighbour\n    type: metric\n    col: 0\n    row: 3\n    colSpan: 2\n    rowSpan: 1\n    config:\n      visual: none"
                or "  - id: neighbour\n    type: metric\n    col: 3\n    row: 0\n    colSpan: 1\n    rowSpan: 1\n    config:\n      visual: none",
        }, "\n")
    )
end
local definition = widget.module("main.lua")
local context
-- A full callback: 32 slots of 500 instructions plus the host's base cost.
local CALLBACK_LIMIT = 17000
local worst = 0
local function refresh(event, touch, draining)
    widget.lvglMock.setPropertyValidation(false)
    widget.lvglMock.setCallCounting(false)
    widget.lcdMock.setTextMeasurement(false)
    local ticks = 0
    local function hook()
        ticks = ticks + 1
    end
    debug.sethook(hook, "", 200)
    local ok, err = pcall(definition.refresh, context, event, touch)
    debug.sethook()
    widget.lvglMock.setPropertyValidation(true)
    widget.lvglMock.setCallCounting(true)
    widget.lcdMock.setTextMeasurement(true)
    assert(ok, tostring(err))
    worst = math.max(worst, ticks * 200)
    assert(
        ticks * 200 <= CALLBACK_LIMIT,
        "editor callback exceeded budget: "
            .. tostring(ticks * 200)
            .. " at line "
            .. tostring(debug.getinfo(2, "l").currentline)
            .. " caller="
            .. tostring((debug.getinfo(3, "l") or {}).currentline)
            .. " stage="
            .. tostring(context.stage)
    )
    widget.lvglMock.settle()
    if not draining then
        for _ = 1, 10 do
            if
                not context.inputQueue
                and not context.openRequest
                and not (context.inputTask and context.scheduler.state(context.inputTask).refused == context.scheduler.callbacks)
                and not (context.hostTask and context.scheduler.state(context.hostTask).refused == context.scheduler.callbacks)
                and not (context.menuTask and (context.scheduler.state(context.menuTask).ran == context.scheduler.callbacks or context.scheduler.state(
                    context.menuTask
                ).refused == context.scheduler.callbacks))
                and not (
                    context.hostKind
                    and context.scheduler.state(context.hostTask).ran ~= context.scheduler.callbacks
                )
            then
                break
            end
            refresh(nil, nil, true)
        end
        assert(not context.inputQueue, "queued input did not receive a grant")
    end
end
local function settle()
    for _ = 1, 60 do
        refresh()
        if context.editorUi and not context.editorUi.buildStage then
            return
        end
    end
    error("editor did not become ready: " .. table.concat(context.errors, "; "))
end
local function settleSave()
    for _ = 1, 500 do
        if not context.editorUi or not context.editorUi.saving then
            return
        end
        refresh()
    end
    error("save did not settle")
end
--- Leave the editor with RTN and, when changes ask, pick `choice` in the menu.
local function exitWith(choice)
    refresh(EVT_VIRTUAL_EXIT)
    local state = context.editorUi
    if not state or state.saving or not choice then
        return
    end
    local menu = widget.lvglMock.menu()
    equal(menu.title, "Unsaved changes", "changed draft asks before leaving")
    for index, value in ipairs(menu.values) do
        if value == choice then
            menu.set(index)
            refresh()
            for _ = 1, 20 do
                if not state.exitCommand then
                    break
                end
                refresh(nil, nil, true)
            end
            assert(not state.exitCommand, "editor exit command did not receive a grant")
            return
        end
    end
    error("exit menu has no " .. choice .. ": " .. table.concat(menu.values, ", "))
end
local function tap(x, y)
    refresh(EVT_TOUCH_FIRST, { x = x, y = y })
    refresh(EVT_TOUCH_BREAK, { x = x, y = y })
    -- A release that already opened a drawer leaves its tap queued behind the build.
    local editor = context.editorUi
    if not (editor and (editor.drawerPending or editor.drawerBuild ~= nil)) then
        refresh(EVT_TOUCH_TAP, { x = x, y = y })
    end
end
local function settleDrawer()
    for _ = 1, 150 do
        refresh()
        assert(context.editorUi, "drawer failed: " .. table.concat(context.errors, "; "))
        if
            not context.editorUi.drawerPending
            and not context.editorUi.nativeInput
            and context.editorUi.drawerBuild == nil
            and not context.editorUi.previewPending
            and not context.editorUi.previewRefresh
        then
            return
        end
    end
    error("drawer did not settle")
end
local function control(key, leaf)
    for _, row in ipairs(context.editorUi.drawerControls) do
        if row.field.key == key and (not leaf or row.field.path and row.field.path[#row.field.path] == leaf) then
            return row.object
        end
    end
    error("drawer control not found: " .. key)
end
local function back()
    lvgl.close(context.editorUi.nativeDrawer)
    settleDrawer()
end
-- EdgeTX's picker shares getFieldInfo's indices but shows menu names: sensors
-- carry a two-byte icon, channels and switches are upper case, and a named
-- global variable is "GVn:name". getSourceIndex matches them case-insensitively.
local TELEMETRY_ICON = "\194\147"
local UNREADABLE_SOURCE = 500
local function menuName(index)
    if index == UNREADABLE_SOURCE then
        return "SW1"
    end
    local field = getFieldInfo(index)
    local name = field and field.name
    if not name then
        return nil
    end
    local gvar = string.match(name, "^gvar(%d)$")
    if gvar then
        return "GV" .. gvar .. (gvar == "1" and ":Thr" or "")
    elseif string.match(name, "^ch%d+$") or string.match(name, "^s%l$") then
        return string.upper(name)
    end
    return field.unit and TELEMETRY_ICON .. name or nil
end
getSourceIndex = function(name)
    name = string.lower(string.gsub(name, "^" .. TELEMETRY_ICON, ""))
    for index = 1, UNREADABLE_SOURCE do
        local shown = menuName(index)
        if shown then
            shown = string.lower(string.gsub(shown, "^" .. TELEMETRY_ICON, ""))
            if shown == name or string.match(shown, "^(gv%d):") == name then
                return index
            end
        end
    end
    return nil
end
getSourceName = menuName
CHAR_UP, CHAR_DOWN = string.char(192), string.char(193)
local function action(name, key)
    for _, row in ipairs(context.editorUi.drawerControls) do
        if row.field.action == name and (not key or row.field.key == key) then
            if name == "remove" then
                equal(row.row.properties.title, "", "remove action has no duplicated row label")
                equal(row.object.properties.x, 0, "remove button spans the settings row")
                equal(row.object.properties.w, row.row.properties.w - 8, "remove button uses full row width")
                equal(row.object.properties.textColor, nil, "remove button uses native theme text")
            end
            return row.object
        end
    end
    error("drawer action not found: " .. name)
end
--- Press item `index` (default 1) of list `key`, then pick `choice` in its menu.
local function itemChoice(key, choice, index)
    local found = 0
    for _, row in ipairs(context.editorUi.drawerControls) do
        if row.field.action == "item" and row.field.key == key then
            found = found + 1
            if found == (index or 1) then
                row.object.properties.press()
                break
            end
        end
    end
    settleDrawer()
    local menu = widget.lvglMock.menu()
    for position, value in ipairs(menu.values) do
        if value == choice then
            menu.set(position)
            settleDrawer()
            return menu
        end
    end
    error("item menu has no " .. choice .. ": " .. table.concat(menu.values, ", "))
end
local function open(staleSliding)
    local first = context.document.panels[1] or { col = 0, row = 0, colSpan = 1, rowSpan = 1 }
    local rect = context.grid.rect(context.zone, first, context.document.grid.columns, context.document.grid.rows, 4)
    refresh(EVT_TOUCH_FIRST, { x = rect.x + 50, y = rect.y + 40 })
    widget.tick(149)
    refresh(staleSliding and EVT_TOUCH_SLIDE or nil, staleSliding and { x = rect.x + 50, y = rect.y + 40 } or nil)
    equal(context.editorUi, nil, "short hold must not open editor")
    widget.tick(1)
    refresh(staleSliding and EVT_TOUCH_SLIDE or nil, staleSliding and { x = rect.x + 50, y = rect.y + 40 } or nil)
    assert(context.editorUi, "long-press must open editor")
    settle()
    refresh(EVT_TOUCH_BREAK)
end
local function load(id, theme, zone)
    local savePath = path .. "AEROGRID/layouts/" .. id .. ".yaml"
    os.remove(savePath)
    os.remove(savePath .. ".bak")
    context = widget.createLoaded(
        zone or { x = 0, y = 0, w = 480, h = 272 },
        { Layout = id, Theme = theme or "modern-dark" },
        path
    )
    assert(#context.errors == 0, table.concat(context.errors, "; "))
    widget.pump(context, 10)
end
widget.lvglMock.setAppMode(true)
widget.lvglMock.setFullScreen(false)
load("edit-sparse", "modern-light")
refresh(EVT_TOUCH_LONG, { x = 50, y = 40 })
equal(context.editorUi, nil, "App mode is read-only")
widget.lvglMock.setFullScreen(true)
widget.pump(context, 10)
equal(context.editButton, nil, "fullscreen has no EDIT button")
tap(50, 40)
equal(context.editorUi, nil, "ordinary tap must not open editing")
for _, cancel in ipairs({ EVT_TOUCH_BREAK, EVT_TOUCH_TAP }) do
    refresh(EVT_TOUCH_FIRST, { x = 50, y = 40 })
    refresh(EVT_TOUCH_SLIDE, { x = 250, y = 140 })
    assert(context.editorPress, "sliding must not cancel entry")
    refresh(cancel)
    widget.tick(150)
    refresh()
    equal(context.editorUi, nil, "release and tap still cancel a sliding hold")
end
refresh(EVT_TOUCH_FIRST, { x = 50, y = 40 })
refresh(EVT_TOUCH_SLIDE, { x = 250, y = 140 })
widget.tick(149)
refresh(EVT_TOUCH_SLIDE)
equal(context.editorUi, nil, "sliding hold still requires the full duration")
widget.tick(1)
refresh(EVT_TOUCH_SLIDE, { x = 350, y = 240 })
assert(context.editorUi, "sliding for the hold duration opens editing")
settle()
refresh(EVT_TOUCH_BREAK)
refresh(EVT_VIRTUAL_EXIT)
refresh()
equal(context.editorUi, nil, "unchanged editor closes before the next hold")
refresh(EVT_TOUCH_FIRST, { x = 50, y = 40 })
widget.tick(149)
refresh(EVT_TOUCH_FIRST, { x = 50, y = 40 })
widget.tick(1)
refresh()
equal(context.editorUi, nil, "a new press restarts the hold timer")
refresh(EVT_TOUCH_BREAK)
refresh(EVT_TOUCH_FIRST, { x = 50, y = 40 })
widget.lvglMock.setFullScreen(false)
refresh()
widget.tick(150)
widget.lvglMock.setFullScreen(true)
refresh()
equal(context.editorUi, nil, "leaving fullscreen cancels the pending hold")
refresh(EVT_TOUCH_BREAK)
-- A drag can leave EdgeTX's sliding flag set for the next stationary press.
open(true)
load("edit-sparse")
open()
local entry, instance = context.panels[1], context.panels[1].instance
local state = context.editorUi
local input = assert(state.input, "editor needs an input plane above nested graphics")
equal(input.kind, "box", "input plane is a native touch Window")
equal(input.parent, state.screen, "input uses dashboard-local coordinates")
equal(state.screen.children[#state.screen.children], input, "input plane covers panel and add-tile graphics")
equal(#input.children, 0, "nested graphics cannot change the input coordinate origin")
equal(input.properties.x, 0, "input starts at dashboard left")
equal(input.properties.y, 0, "input starts at dashboard top")
equal(input.properties.w, context.zone.w, "input covers dashboard width")
equal(input.properties.h, context.zone.h, "input covers dashboard height")
equal(input.properties.opacity, 0, "input does not obscure the dashboard")
equal(input.properties.scrollDir, 0, "input cannot scroll away from its hit targets")
equal(state.controls[1].left, nil, "no corner remove control")
equal(state.controls[1].gearBackground, nil, "panels have no settings gear")
equal(state.addRect.x, state.cells[2].rect.x, "+ appears in first free cell")
equal(state.addPanel.background.properties.rounded, context.theme.spacing.radius, "+ uses shared panel radius")
equal(state.addPanel.accent.properties.color, context.theme.color.textMuted, "+ has a theme-gray sidebar")
equal(state.addPanel.column.properties.w, context.theme.spacing.accentWidth, "+ uses shared sidebar clipping")
equal(state.addPanel.column.properties.h, state.addRect.h, "+ sidebar follows panel height")
equal(state.addPanel.topArc.arc.kind, "arc", "+ sidebar follows the top panel corner")
equal(state.addPanel.bottomArc.arc.kind, "arc", "+ sidebar follows the bottom panel corner")
equal(state.addLabel.properties.w, context.themeBuilder.measureText(MIDSIZE, "+"), "+ label fits its glyph")
equal(
    state.addLabel.properties.x,
    math.floor((state.addRect.w - state.addLabel.properties.w) / 2),
    "+ is horizontally centered"
)
equal(
    state.addLabel.properties.y,
    math.floor((state.addRect.h - context.themeBuilder.fontHeight(MIDSIZE)) / 2),
    "+ is vertically centered"
)
equal(#context.panels, 1, "editor reuses live instances")

local function dragOntoAdd(index)
    local from, target = state.controls[index].rect, assert(state.addRect)
    local x, y = from.x + 50, from.y + 40
    refresh(EVT_TOUCH_FIRST, { x = x, y = y })
    refresh(EVT_TOUCH_SLIDE, { x = target.x + 50, y = target.y + 40 })
    refresh(EVT_TOUCH_BREAK)
    local expected = context.editorModule.availablePositions(context.editorSession, 1, 1)[1]
    assert(expected and state.addRect, "moving onto + must leave an add tile in another free cell")
    local expectedRect = context.grid.rect(context.zone, expected, 4, 4, 4)
    equal(state.addRect.x, expectedRect.x, "+ relocates to first free column")
    equal(state.addRect.y, expectedRect.y, "+ relocates to first free row")
    equal(state.addPanel.root.properties.x, expectedRect.x, "visible add tile follows hit target")
    equal(state.addPanel.root.properties.y, expectedRect.y, "visible add tile follows hit target row")
    equal(state.addPanel.root.hidden, false, "add tile remains visible after drag")
    equal(state.addLabel.properties.text, "+", "relocated add tile retains plus glyph")
end
dragOntoAdd(1)
dragOntoAdd(1)

local function resizeCorner(left, top, target)
    local from = state.controls[1].rect
    local x = left and from.x + 8 or from.x + from.w - 8
    local y = top and from.y + 8 or from.y + from.h - 8
    local to = context.grid.rect(context.zone, target, 4, 4, 4)
    refresh(EVT_TOUCH_FIRST, { x = x, y = y })
    assert(state.drag and state.drag.resize, "corner starts resize gesture")
    refresh(EVT_TOUCH_SLIDE, {
        x = (left and to.x or to.x + to.w) + state.drag.offsetX,
        y = (top and to.y or to.y + to.h) + state.drag.offsetY,
    })
    refresh(EVT_TOUCH_BREAK)
    local actual = context.editorSession.draft.panels[1]
    for _, key in ipairs({ "col", "row", "colSpan", "rowSpan" }) do
        equal(actual[key], target[key], "corner resize " .. key)
    end
    equal(entry.instance, instance, "corner resize reuses live instance")
    equal(context.document.panels[1].colSpan, 1, "corner resize preserves committed size")
end
resizeCorner(false, false, { col = 0, row = 0, colSpan = 2, rowSpan = 2 })
-- A drag that starts on the AeroGrid button still resizes the panel under it.
resizeCorner(true, true, { col = 1, row = 1, colSpan = 1, rowSpan = 1 })
resizeCorner(true, false, { col = 0, row = 1, colSpan = 2, rowSpan = 2 })
resizeCorner(false, false, { col = 0, row = 1, colSpan = 2, rowSpan = 1 })
resizeCorner(true, true, { col = 0, row = 0, colSpan = 2, rowSpan = 2 })
resizeCorner(false, false, { col = 0, row = 0, colSpan = 1, rowSpan = 1 })

-- A tap anywhere on a panel opens its settings; a slide does not.
local rect = state.controls[1].rect
local panelX, panelY = rect.x + math.floor(rect.w / 2), rect.y + math.floor(rect.h / 2)
refresh(EVT_TOUCH_FIRST, { x = panelX, y = panelY })
refresh(EVT_TOUCH_SLIDE, { x = panelX - 11, y = panelY })
refresh(EVT_TOUCH_BREAK, { x = 0, y = 0 })
equal(state.mode, "menu", "a slide does not open settings")
-- A press longer than the tap time sends no TAP, and BREAK reports (0, 0).
refresh(EVT_TOUCH_FIRST, { x = panelX, y = panelY })
refresh(EVT_TOUCH_SLIDE, { x = panelX + 4, y = panelY })
refresh(EVT_TOUCH_BREAK, { x = 0, y = 0 })
settleDrawer()
equal(state.mode, "configure", "a panel tap opens settings")
equal(state.drag, nil, "opening settings ends the drag")
equal(state.nativeDrawer.kind, "dialog", "configuration uses native centered dialog")
equal(state.drawerBack, nil, "standard configuration has no custom return button")
equal(state.drawerControls[1].row.properties.y, 4, "first setting starts below native header")
equal(
    state.drawerControls[2].row.properties.y - state.drawerControls[1].row.properties.y,
    20,
    "compact section heading"
)
equal(state.drawerControls[3].row.properties.y - state.drawerControls[2].row.properties.y, 36, "native row spacing")
equal(control("accent").properties.h, 32, "controls use native input height")
for _, field in ipairs(state.drawerFields) do
    assert(string.sub(field.key or "", 1, 2) ~= "__", "geometry is edited by gestures, not settings")
end
equal(control("accent").kind, "choice", "choices use native picker")
equal(control("accent").properties.active(), true, "controls activate after construction")
equal(state.drawerControls[1].kind, "label", "metrics have a section heading")
equal(state.drawerControls[1].object.properties.text, "Metrics", "section uses the collection name")
equal(state.drawerControls[2].object.properties.text, "ALT", "metric row shows its configured label")
equal(state.drawerControls[2].row.properties.title, "", "a metric row has no separate caption")
equal(state.drawerControls[2].object.properties.x, 0, "a metric button spans the row")
equal(
    state.drawerControls[2].object.properties.w,
    state.drawerControls[2].row.properties.w - 8,
    "a metric button uses the full row width"
)
local addMetric = action("append", "metrics")
equal(addMetric.properties.text, "+", "add entry is a plus row")
equal(addMetric.properties.x, 0, "plus spans the full row")
equal(addMetric.properties.w, state.drawerControls[3].row.properties.w - 8, "plus uses full row width")
itemChoice("metrics", "Edit")
control("metrics", "label").properties.set("")
settleDrawer()
back()
local unnamedMetric = state.drawerControls[2].object.properties.text
assert(string.find(unnamedMetric, "Alt", 1, true), "empty metric label falls back to the source summary")
equal(string.find(unnamedMetric, "none", 1, true), nil, "metric summary omits the panel visualization")
itemChoice("metrics", "Edit")
control("metrics", "label").properties.set("ALT")
settleDrawer()
back()
equal(state.drawerControls[2].object.properties.text, "ALT", "custom label takes precedence over source")
action("item", "metrics").properties.press()
equal(control("accent").properties.active(), false, "controls disable while a command is pending")
settleDrawer()
local editChoice = widget.lvglMock.menu()
equal(table.concat(editChoice.values, ","), "Edit,Delete", "a lone item cannot move")
editChoice.set(1)
settleDrawer()
equal(control("metrics", "source").kind, "source", "metric sources use native source selection")
do
    -- Thresholds follow the entry's range, 0 to 100 by default, in tenths.
    local warning = control("metrics", "warning").properties
    local draftEntry = function()
        return context.editorSession.draft.panels[1].config.metrics[1]
    end
    equal(warning.display(warning.get()), "Off", "an unset threshold shows Off")
    equal(warning.get(), -1, "Off sits one step below Range min")
    warning.set(0)
    settleDrawer()
    equal(draftEntry().warning, 0, "one step up from Off is Range min")
    warning.set(1001)
    settleDrawer()
    equal(draftEntry().warning, nil, "stepping past Range max turns the threshold off")
    equal(warning.display(1001), "Off", "a value past Range max shows Off")
    warning.set(800)
    settleDrawer()
    equal(draftEntry().warning, 80, "an in-range threshold is stored")
    equal(control("metrics", "rangeMax").kind, "textEdit", "range bounds use keyboard entry")
    control("metrics", "rangeMax").properties.set("50")
    settleDrawer()
    equal(warning.display(warning.get()), "Off", "a threshold left outside a narrowed range shows Off")
    warning.set(-1)
    settleDrawer()
    equal(draftEntry().warning, nil, "one step below Range min turns the threshold off")
    control("metrics", "rangeMax").properties.set("")
    settleDrawer()
    equal(draftEntry().rangeMax, nil, "clearing a metric bound removes the override")
    equal(control("metrics", "rangeMax").properties.value, "100", "cleared metric bound shows its default")
end
local staleSource = control("metrics", "source")
staleSource.properties.set(999)
settleDrawer()
equal(context.editorSession.draft.panels[1].config.metrics[1].source, "Alt", "unresolved sources preserve draft")
assert(state.statusError, "unresolved source selection reports an error")
staleSource.properties.set(140)
state.nativeDrawer.properties.close()
settleDrawer()
equal(state.drawerListKey, nil, "native Return leaves nested settings one level")
equal(context.editorSession.draft.panels[1].config.metrics[1].source, "RSSI", "pending edits survive Return")
equal(context.document.panels[1].config.metrics[1].source, "Alt", "source edits are isolated")
staleSource.properties.set(106)
equal(state.drawerPending, nil, "dismissed controls cannot change a reopened drawer")
action("append", "metrics").properties.press()
settleDrawer()
equal(#context.editorSession.draft.panels[1].config.metrics, 2, "list entry can be added")
local firstMetric = context.editorSession.draft.panels[1].config.metrics[1]
equal(table.concat(itemChoice("metrics", "Move down").values, ","), "Edit,Move down,Delete", "first item menu")
equal(context.editorSession.draft.panels[1].config.metrics[2], firstMetric, "Move down swaps neighbours")
equal(table.concat(itemChoice("metrics", "Move up", 2).values, ","), "Edit,Move up,Delete", "last item menu")
equal(context.editorSession.draft.panels[1].config.metrics[1], firstMetric, "Move up swaps back")
itemChoice("metrics", "Delete")
equal(#context.editorSession.draft.panels[1].config.metrics, 1, "entry removal is immediate")
itemChoice("metrics", "Edit")
local sourceControl = control("metrics", "source")
local validSource = context.editorSession.draft.panels[1].config.metrics[1].source
sourceControl.properties.set(999)
settleDrawer()
equal(
    context.editorSession.draft.panels[1].config.metrics[1].source,
    validSource,
    "invalid setting leaves draft unchanged"
)
assert(state.statusError, "invalid setting surfaces an error")
local errorIndex
for index, row in ipairs(state.drawerControls) do
    if row.field.path and row.field.path[#row.field.path] == "source" then
        errorIndex = index
        equal(row.errorLabel.hidden, false, "validation feedback appears beside the field")
        assert(row.errorLabel.properties.text ~= "", "validation feedback explains failure")
        equal(
            state.drawerControls[index + 1].row.properties.y,
            row.errorLabel.properties.y + 18,
            "error shifts next row"
        )
    end
end
assert(errorIndex, "source control is shown")
sourceControl.properties.set(getFieldInfo(validSource).id)
settleDrawer()
equal(
    state.drawerControls[errorIndex + 1].row.properties.y - state.drawerControls[errorIndex].row.properties.y,
    36,
    "correcting an error restores compact spacing"
)
local function pickSource(index)
    control("metrics", "source").properties.set(index)
    settleDrawer()
    return context.editorSession.draft.panels[1].config.metrics[1].source
end
equal(pickSource(330), "gvar1", "a named global variable stores its Lua field name, not GV1:Thr")
equal(control("metrics", "source").properties.get(), 330, "a stored global variable reopens on its picker entry")
equal(pickSource(338), "gvar9", "every global variable stores a readable name")
equal(pickSource(305), "sf", "a switch source stores the lower-case name getFieldInfo reads")
equal(pickSource(140), "RSSI", "a sensor stores its label without the menu icon")
equal(control("metrics", "source").properties.get(), 140, "a stored sensor reopens on its picker entry")
equal(pickSource(UNREADABLE_SOURCE), "RSSI", "a source Lua cannot read leaves the draft unchanged")
assert(string.find(state.status, "Lua cannot read source SW1", 1, true), "unreadable source explains why")
local legacy = context.editorSession.draft.panels[1].config.metrics[1]
legacy.source = "GV1"
state.drawerControls[errorIndex].readNative()
equal(control("metrics", "source").properties.get(), 330, "a menu-name source still reopens on its entry")
legacy.source = "RSSI"
pickSource(getFieldInfo(validSource).id)
-- The entry only sets source and label, yet every reading setting is offered.
local entryLabels = {}
for _, row in ipairs(state.drawerControls) do
    if row.field.path then
        entryLabels[#entryLabels + 1] = row.field.label
    end
end
equal(
    table.concat(entryLabels, ","),
    "Label,Source,Unit,Precision,Direction,Range min,Range max,Warning,Critical",
    "metric entries put Label first and preserve the remaining declaration order"
)
local entry = context.editorSession.draft.panels[1].config.metrics[1]
equal(entry.warning, nil, "fixture entry omits warning")
equal(control("metrics", "direction").kind, "choice", "direction uses native picker")
equal(control("metrics", "direction").properties.get(), 1, "omitted direction shows its default")
local warningControl = control("metrics", "warning")
equal(warningControl.kind, "numberEdit", "thresholds use native number entry")
equal(warningControl.properties.get(), -1, "omitted warning sits one step below Range min")
equal(warningControl.properties.display(-1), "Off", "unset warning is labelled")
warningControl.properties.set(225)
settleDrawer()
equal(entry.warning, 22.5, "number entry sets an omitted reading setting")
equal(warningControl.properties.get(), 225, "number entry reflects the new value")
warningControl.properties.set(warningControl.properties.min)
settleDrawer()
equal(entry.warning, nil, "choosing unset removes the reading setting")
control("metrics", "unit").properties.set("m")
settleDrawer()
equal(entry.unit, "m", "text entry sets an omitted reading setting")
control("metrics", "unit").properties.set("")
settleDrawer()
equal(entry.unit, nil, "clearing optional text removes it")
equal(
    control("metrics", "precision").properties.display(control("metrics", "precision").properties.min),
    "Sensor",
    "unset precision follows the sensor"
)
state.nativeDrawer.properties.close()
settleDrawer()
equal(context.document.panels[1].colSpan, 1, "settings do not mutate committed layout")
lvgl.close(state.nativeDrawer)
settleDrawer()
equal(state.mode, "menu", "Return closes drawer first")
assert(context.panels[1].instance ~= instance, "configuration preview rebuilds changed panel")
equal(context.panels[1].settings.metrics[1].source, "RSSI", "preview uses edited nested settings")
equal(context.document.panels[1].config.metrics[1].source, "Alt", "preview leaves committed configuration intact")
instance = context.panels[1].instance
rect = state.controls[1].rect
tap(rect.x + rect.w - 12, rect.y + 12)
settleDrawer()
back()
equal(context.panels[1].instance, instance, "unchanged drawer dismissal preserves panel instance")

local placement = context.editorSession.draft.panels[1]
local oldCol, oldRow = placement.col, placement.row
rect = state.controls[1].rect
refresh(EVT_TOUCH_FIRST, { x = rect.x + rect.w / 2, y = rect.y + 40 })
refresh(EVT_TOUCH_SLIDE, { x = rect.x + rect.w / 2 + 119, y = rect.y + 107 })
refresh(EVT_TOUCH_BREAK)
assert(placement.col ~= oldCol or placement.row ~= oldRow, "drag snaps to a fitting position")
equal(context.document.panels[1].col, 0, "drag does not mutate committed layout")
for _, cell in ipairs(state.cells) do
    equal(cell.background, nil, "no grid guide objects while dragging")
end
local free = assert(state.addRect)
tap(free.x + 50, free.y + 40)
settleDrawer()
equal(state.mode, "menu", "native popup cancellation needs no drawer navigation")
equal(state.nativeDrawer, nil, "catalog is a native selection popup, not a button drawer")
local selection = widget.lvglMock.menu()
equal(selection.title, "Select panel", "+ opens native panel selection")
equal(#selection.values, #state.handlers.editor.CATALOG, "popup offers only catalog labels")
local stateWidget
local oldTextType
for _, item in ipairs(state.handlers.editor.CATALOG) do
    if item.type == "state" then
        stateWidget = item
    elseif item.type == "text" then
        oldTextType = item
    end
end
assert(stateWidget, "state widget remains in the panel catalog")
equal(stateWidget.label, "State", "switch-position widget uses its new name")
assert(not oldTextType, "the old text widget type remains in the panel catalog")
equal(#context.editorSession.draft.panels, 1, "opening or dismissing picker does not add")
for index, item in ipairs(state.handlers.editor.CATALOG) do
    if item.type == "metric" then
        selection.set(index)
        break
    end
end
settleDrawer()
equal(#context.editorSession.draft.panels, 2, "catalog adds panel")
equal(state.mode, "configure", "selecting a panel opens its configuration immediately")
equal(context.editorSession.selected, 2, "new panel is selected for configuration")
selection.set(2)
equal(state.drawerPending, nil, "closed selection callbacks cannot add twice")
equal(#context.panels, 1, "new panel waits for configuration dismissal")
equal(#context.editorSession.draft.panels[2].config.metrics, 0, "a new metric panel starts with no metrics")
action("append", "metrics").properties.press()
settleDrawer()
equal(context.editorSession.draft.panels[2].config.metrics[1].source, nil, "the first metric starts blank")
equal(state.drawerControls[2].object.properties.text, "Metric 1", "blank metric uses its singular schema label")
action("append", "metrics").properties.press()
settleDrawer()
equal(state.drawerControls[3].object.properties.text, "Metric 2", "metric fallback uses its list index")
itemChoice("metrics", "Delete")
equal(state.drawerControls[2].object.properties.text, "Metric 1", "fallback index follows removal")
itemChoice("metrics", "Edit")
control("metrics", "label").properties.set("")
settleDrawer()
back()
equal(state.drawerControls[2].object.properties.text, "Metric 1", "empty label without a source uses metric fallback")
itemChoice("metrics", "Edit")
control("metrics", "label").properties.set("LIVE")
settleDrawer()
back()
equal(#context.panels, 1, "nested drawer return does not rebuild behind main configuration")
back()
assert(not state.previewError, tostring(state.previewError))
equal(#context.panels, 2, "new panel renders on returning to editing")
equal(context.panels[2].instance.label.properties.text, "LIVE", "new panel renders edited metric heading")
equal(state.previews[2].background.hidden, true, "new panel replaces placeholder")
equal(#context.document.panels, 1, "new panel preview does not commit the draft")
dragOntoAdd(2)
rect = state.controls[2].rect
tap(rect.x + rect.w - 12, rect.y + 12)
settleDrawer()
local function removePanel()
    for _, row in ipairs(state.drawerControls) do
        if row.field.action == "remove" then
            action("remove").properties.press()
            settleDrawer()
            return
        end
    end
    error("Remove panel missing")
end
removePanel()
equal(#context.editorSession.draft.panels, 1, "settings removes panel")
equal(state.mode, "menu", "removal returns to dashboard editing")
refresh(EVT_TOUCH_TAP, { x = rect.x + rect.w - 48, y = rect.y + 12 })
equal(#context.editorSession.draft.panels, 1, "duplicate tap is deduplicated")

local savedPath = context.layoutStore.path(path, context.layoutName)
equal(savedPath, path .. "AEROGRID/layouts/edit-sparse.yaml", "Save writes the user layout of the same name")
local save = state.handlers.advanceSave
state.handlers.advanceSave = function()
    return true, false, "simulated SD write failure"
end
exitWith("Save")
assert(state.saving, "save still runs asynchronously")
equal(state.status, "", "saving has no progress text")
equal(state.statusLabel.hidden, true, "saving hides the status overlay")
settleSave()
equal(context.editorUi, state, "save failure keeps draft open")
assert(string.find(state.status, "simulated SD write failure", 1, true), "save error is displayed")
equal(state.statusLabel.hidden, false, "save failures remain visible")
assert(logged("simulated SD write failure"), "caught save errors are logged")
state.handlers.advanceSave = function()
    error("simulated file API exception")
end
exitWith("Save")
equal(state.statusLabel.hidden, true, "retry hides the previous failure while saving")
settleSave()
equal(context.editorUi, state, "file API exception retains draft")
assert(string.find(state.status, "simulated file API exception", 1, true), "file API exception is surfaced")
state.handlers.advanceSave = save
exitWith("Save")
settleSave()
equal(context.editorUi, nil, "Return saves and exits")
for _ = 1, 60 do
    widget.module("main.lua").refresh(context)
end
local file = assert(hostIo.open(savedPath, "r"))
local parsed = assert(context.yaml.parse(file:read("*a")))
file:close()
equal(parsed.panels[1].col, placement.col, "saved placement matches preview")
equal(parsed.panels[1].rowSpan, placement.rowSpan, "saved size matches preview")
assert(not hostIo.open(savedPath .. ".tmp", "r"), "temporary save file was removed")

-- Full grid startup and interactions include host callback costs.
load("edit-full")
open()
state = context.editorUi
equal(state.addRect, nil, "full grid hides + tile")
local firstPanel, secondPanel = context.panels[1], context.panels[2]
local firstRect, secondRect = state.controls[1].rect, state.controls[2].rect
refresh(EVT_TOUCH_FIRST, { x = firstRect.x + 55, y = firstRect.y + 40 })
assert(state.drag.pending, "move candidates are prepared incrementally")
while state.drag.pending do
    refresh()
end
equal(#state.drag.positions, 16, "full grid offers compatible swap positions")
refresh(EVT_TOUCH_SLIDE, { x = secondRect.x + 55, y = secondRect.y + 40 })
refresh(EVT_TOUCH_BREAK)
equal(context.editorSession.draft.panels[1].col, 1, "body drag swaps selected panel on full grid")
equal(context.editorSession.draft.panels[2].col, 0, "body drag moves displaced panel to vacated origin")
equal(firstPanel.instance, context.panels[1].instance, "swap keeps first live instance")
equal(secondPanel.instance, context.panels[2].instance, "swap keeps second live instance")
equal(firstPanel.container.properties.x, secondRect.x, "first live panel follows swap")
equal(secondPanel.container.properties.x, firstRect.x, "second live panel follows swap")
assert(secondPanel.instance.area.frame.reserved, "a panel previewed under the menu button keeps clear of it")
assert(not firstPanel.instance.area.frame.reserved, "a panel previewed away from the menu button uses its corner")
equal(context.document.panels[1].col, 0, "swap leaves committed geometry untouched")
firstRect = state.controls[1].rect
refresh(EVT_TOUCH_FIRST, { x = firstRect.x + 55, y = firstRect.y + 40 })
refresh(EVT_TOUCH_SLIDE, { x = secondPanel.container.properties.x + 55, y = firstRect.y + 40 })
refresh(EVT_TOUCH_BREAK)
equal(context.editorSession.draft.panels[1].col, 0, "reverse drag swaps back")
local blockedRect = state.controls[1].rect
refresh(EVT_TOUCH_FIRST, { x = blockedRect.x + blockedRect.w - 8, y = blockedRect.y + blockedRect.h - 8 })
assert(state.drag and state.drag.resize, "full-grid corner starts resizing")
while state.drag.pending do
    refresh()
end
equal(#state.drag.positions, 1, "occupied cells exclude expanded resize candidates")
refresh(EVT_TOUCH_SLIDE, { x = 470, y = 260 })
refresh(EVT_TOUCH_BREAK)
equal(context.editorSession.draft.panels[1].colSpan, 1, "blocked resize retains width")
equal(context.editorSession.draft.panels[1].rowSpan, 1, "blocked resize retains height")
rect = state.controls[6].rect
tap(rect.x + rect.w - 12, rect.y + 12)
settleDrawer()
equal(state.mode, "configure", "full-grid gear works")
removePanel()
equal(#context.editorSession.draft.panels, 15, "full-grid settings removes only one panel")
assert(state.addRect, "removing panel makes + appear")
equal(state.addPanel.root.properties.x, state.addRect.x, "+ panel moves to newly available cell")
equal(state.addPanel.root.properties.y, state.addRect.y, "+ panel keeps shared geometry")
rect = state.controls[1].rect
refresh(EVT_TOUCH_FIRST, { x = rect.x + 55, y = rect.y + 40 })
refresh(EVT_TOUCH_SLIDE, { x = 170, y = 110 })
refresh(EVT_TOUCH_BREAK)
equal(context.editorSession.draft.panels[1].col, 1, "drag skips occupied destinations")
equal(context.editorSession.draft.panels[1].row, 1, "drag uses free destination")
local swapFirst = context.editorSession.draft.panels[14]
local swapSecond = context.editorSession.draft.panels[15]
local swapFirstCol, swapSecondCol = swapFirst.col, swapSecond.col
context.editorSession.selected = 14
assert(
    state.handlers.editor.move(context.editorSession, swapSecond.col - swapFirst.col, swapSecond.row - swapFirst.row)
)
exitWith("Save")
settleSave()
equal(context.editorUi, nil, "full-grid save exits")
for _ = 1, 60 do
    definition.refresh(context)
end
equal(context.document.panels[14].col, swapSecondCol, "saved layout retains selected swap position")
equal(context.document.panels[15].col, swapFirstCol, "saved layout retains displaced swap position")
open()
refresh(EVT_VIRTUAL_EXIT)

-- Interrupted startup has not changed anything and can be discarded.
for _ = 1, 60 do
    definition.refresh(context)
end
refresh(EVT_VIRTUAL_ENTER)
assert(context.editorUi.buildStage, "key entry starts staged editor")
widget.lvglMock.setFullScreen(false)
refresh()
equal(context.editorUi, nil, "fullscreen exit cancels incomplete startup")
widget.lvglMock.setFullScreen(true)
widget.pump(context, 150)
open()
widget.lvglMock.setFullScreen(false)
refresh()
settleSave()
equal(context.editorUi, nil, "fullscreen exit closes an unchanged editor")
equal(context.editorStash, nil, "an unchanged draft is not kept")

-- A geometry-only save keeps the previewed dashboard instead of reloading it,
-- so no box is built in fullscreen and App mode needs no rebuild.
widget.lvglMock.setFullScreen(false)
load("edit-sparse")
for cycle = 1, 3 do
    local appPage = context.page
    local appInstance = context.panels[1].instance
    widget.lvglMock.setFullScreen(true)
    open()
    local placement = context.editorSession.draft.panels[1]
    local targetCol = placement.col == 0 and 1 or 0
    assert(context.editorUi.handlers.editor.move(context.editorSession, targetCol - placement.col, 0))
    exitWith("Save")
    settleSave()
    equal(context.editorUi, nil, "geometry save exits the editor")
    equal(context.reloadState, nil, "geometry save keeps the previewed dashboard")
    equal(context.page, appPage, "geometry save does not rebuild the page")
    equal(context.panels[1].instance, appInstance, "geometry save keeps live panel instances")
    equal(context.document.panels[1].col, targetCol, "geometry save adopts the saved layout")
    equal(context.panels[1].placement, context.document.panels[1], "panel placement follows saved layout")
    widget.lvglMock.setFullScreen(false)
    refresh()
    equal(context.reloadState, nil, "App exit after geometry save needs no rebuild")
    widget.pump(context, 20)
    equal(context.page, appPage, "App page is kept")
    equal(context.page.builtFullscreen, false, "kept App page remains touch-transparent")
    equal(context.editorUi, nil, "App exit does not reopen the editor")
end
widget.lvglMock.setFullScreen(false)
local reloaded = widget.createLoaded(
    { x = 0, y = 0, w = 480, h = 272 },
    { Layout = "edit-sparse", Theme = "modern-dark" },
    path
)
equal(reloaded.document.panels[1].col, context.document.panels[1].col, "adopted geometry matches the saved file")

-- A panel moved into the menu-button corner in fullscreen, where nothing is
-- reserved, must lay out around the button once App mode returns.
local function labelLayout(target)
    local found = {}
    local function walk(object, path)
        for index, child in ipairs(object.children) do
            if not child.invalid and not child.hidden then
                local key = path .. "/" .. index
                if child.kind == "label" then
                    found[#found + 1] = key
                        .. "="
                        .. tostring(child.properties.text)
                        .. "@"
                        .. tostring(child.properties.x)
                        .. ","
                        .. tostring(child.properties.y)
                end
                walk(child, key)
            end
        end
    end
    for _, entry in ipairs(target.panels) do
        walk(entry.container, entry.placement.id)
    end
    table.sort(found)
    return table.concat(found, "\n")
end
widget.lvglMock.setFullScreen(false)
load("edit-pair")
assert(context.reserved, "App mode reserves the menu button corner")
widget.lvglMock.setFullScreen(true)
open()
context.editorSession.selected = 2
assert(context.editorUi.handlers.editor.move(context.editorSession, -1, 0))
equal(context.editorSession.draft.panels[2].col, 0, "second panel moves into the corner")
exitWith("Save")
settleSave()
widget.lvglMock.setFullScreen(false)
widget.pump(context, 40)
assert(context.reserved, "App return reserves the menu button corner")
local fresh = widget.createLoaded(
    { x = 0, y = 0, w = 480, h = 272 },
    { Layout = "edit-pair", Theme = "modern-dark" },
    path
)
widget.pump(fresh, 10)
equal(labelLayout(context), labelLayout(fresh), "corner panel moved in fullscreen reserves the menu button")

-- A preview that built a panel in fullscreen rebuilds only that panel for App
-- mode; the rest of the dashboard stays on screen.
widget.lvglMock.setFullScreen(false)
load("edit-pair")
local appPage = context.page
local appRoot = context.root
local untouchedInstance = context.panels[2].instance
widget.lvglMock.setFullScreen(true)
open()
context.editorSession.selected = 1
assert(context.editorModule.setPath(context.editorSession, "metrics", { 1, "label" }, "NEW"))
context.editorUi.previewPending = true
settleDrawer()
exitWith("Save")
settleSave()
equal(context.reloadState, nil, "content save keeps the previewed dashboard")
equal(context.page, appPage, "content save does not reload in fullscreen")
equal(context.panels[1].instance.label.properties.text, "NEW", "content save keeps the edited preview")
equal(context.panels[1].builtFullscreen, true, "edited preview is marked as built in fullscreen")
local previewInstance = context.panels[1].instance
local previewContainer = context.panels[1].container
widget.lvglMock.setFullScreen(false)
for _ = 1, 40 do
    widget.pump(context, 1)
    local oldVisible = not previewContainer.hidden and not previewInstance.label.invalid
    local replacement = context.panels[1]
    local newVisible = replacement
        and replacement.instance ~= previewInstance
        and not replacement.container.hidden
        and not replacement.instance.label.invalid
    assert(oldVisible or newVisible, "a fullscreen-built panel stays visible until its App replacement is ready")
end
equal(context.reloadState, nil, "App exit does not reload the dashboard")
equal(context.page, appPage, "App exit keeps the page")
equal(context.root, appRoot, "App exit keeps the root")
equal(appPage.cleared, false, "App exit does not clear the page")
equal(context.panels[2].instance, untouchedInstance, "App exit keeps panels built in App mode")
assert(context.panels[1].instance ~= previewInstance, "fullscreen-built panel is rebuilt")
equal(context.panels[1].builtFullscreen, nil, "rebuilt panel is App-built")
equal(context.panels[1].container.builtFullscreen, false, "rebuilt panel container is touch-transparent")
equal(context.panels[1].instance.label.builtFullscreen, false, "rebuilt panel contents are touch-transparent")
equal(context.panels[1].instance.label.properties.text, "NEW", "App rebuild retains the saved content")
equal(context.panels[1].placement, context.document.panels[1], "rebuilt panel keeps its order")
equal(context.appRebuild, nil, "App rebuild completes")
equal(context.editorUi, nil, "App rebuild does not reopen the editor")

-- A dismissed native dialog is registered under a disposable host, so closing
-- it retires the wrapper without a host-wide App reload.
widget.lvglMock.setFullScreen(false)
load("edit-sparse")
appPage = context.page
widget.lvglMock.setFullScreen(true)
open()
state = context.editorUi
context.editorDrawerModule.open(context, state, "configure")
settleDrawer()
local dismissedDialog = state.nativeDrawer
assert(dismissedDialog.registeredParent, "configuration dialog is registered under its host")
lvgl.close(dismissedDialog)
settleDrawer()
equal(dismissedDialog.invalid, true, "closed native dialog wrapper is unregistered")
equal(state.nativeDrawerHost, nil, "dialog host is released")
equal(context.nativeDialogsCreated, nil, "hosted dialogs need no host-wide reload")
exitWith("Save")
settleSave()
widget.lvglMock.setFullScreen(false)
widget.pump(context, 150)
equal(context.page, appPage, "dialog retirement keeps the App page")
equal(appPage.parent.hostRetired, nil, "dialog retirement avoids a host-wide clear")
equal(context.editorUi, nil, "dialog retirement preserves clean editor exit")

-- Unequal panels exchange order within their combined space, not origins.
for _, vertical in ipairs({ true, false }) do
    widget.lvglMock.setFullScreen(true)
    load(vertical and "edit-vertical-swap" or "edit-horizontal-swap")
    open()
    state = context.editorUi
    local originalFirst, originalSecond = context.panels[1].instance, context.panels[2].instance
    local from = state.controls[1].rect
    local target = assert(context.grid.rect(context.zone, {
        col = vertical and 0 or 1,
        row = vertical and 2 or 0,
        colSpan = 2,
        rowSpan = 1,
    }, 4, 4, 4))
    refresh(EVT_TOUCH_FIRST, { x = from.x + 55, y = from.y + 40 })
    refresh(EVT_TOUCH_SLIDE, { x = target.x + 55, y = target.y + 40 })
    refresh(EVT_TOUCH_BREAK)
    local first, second, neighbour = table.unpack(context.editorSession.draft.panels)
    equal(first.col, vertical and 0 or 1, "horizontal reorder accounts for neighbour width")
    equal(first.row, vertical and 2 or 0, "vertical reorder accounts for neighbour height")
    equal(second.col, 0, "displaced panel starts at combined-space left edge")
    equal(second.row, 0, "displaced panel starts at combined-space top edge")
    equal(neighbour.col, vertical and 0 or 3, "reorder leaves unrelated column unchanged")
    equal(neighbour.row, vertical and 3 or 0, "reorder leaves unrelated row unchanged")
    equal(context.panels[1].instance, originalFirst, "directional reorder retains selected instance")
    equal(context.panels[2].instance, originalSecond, "directional reorder retains displaced instance")
    equal(context.panels[1].container.properties.y, target.y, "selected preview uses reordered geometry")
    equal(context.panels[2].container.properties.x, 0, "displaced preview moves to combined-space origin")
    exitWith("Save")
    settleSave()
    for _ = 1, 70 do
        refresh()
    end
    equal(context.document.panels[1].col, vertical and 0 or 1, "horizontal reordered position persists")
    equal(context.document.panels[1].row, vertical and 2 or 0, "vertical reordered position persists")
    equal(context.document.panels[2].rowSpan, vertical and 2 or 1, "displaced span persists unchanged")
end

-- A small panel and empty neighbouring cell can trade rows/columns with a larger panel.
for _, vertical in ipairs({ true, false }) do
    for offset = 0, 1 do
        local id = "edit-empty-swap-" .. (vertical and "vertical" or "horizontal") .. offset
        write(
            id,
            table.concat({
                "version: 1\ngrid:\n  columns: 4\n  rows: 4\npanels:",
                string.format(
                    "  - id: small\n    type: metric\n    col: %d\n    row: %d\n    colSpan: 1\n    rowSpan: 1\n    config:\n      visual: none",
                    vertical and offset or 0,
                    vertical and 0 or offset
                ),
                string.format(
                    "  - id: large\n    type: metric\n    col: %d\n    row: %d\n    colSpan: 2\n    rowSpan: 2\n    config:\n      visual: none",
                    vertical and 0 or 1,
                    vertical and 1 or 0
                ),
            }, "\n")
        )
        load(id)
        open()
        state = context.editorUi
        local smallInstance, largeInstance = context.panels[1].instance, context.panels[2].instance
        local from = state.controls[1].rect
        local target = assert(context.grid.rect(context.zone, {
            col = vertical and offset or 2,
            row = vertical and 2 or offset,
            colSpan = 1,
            rowSpan = 1,
        }, 4, 4, 4))
        refresh(EVT_TOUCH_FIRST, { x = from.x + 55, y = from.y + 40 })
        refresh(EVT_TOUCH_SLIDE, { x = target.x + 55, y = target.y + 40 })
        refresh(EVT_TOUCH_BREAK)
        equal(context.editorSession.draft.panels[1].col, vertical and offset or 2, "small panel reorders horizontally")
        equal(context.editorSession.draft.panels[1].row, vertical and 2 or offset, "small panel reorders vertically")
        equal(context.editorSession.draft.panels[2].col, 0, "large panel occupies vacated column plus empty space")
        equal(context.editorSession.draft.panels[2].row, 0, "large panel occupies vacated row plus empty space")
        equal(context.panels[1].instance, smallInstance, "small instance survives empty-space reorder")
        equal(context.panels[2].instance, largeInstance, "large instance survives empty-space reorder")
        equal(context.panels[1].container.properties.x, target.x, "small preview follows new origin")
        equal(context.panels[1].container.properties.y, target.y, "small preview follows new row")
        equal(context.panels[2].container.properties.x, 0, "large preview occupies empty adjacent column")
        equal(context.panels[2].container.properties.y, 0, "large preview occupies empty adjacent row")
        exitWith("Save")
        settleSave()
        for _ = 1, 70 do
            refresh()
        end
        equal(context.document.panels[2].col, 0, "large reordered column persists")
        equal(context.document.panels[2].row, 0, "large reordered row persists")
        equal(context.document.panels[1].col, vertical and offset or 2, "small reordered column persists")
        equal(context.document.panels[1].row, vertical and 2 or offset, "small reordered row persists")
    end
end

-- Repeated content previews reuse containers and can be discarded without saving.
widget.lvglMock.setFullScreen(true)
load("edit-sparse")
open()
local container = context.panels[1].container
for index = 1, 5 do
    state = context.editorUi
    rect = state.controls[1].rect
    tap(rect.x + rect.w - 12, rect.y + 12)
    settleDrawer()
    itemChoice("metrics", "Edit")
    control("metrics", "label").properties.set("LIVE" .. index)
    settleDrawer()
    back()
    back()
    equal(context.panels[1].container, container, "successive previews reuse the retired container")
    equal(context.panels[1].instance.label.properties.text, "LIVE" .. index, "edited heading is drawn immediately")
    refresh()
    equal(context.panels[1].failed, nil, "reused container survives deferred cleanup")
end
local rejectedPrecision, precisionError =
    context.editorModule.setPath(context.editorSession, "metrics", { 1, "precision" }, 4)
equal(rejectedPrecision, false, "declared entry fields are validated when written")
assert(precisionError, "rejected entry field explains why")
-- Written past setPath, which would refuse it, as a hand-edited layout can.
context.editorSession.draft.panels[1].config.metrics[1].direction = "up"
context.editorUi.previewPending = true
settleDrawer()
assert(context.editorUi.previewError, "invalid settings report a preview failure")
equal(context.editorUi.statusLabel.hidden, false, "preview failure is visible in editing")
local previewLog = assert(logged(context.editorUi.previewError), "caught preview validation is logged")
assert(string.find(previewLog, "[AeroGrid] ERROR layout=edit-sparse model=", 1, true), "log includes host identity")
assert(string.find(previewLog, "editor preview panel=m1 type=metric", 1, true), "log names operation and panel")
local logCount, retainedErrors = #errorLogs, #context.errors
for _ = 1, 100 do
    context.editorUi.handlers.logError("preview", context.editorUi.previewError)
end
equal(#errorLogs, logCount, "repeated per-frame errors are deduplicated")
equal(#context.errors, retainedErrors, "editor logging does not add permanent dashboard errors")
for index = 1, 70 do
    context.editorUi.handlers.logError("test", "distinct error " .. index)
end
equal(#context.errorLog.order, 64, "deduplication history is bounded")
local remembered = 0
for _ in pairs(context.errorLog.messages) do
    remembered = remembered + 1
end
equal(remembered, 64, "evicted messages do not accumulate in the lookup")
context.editorUi.handlers.logError("preview", context.editorUi.previewError)
equal(#errorLogs, logCount + 71, "evicted errors can be reported again")
equal(widget.lvglMock.message().title, "Panel preview failed", "preview failures open a native error dialog")
equal(widget.lvglMock.message().details, context.editorUi.previewError, "error details retain the entire explanation")
equal(
    context.editorUi.statusLabel.properties.text,
    "Panel preview failed; see error details.",
    "the bottom status line does not wrap the full error below the screen"
)
equal(#context.panels, 0, "failed preview does not leave a second or stale live instance")
assert(context.editorModule.setPath(context.editorSession, "metrics", { 1, "direction" }, "auto"))
context.editorUi.previewPending = true
settleDrawer()
equal(context.editorUi.previewError, nil, "corrected settings clear the preview failure")
equal(context.editorUi.statusLabel.hidden, true, "corrected preview hides its old error")
equal(context.panels[1].container, container, "corrected preview reuses the retired container")
context.editorUi.handlers.close(false)
equal(context.reloadState, nil, "discarding content previews does not reload the dashboard")
assert(context.editorRestore, "discarding content previews queues selective restoration")
for _ = 1, 70 do
    refresh()
end
equal(context.panels[1].instance.label.properties.text, "ALT", "discard restores original panel contents")
equal(context.document.panels[1].config.metrics[1].label, "ALT", "previews never mutate committed layout")
assert(not hostIo.open(path .. "AEROGRID/layouts/edit-sparse.yaml", "r"), "discard does not write a layout")

-- A newly added identity panel can select either picture mode without treating
-- the editor's default label as a custom heading.
for _, presentation in ipairs({ "image", "both" }) do
    load("edit-sparse")
    open()
    assert(context.editorModule.add(context.editorSession, "model-identity"))
    local index = context.editorSession.selected
    equal(context.editorSession.draft.panels[index].config.label, "MODEL", "new identity has the fallback label")
    context.editorUi.previewPending = true
    settleDrawer()
    local identityRect = context.editorUi.controls[index].rect
    tap(identityRect.x + identityRect.w - 12, identityRect.y + 12)
    settleDrawer()
    local show = control("presentation")
    equal(show.kind, "choice", "identity presentation uses the native choice control")
    show.properties.set(presentation == "image" and 3 or 4)
    settleDrawer()
    back()
    equal(context.editorUi.previewError, nil, "picture mode previews with the default label")
    equal(
        context.editorSession.draft.panels[index].config.presentation,
        presentation,
        "native selection updates the draft"
    )
    local valid, errors = context.editorModule.validate(context.editorSession)
    assert(valid, table.concat(errors, "; "))
    local found
    for _, entry in ipairs(context.panels) do
        if entry.placement.id == context.editorSession.draft.panels[index].id then
            found = entry
        end
    end
    assert(found and not found.failed, "identity picture selection builds a live preview")
    tap(identityRect.x + identityRect.w - 12, identityRect.y + 12)
    settleDrawer()
    control("label").properties.set("CUSTOM")
    settleDrawer()
    back()
    assert(
        string.find(context.editorUi.previewError, "label is not drawn", 1, true),
        "custom heading is still rejected"
    )
    equal(widget.lvglMock.message().details, context.editorUi.previewError, "custom heading conflict is fully readable")
    context.editorUi.handlers.close(false)
    widget.pump(context, 70)
end

write(
    "edit-metric-labels",
    [[version: 3
grid:
  columns: 4
  rows: 4
panels:
  - id: metrics
    type: metric
    col: 0
    row: 0
    colSpan: 2
    rowSpan: 2
    config:
      metrics:
        - label: ""
          source: ""
        - label: ""
          source: Alt
        - label: CUSTOM
          source: RSSI
]]
)
load("edit-metric-labels")
open()
state = context.editorUi
rect = state.controls[1].rect
tap(rect.x + rect.w - 12, rect.y + 12)
settleDrawer()
for index, label in ipairs({ "Metric 1", "Alt", "CUSTOM" }) do
    local text = state.drawerControls[index + 1].object.properties.text
    assert(text == label or label == "Alt" and string.find(text, label, 1, true), "stored metric label precedence")
end
back()
exitWith()

-- State entries drill into ordered conditions, without reorder controls.
write(
    "edit-state",
    [[version: 1
grid:
  columns: 4
  rows: 4
panels:
  - id: labels
    type: state
    col: 0
    row: 0
    colSpan: 2
    rowSpan: 2
    config:
      entries:
        - label: MODE
          states:
            - switch: SA^
              text: CRUISE
            - switch: SAv
              text: LAND
]]
)
load("edit-state")
open()
state = context.editorUi
rect = state.controls[1].rect
tap(rect.x + rect.w - 12, rect.y + 12)
settleDrawer()
equal(state.drawerControls[1].object.properties.text, "Entries", "state entries have a section heading")
equal(state.drawerControls[2].object.properties.text, "MODE", "state row uses its label")
equal(action("append", "entries").properties.text, "+", "entry list uses plus row")
itemChoice("entries", "Edit")
control("entries", "label").properties.set("")
settleDrawer()
back()
equal(
    state.drawerControls[2].object.properties.text,
    "SA" .. CHAR_UP .. ": CRUISE / SA" .. CHAR_DOWN .. ": LAND",
    "unnamed entry summarizes its conditions in order with firmware switch glyphs"
)
itemChoice("entries", "Edit")
control("entries", "label").properties.set("FLIGHT")
settleDrawer()
equal(#state.drawerControls, 5, "entry has label, states, two conditions, and add")
equal(state.drawerControls[1].field.label, "Label", "state entry puts Label first")
equal(state.drawerControls[2].field.label, "States", "state entry preserves the following list section")
equal(
    state.drawerControls[3].object.properties.text,
    "SA" .. CHAR_UP .. ": CRUISE (normal)",
    "condition row summarizes its switch, text, and background"
)
equal(
    state.drawerControls[4].object.properties.text,
    "SA" .. CHAR_DOWN .. ": LAND (normal)",
    "condition rows follow their evaluation order"
)
itemChoice("entries", "Edit")
equal(#state.drawerItemPath, 3, "condition adds one drawer level")
equal(#state.drawerControls, 3, "condition has When, Text, and Background")
equal(string.match(state.nativeDrawer.properties.title, " / .*$"), " / Entry 1 / State 1", "titles name list items")
equal(state.drawerControls[1].field.label, "When", "state condition keeps When first without a Label field")
equal(state.drawerControls[2].field.label, "Text", "state condition keeps Text second")
equal(state.drawerControls[3].field.label, "Background", "state condition keeps Background third")
equal(control("entries", "switch").kind, "switch", "When uses the native switch picker")
equal(
    control("entries", "switch").properties.get(),
    getSwitchIndex("SA" .. CHAR_UP),
    "stored notation resolves to native picker index"
)
equal(control("entries", "background").properties.get(), 1, "omitted background shows normal")
control("entries", "switch").properties.set(getSwitchIndex("SA-"))
settleDrawer()
control("entries", "text").properties.set("HOVER")
settleDrawer()
control("entries", "background").properties.set(2)
settleDrawer()
back()
equal(#state.drawerItemPath, 1, "Return from condition goes to its entry")
equal(action("item", "entries").properties.text, "SA-: HOVER (active)", "condition summary updates")
action("append", "entries").properties.press()
settleDrawer()
local editedEntries = context.editorSession.draft.panels[1].config.entries
equal(#editedEntries[1].states, 3, "new condition appends")
equal(editedEntries[1].states[2].text, "LAND", "append preserves existing order")
equal(editedEntries[1].states[3].switch, nil, "new condition starts without a switch")
equal(action("append", "entries").properties.active(), false, "three-condition limit disables add")
itemChoice("entries", "Delete")
equal(#state.drawerItemPath, 1, "removing a condition returns to its entry")
equal(#editedEntries[1].states, 2, "condition removal preserves remaining order")
equal(editedEntries[1].states[1].text, "LAND", "next condition becomes first")
equal(action("append", "entries").properties.active(), true, "condition removal re-enables add")
back()
equal(state.drawerControls[2].object.properties.text, "FLIGHT", "parent shows edited text label")
equal(state.drawerItemPath, nil, "entry Return goes to widget settings")
for _ = 1, 2 do
    action("append", "entries").properties.press()
    settleDrawer()
end
equal(#editedEntries, 3, "plus adds entries")
equal(action("append", "entries").properties.active(), false, "plus disables at the entry limit")
itemChoice("entries", "Delete")
equal(#editedEntries, 2, "entry removal returns to widget summary")
equal(action("append", "entries").properties.active(), true, "removal re-enables plus")
itemChoice("entries", "Edit")
itemChoice("entries", "Edit")
control("entries", "switch").properties.set(getSwitchIndex("!L04"))
settleDrawer()
equal(control("entries", "switch").properties.get(), -getSwitchIndex("L04"), "negated selection stays selected")
control("entries", "text").properties.set("SAVED")
settleDrawer()
control("entries", "background").properties.set(4)
back()
equal(editedEntries[1].states[1].background, "critical", "Return commits queued nested choice edits")
back()
back()
exitWith("Save")
settleSave()
for _ = 1, 70 do
    refresh()
end
local stateSaved = assert(hostIo.open(path .. "AEROGRID/layouts/edit-state.yaml", "r"))
local stateDocument = assert(context.yaml.parse(stateSaved:read("*a")))
stateSaved:close()
equal(stateDocument.panels[1].config.entries[1].states[1].text, "SAVED", "nested condition text persists")
equal(stateDocument.panels[1].config.entries[1].states[1].background, "critical", "nested background persists")
equal(stateDocument.panels[1].config.entries[1].states[1].switch, "!L04", "negated condition persists")
context = widget.createLoaded(nil, { Layout = "edit-state", Theme = "modern-dark" }, path)
equal(context.document.panels[1].config.entries[1].states[1].background, "critical", "saved nested settings reload")
equal(context.document.panels[1].config.entries[1].states[1].switch, "!L04", "negated condition reloads")
equal(
    widget.module("lib/settings_ui.lua").switchSummary("!L04"),
    "!L04",
    "negated condition summary preserves inversion"
)

-- A new State panel and its first entry and condition all start blank.
load("edit-state")
open()
state = context.editorUi
local stateFree = assert(state.addRect)
tap(stateFree.x + 50, stateFree.y + 40)
settleDrawer()
local stateSelection = widget.lvglMock.menu()
for index, item in ipairs(state.handlers.editor.CATALOG) do
    if item.type == "state" then
        stateSelection.set(index)
        break
    end
end
settleDrawer()
local blankStateIndex = context.editorSession.selected
local blankStateId = context.editorSession.draft.panels[blankStateIndex].id
equal(#context.editorSession.draft.panels[blankStateIndex].config.entries, 0, "new State panel has no entries")
action("append", "entries").properties.press()
settleDrawer()
equal(action("item", "entries").properties.text, "Entry 1", "an empty entry uses its list position")
itemChoice("entries", "Edit")
action("append", "entries").properties.press()
settleDrawer()
equal(action("item", "entries").properties.text, "State 1", "a blank state uses its list position")
itemChoice("entries", "Edit")
equal(control("entries", "switch").properties.get(), 0, "blank state has no selected switch")
control("entries", "text").properties.set("CUSTOM")
settleDrawer()
back()
equal(action("item", "entries").properties.text, "State 1", "text alone does not select a switch")
itemChoice("entries", "Delete")
equal(#context.editorSession.draft.panels[blankStateIndex].config.entries[1].states, 0, "last state can be removed")
back()
itemChoice("entries", "Delete")
equal(#context.editorSession.draft.panels[blankStateIndex].config.entries, 0, "last entry can be removed")
back()
assert(not state.previewError, tostring(state.previewError))
local blankStateInstance = assert(widget.instanceOf(context, blankStateId))
equal(blankStateInstance.text, "--", "empty State preview shows no mapped reading")
exitWith("Save")
settleSave()
context = widget.createLoaded(nil, { Layout = "edit-state", Theme = "modern-dark" }, path)
equal(#context.document.panels[blankStateIndex].config.entries, 0, "empty State panel survives saving and reloading")

-- Exit menu: Discard, Save As with a suggested name, overwrite confirmation.
local function changeFirstLabel(text)
    assert(context.editorModule.setPath(context.editorSession, "metrics", { 1, "label" }, text))
end
local function savedLabel(name)
    local file = hostIo.open(path .. "AEROGRID/layouts/" .. name .. ".yaml", "r")
    if not file then
        return nil
    end
    local parsed = assert(context.yaml.parse(file:read("*a")))
    file:close()
    return parsed.panels[1].config.metrics[1].label
end
widget.lvglMock.setFullScreen(true)
load("edit-sparse")
open()
changeFirstLabel("GONE")
refresh(EVT_VIRTUAL_EXIT)
local exitMenu = widget.lvglMock.menu()
equal(table.concat(exitMenu.values, "|"), "Save|Save as...|Discard changes", "exit menu offers three actions")
equal(context.editorUi.mode, "menu", "RTN on the exit menu keeps editing")
exitWith("Discard changes")
equal(context.editorUi, nil, "Discard leaves the editor")
equal(savedLabel("edit-sparse"), nil, "Discard writes nothing")
for _ = 1, 70 do
    refresh()
end
equal(context.document.panels[1].config.metrics[1].label, "ALT", "Discard keeps the committed layout")

os.remove(path .. "AEROGRID/layouts/" .. model.getInfo().name .. "1.yaml")
open()
changeFirstLabel("COPY")
context.editorUi.previewPending = true
settleDrawer()
local saveAsPage, saveAsServices = context.page, context.serviceRuntime
exitWith("Save as...")
state = context.editorUi
equal(state.mode, "name", "Save As asks for a name")
local nameEdit, nameButton
for _, child in ipairs(state.nativeDrawer.children) do
    if child.kind == "textEdit" then
        nameEdit = child
    elseif child.kind == "button" then
        nameButton = child
    end
end
local suggested = string.gsub(model.getInfo().name, "[^%w_-]+", "-") .. "-L1"
equal(nameEdit.properties.value, suggested, "Save As suggests the model name and a free -L number")
lvgl.close(state.nativeDrawer)
refresh()
equal(widget.lvglMock.menu().title, "Unsaved changes", "RTN on the name returns to the exit menu")
exitWith("Save as...")
state = context.editorUi
for _, child in ipairs(state.nativeDrawer.children) do
    if child.kind == "textEdit" then
        nameEdit = child
    elseif child.kind == "button" then
        nameButton = child
    end
end
nameEdit.properties.set("Empty")
nameButton.properties.press()
refresh()
equal(context.editorUi.mode, "name", "a reserved name is refused")
local refused
for _, child in ipairs(context.editorUi.nativeDrawer.children) do
    if child.kind == "label" and child.properties.text ~= "" then
        refused = child.properties.text
    end
end
assert(refused and string.find(refused, "reserved", 1, true), "the refusal is explained")
for _, child in ipairs(context.editorUi.nativeDrawer.children) do
    if child.kind == "textEdit" then
        nameEdit = child
    elseif child.kind == "button" then
        nameButton = child
    end
end
nameEdit.properties.set("Copy_1")
nameButton.properties.press()
refresh()
settleSave()
equal(context.editorUi, nil, "Save As leaves the editor")
equal(savedLabel("Copy_1"), "COPY", "Save As writes the draft under the new name")
equal(savedLabel("edit-sparse"), nil, "Save As leaves this dashboard's layout alone")
local note = widget.lvglMock.message()
equal(note.title, "Saved as Copy_1", "Save As reports the saved name")
assert(string.find(note.message, "Restart the radio", 1, true), "Save As explains the restart")
for _ = 1, 70 do
    refresh()
end
equal(context.document.panels[1].config.metrics[1].label, "ALT", "this dashboard keeps its committed layout")
equal(context.layoutName, "edit-sparse", "this dashboard keeps its layout name")
equal(context.page, saveAsPage, "Save As restores the committed content without reloading the dashboard")
equal(context.serviceRuntime, saveAsServices, "Save As preserves live services")

open()
changeFirstLabel("AGAIN")
exitWith("Save as...")
state = context.editorUi
for _, child in ipairs(state.nativeDrawer.children) do
    if child.kind == "textEdit" then
        nameEdit = child
    elseif child.kind == "button" then
        nameButton = child
    end
end
nameEdit.properties.set("Copy_1")
nameButton.properties.press()
refresh()
local overwrite = widget.lvglMock.confirm()
equal(overwrite.title, "Overwrite Copy_1?", "an existing name asks before replacing")
equal(context.editorUi.mode, "name", "Back keeps the name dialog")
overwrite.confirm()
refresh()
settleSave()
equal(savedLabel("Copy_1"), "AGAIN", "Overwrite replaces the existing layout")

-- Empty is never written: Save is not offered, and Save As names the copy.
write("Empty", "version: 1\ngrid:\n  columns: 4\n  rows: 4\npanels: {}\n")
load("Empty")
equal(#context.document.panels, 0, "Empty starts blank")
open()
local addTile = assert(context.editorUi.addRect)
tap(addTile.x + 50, addTile.y + 40)
settleDrawer()
for index, item in ipairs(context.editorUi.handlers.editor.CATALOG) do
    if item.type == "metric" then
        widget.lvglMock.menu().set(index)
        break
    end
end
settleDrawer()
back()
refresh(EVT_VIRTUAL_EXIT)
equal(table.concat(widget.lvglMock.menu().values, "|"), "Save as...|Discard changes", "Empty offers no Save")
exitWith("Discard changes")
assert(not hostIo.open(path .. "AEROGRID/layouts/Empty.yaml", "r"), "Empty is never written")

-- Leaving fullscreen neither saves nor discards; the draft resumes on return.
load("edit-sparse")
os.remove(path .. "AEROGRID/layouts/edit-sparse.yaml")
widget.lvglMock.setFullScreen(true)
open()
changeFirstLabel("KEPT")
local stashed = context.editorSession
widget.lvglMock.setFullScreen(false)
refresh()
equal(context.editorUi, nil, "App mode shows no editor")
equal(context.editorStash, stashed, "the changed draft is kept")
equal(savedLabel("edit-sparse"), nil, "leaving fullscreen does not save")
widget.pump(context, 80)
equal(context.panels[1].instance.label.properties.text, "ALT", "App mode shows the committed layout")
widget.lvglMock.setFullScreen(true)
settle()
equal(context.editorSession, stashed, "returning to fullscreen resumes the draft")
settleDrawer()
equal(context.panels[1].instance.label.properties.text, "KEPT", "the resumed draft is previewed")
exitWith("Save")
settleSave()
equal(savedLabel("edit-sparse"), "KEPT", "the resumed draft saves")

widget.lvglMock.setFullScreen(true)
lvgl.UI_ELEMENT_HEIGHT = 48
load("Default")
open()
for index = 1, #context.editorSession.draft.panels do
    rect = context.editorUi.controls[index].rect
    tap(rect.x + rect.w - 12, rect.y + 12)
    settleDrawer()
    equal(context.editorUi.mode, "configure", "aircraft panel settings open")
    equal(
        context.editorUi.drawerControls[2].row.properties.y - context.editorUi.drawerControls[1].row.properties.y,
        context.editorUi.drawerControls[1].field.type == "section" and 30 or 54,
        "row spacing follows scaled native control height"
    )
    local panelType = context.editorSession.draft.panels[index].type
    if panelType == "flight-mode" then
        control("showIndex").properties.set(1)
        settleDrawer()
        control("showIndex").properties.set(0)
        settleDrawer()
    elseif panelType == "flight-timer" then
        equal(control("timer").kind, "timer", "model timer uses native timer selection")
        equal(control("label").kind, "textEdit", "labels use the native keyboard")
        equal(type(control("label").properties.value), "string", "native text entry starts with a string")
        control("label").properties.set("Elapsed")
        settleDrawer()
        equal(context.editorSession.draft.panels[index].config.label, "Elapsed", "native text updates draft")
        equal(control("label").properties.value, "Elapsed", "text input reflects accepted draft value")
    elseif panelType == "flight-counter" then
        control("label").properties.set("Trips")
        settleDrawer()
        for _, row in ipairs(context.editorUi.drawerControls) do
            assert(
                row.field.key ~= "motorSource"
                    and row.field.key ~= "announcements"
                    and row.field.key ~= "minFlightDuration"
                    and row.field.key ~= "armSwitch",
                "detector settings belong in Model settings"
            )
        end
    end
    back()
    if panelType == "flight-timer" then
        local preview
        for _, panel in ipairs(context.panels) do
            if panel.placement.type == panelType then
                preview = panel
            end
        end
        equal(preview.settings.label, "Elapsed", "timer label renders after returning to edit mode")
    elseif panelType == "flight-counter" then
        local preview
        for _, panel in ipairs(context.panels) do
            if panel.placement.type == panelType then
                preview = panel
            end
        end
        equal(preview.instance.preview, true, "counter label edits use a presentation-only preview")
    end
end
context.editorSession.dirty = true
exitWith("Save")
settleSave()
equal(context.editorUi, nil, "aircraft layout and service configuration save")
lvgl.UI_ELEMENT_HEIGHT = nil
widget.lvglMock.setFullScreen(false)

write(
    "edit-rx-battery",
    [[
version: 2
grid:
  columns: 4
  rows: 4
panels:
  - id: rx
    type: rx-battery
    col: 0
    row: 0
    colSpan: 2
    rowSpan: 2
    config:
      source: Cels
      reading: cell
      visual: bar
]]
)
widget.lvglMock.setFullScreen(true)
load("edit-rx-battery")
open()
rect = context.editorUi.controls[1].rect
tap(rect.x + rect.w - 12, rect.y + 12)
settleDrawer()
state = context.editorUi
local function drawerRow(key)
    for _, row in ipairs(state.drawerControls) do
        if row.field.key == key then
            return row
        end
    end
    error("RX battery drawer row not found: " .. key)
end
for _, key in ipairs({ "showPack", "showCount", "showDelta" }) do
    for _, value in ipairs({ 0, 1 }) do
        control(key).properties.set(value)
        lvgl.close(state.nativeDrawer)
        widget.lvglMock.settle()
        settleDrawer()
        equal(
            context.editorSession.draft.panels[1].config[key],
            value == 1,
            "pending boolean edit survives immediate Return"
        )
        equal(state.mode, "menu", "Return completes after accepting pending boolean edit")
        rect = state.controls[1].rect
        tap(rect.x + rect.w - 12, rect.y + 12)
        settleDrawer()
    end
end
equal(drawerRow("showPack").row.hidden, false, "bar visualization offers the alternate reading")
equal(drawerRow("showCount").row.hidden, false, "bar visualization offers the cell count")
equal(drawerRow("showDelta").row.hidden, false, "bar visualization offers the cell delta")
equal(drawerRow("showPack").field.label, "Show alt reading", "secondary toggle renamed without changing visualization")
local visualValues = control("visual").properties.values
equal(visualValues[3], "details", "visualization none is presented as details")
control("visual").properties.set(3)
settleDrawer()
equal(context.editorSession.draft.panels[1].config.visual, "none", "alternate reading is stored as none")
equal(drawerRow("showPack").row.hidden, false, "alternate reading offers the alternate reading")
equal(drawerRow("showCount").row.hidden, false, "alternate reading offers the cell count")
equal(drawerRow("cellFull").row.hidden, true, "Full threshold hides when visualization is none")
equal(drawerRow("cellEmpty").row.hidden, true, "Empty threshold hides when visualization is none")
equal(
    drawerRow("cellCritical").row.properties.y - drawerRow("cellWarning").row.properties.y,
    36,
    "hidden voltage thresholds reclaim their drawer rows"
)
control("visual").properties.set(1)
settleDrawer()
equal(drawerRow("cellFull").row.hidden, false, "Full threshold returns with a visualization")
equal(drawerRow("showPack").row.hidden, true, "the battery glyph never shows the alternate reading")
equal(drawerRow("showCount").row.hidden, true, "the battery glyph never shows the cell count")
equal(drawerRow("showDelta").row.hidden, true, "the battery glyph never shows the cell delta")
equal(context.editorSession.draft.panels[1].config.showCount, true, "hidden preferences keep their values")
equal(
    drawerRow("cellCritical").row.properties.y - drawerRow("cellWarning").row.properties.y,
    36,
    "visible voltage thresholds keep normal row spacing"
)
equal(state.drawerFields[1].key, "label", "Label leads the flat RX drawer")
equal(state.drawerFields[2].key, "source", "Voltage source follows Label")
equal(drawerRow("cells").row.hidden, false, "series count is always available, even without telemetry")
local packSource = control("source")
local savedSource = packSource.properties.get()
packSource.properties.set(999)
settleDrawer()
local sourceRow, countRow = drawerRow("source"), drawerRow("cells")
equal(sourceRow.errorShown, true, "invalid pack source shows field feedback")
equal(countRow.row.properties.y, sourceRow.errorLabel.properties.y + 18, "field feedback shifts the next pack setting")
packSource.properties.set(savedSource)
settleDrawer()
equal(countRow.row.properties.y - sourceRow.row.properties.y, 36, "corrected field feedback restores compact spacing")
control("cells").properties.set(6)
settleDrawer()
equal(context.editorSession.draft.panels[1].config.cells, 6, "series count remains stored for numeric readings")
local validRx, rxErrors = context.editorUi.handlers.editor.validate(context.editorSession)
assert(validRx, table.concat(rxErrors or {}, "; "))
back()
exitWith("Save")
settleSave()
for _ = 1, 70 do
    refresh()
end
context = widget.createLoaded(nil, { Layout = "edit-rx-battery", Theme = "modern-dark" }, path)
equal(context.document.panels[1].config.showDelta, true, "cell delta survives save/load")
equal(context.document.panels[1].config.showPack, true, "secondary preference survives save/load")
equal(context.document.panels[1].config.cells, 6, "numeric count survives save/load")
widget.lvglMock.setFullScreen(false)

-- A panel created small must gain its visualization during editor resize,
-- without leaving fullscreen and rebuilding it from the saved layout.
for _, mode in ipairs({ "battery", "bar", "none" }) do
    widget.lvglMock.setFullScreen(true)
    load("Empty")
    open()
    local editor = context.editorUi.handlers.editor
    assert(editor.add(context.editorSession, "rx-battery"))
    assert(editor.setValue(context.editorSession, "source", "RxBt"))
    assert(editor.setValue(context.editorSession, "cells", 2))
    assert(editor.setValue(context.editorSession, "visual", mode))
    context.editorDrawerModule.open(context, context.editorUi, "configure")
    settleDrawer()
    back()
    local entry = context.panels[1]
    assert(entry and entry.instance, "new RX battery preview was not built")
    assert(editor.resize(context.editorSession, 1, 1))
    assert(context.editorUi.handlers.preview(context.editorSession.draft))
    -- Real callbacks arrive every 50 ms; the fair ring may refresh the panel
    -- before its newly subscribed service's first update.
    for _ = 1, 40 do
        widget.tick(5)
        refresh()
    end
    equal(context.panels[1], entry, "resizing must update the existing preview")
    local instance = entry.instance
    if mode == "battery" then
        assert(instance.glyph and instance.glyphShown, "resized preview must show its battery immediately")
    elseif mode == "bar" then
        assert(instance.bar and instance.showVisual, "resized preview must show its bar immediately")
    else
        assert(instance.showDetail, "resized preview must show its details immediately")
    end
    exitWith("Discard changes")
    widget.lvglMock.setFullScreen(false)
end

write(
    "edit-navigation",
    [[
version: 3
grid:
  columns: 4
  rows: 4
panels:
  - id: nav
    type: navigation
    col: 0
    row: 1
    colSpan: 2
    rowSpan: 2
    config:
      source: GPS
      satelliteSource: Sats
]]
)
widget.radio.fields.Sats = { id = 122, name = "Sats", desc = "Satellites", unit = 0 }
widget.radio.values[122] = 12
widget.lvglMock.setFullScreen(true)
load("edit-navigation")
open()
for _, key in ipairs({ "showTape", "showCoordinates", "showSatellites" }) do
    for _, enabled in ipairs({ true, false, true }) do
        state = context.editorUi
        rect = state.controls[1].rect
        tap(rect.x + rect.w - 12, rect.y + 12)
        settleDrawer()
        control(key).properties.set(enabled and 1 or 0)
        lvgl.close(state.nativeDrawer)
        widget.lvglMock.settle()
        settleDrawer()
        equal(state.previewError, nil, "navigation settings must rebuild without a preview error")
        local entry = context.panels[1]
        equal(entry.container.hidden, false, "navigation preview container must be shown")
        equal(entry.instance.settings[key], enabled, "navigation preview must use changed settings")
        if key == "showTape" then
            equal(entry.instance.showTape, enabled, "tape visibility must match drawer setting")
            equal(entry.instance.detailLabel.hidden, enabled, "bearing and tape must remain exclusive")
        elseif key == "showCoordinates" then
            equal(entry.instance.showCoordinates, enabled, "coordinate visibility must match drawer setting")
        else
            equal(entry.instance.satelliteHeader ~= nil, enabled, "satellite indicator must match drawer setting")
        end
        refresh()
        equal(entry.failed, nil, "navigation preview must survive deferred cleanup")
    end
end
local navEntry = context.panels[1]
local navEditor = context.editorUi.handlers.editor
assert(navEditor.resize(context.editorSession, 0, -1))
assert(context.editorUi.handlers.preview(context.editorSession.draft))
equal(navEntry.instance.layout.wide, true, "square-to-wide resize must change tape orientation")
equal(navEntry.instance.showTape, true, "square-to-wide resize must keep tape visible")
equal(navEntry.instance.tape.root.hidden, false, "resized wide tape must be shown")
assert(
    navEntry.instance.area.valueX + navEntry.instance.area.valueWidth < navEntry.instance.area.tapeX,
    "resized wide tape must sit beside distance"
)
assert(navEditor.resize(context.editorSession, 0, 1))
assert(context.editorUi.handlers.preview(context.editorSession.draft))
equal(navEntry.instance.layout.square, true, "wide-to-square resize must restore stacked tape")
assert(
    navEntry.instance.area.valueY + navEntry.instance.themeBuilder.fontAscent(navEntry.instance.area.value)
        < navEntry.instance.area.tapeY,
    "resized square tape must sit below distance"
)
exitWith("Discard changes")
widget.lvglMock.setFullScreen(false)

write(
    "edit-chart-time",
    [[
version: 3
grid:
  columns: 4
  rows: 4
panels:
  - id: chart
    type: chart
    col: 0
    row: 0
    colSpan: 2
    rowSpan: 2
    config:
      armSwitch: SAv
      duration: 5m
      metrics:
        - source: Alt
]]
)
widget.lvglMock.setFullScreen(true)
load("edit-chart-time")
open()
rect = context.editorUi.controls[1].rect
tap(rect.x + rect.w - 12, rect.y + 12)
settleDrawer()
state = context.editorUi
local function chartDrawerOrder()
    local labels = {}
    for _, row in ipairs(state.drawerControls) do
        if not row.row.hidden then
            labels[#labels + 1] = row.field.action == "item" and "item" or row.field.label
        end
    end
    return table.concat(labels, ",")
end
equal(
    chartDrawerOrder(),
    "Label,Metrics,item,+,Window minutes,Series scales,Accent,Remove panel",
    "Fixed chart drawer exposes duration without a time-range selector"
)
equal(context.editorSession.draft.panels[1].config.armSwitch, nil, "released Chart arm switches are dropped")
itemChoice("metrics", "Edit")
equal(
    chartDrawerOrder(),
    "Label,Source,Range min,Range max,Unit,Precision,Color",
    "chart metric drawer puts limits before display options and color"
)
local rangeMin, rangeMax = control("metrics", "rangeMin"), control("metrics", "rangeMax")
equal(rangeMin.kind, "textEdit", "chart minimum uses the native keyboard")
equal(rangeMax.kind, "textEdit", "chart maximum uses the native keyboard")
equal(rangeMin.properties.value, "", "automatic minimum starts blank")
rangeMin.properties.set("-1000.5")
settleDrawer()
rangeMax.properties.set("1000")
settleDrawer()
local chartMetric = context.editorSession.draft.panels[1].config.metrics[1]
equal(chartMetric.rangeMin, -1000.5, "keyboard accepts negative decimal bounds without stepping")
equal(chartMetric.rangeMax, 1000, "keyboard accepts large bounds without stepping")
equal(rangeMax.properties.value, "1000", "accepted numeric bound remains visible")
for _, invalid in ipairs({ "not a number", "1e9999" }) do
    rangeMax.properties.set(invalid)
    settleDrawer()
    equal(chartMetric.rangeMax, 1000, "invalid numeric text preserves the existing bound")
    assert(control("metrics", "rangeMax") == rangeMax, "invalid entry keeps the same control")
    assert(string.find(state.status, "must be a finite number", 1, true), "invalid numeric text reports a useful error")
end
rangeMax.properties.set("2000")
settleDrawer()
equal(chartMetric.rangeMax, 2000, "valid input can correct an invalid entry")
rangeMin.properties.set("")
settleDrawer()
rangeMax.properties.set("   ")
settleDrawer()
equal(chartMetric.rangeMin, nil, "clearing the minimum restores Auto")
equal(chartMetric.rangeMax, nil, "clearing the maximum restores Auto")
equal(rangeMin.properties.value, "", "cleared minimum stays blank")
equal(rangeMax.properties.value, "", "cleared maximum stays blank")
back()
itemChoice("metrics", "Edit")
equal(control("metrics", "rangeMin").properties.value, "", "reopened minimum retains Auto")
equal(control("metrics", "rangeMax").properties.value, "", "reopened maximum retains Auto")
back()
equal(drawerRow("duration").row.hidden, false, "fixed window duration must always be visible")
equal(drawerRow("duration").field.label, "Window minutes", "duration labels the fixed window")
equal(context.editorSession.draft.panels[1].config.duration, 5, "saved durations load as whole minutes")
local durationControl = control("duration").properties
durationControl.set(durationControl.min)
settleDrawer()
equal(context.editorSession.draft.panels[1].config.duration, nil, "Auto removes a previously saved fixed window")
equal(durationControl.get(), durationControl.min, "cleared window must not read back the saved fixed value")
equal(durationControl.display(durationControl.get()), "Auto", "confirmed Auto remains displayed")
back()
equal(context.panels[1].settings.duration, nil, "Auto preview must not retain the fixed window")
equal(context.panels[1].instance.window, 6000, "Auto preview starts with a one-minute window")
rect = state.controls[1].rect
tap(rect.x + rect.w - 12, rect.y + 12)
settleDrawer()
durationControl = control("duration").properties
equal(durationControl.get(), durationControl.min, "reopening the drawer retains Auto")
control("duration").properties.set(2)
settleDrawer()
equal(context.editorSession.draft.panels[1].config.duration, 2, "fixed window must remain editable")
back()
equal(context.panels[1].instance.window, 12000, "fixed preview must use the selected duration")
rect = state.controls[1].rect
tap(rect.x + rect.w - 12, rect.y + 12)
settleDrawer()
equal(drawerRow("duration").row.hidden, false, "reopening must retain the duration control")
back()
equal(context.panels[1].instance.window, 12000, "preview must use its saved fixed window")
exitWith("Discard changes")
widget.lvglMock.setFullScreen(false)

do
    local function chooseGrid(size)
        local button = context.aerogridMenu
        assert(
            button.editShown and string.find(button.editImage.properties.file, "assets/aerogrid%-mark%-edit%-%d+%.png$"),
            "editing shows the gear mark"
        )
        tap(10, 10)
        settleDrawer()
        local menu = widget.lvglMock.menu()
        equal(menu.title, "Grid size", "layout grid selector")
        equal(#menu.values, 3, "only supported grid sizes are offered")
        menu.set((size - 2) / 2)
        settleDrawer()
        settle()
    end
    local zone = { x = 0, y = 0, w = 800, h = 480 }
    widget.lvglMock.setFullScreen(true)
    load("edit-pair", nil, zone)
    open()
    local savedWidth = context.panels[1].container.properties.w
    local rootChildren = #context.root.children
    chooseGrid(6)
    equal(context.editorSession.draft.grid.columns, 6, "grid selector updates the draft")
    equal(context.document.grid.columns, 4, "grid selector does not change the committed layout")
    equal(#context.editorUi.cells, 36, "six-row editor builds every cell")
    equal(context.editorSession.draft.panels[2].col, 1, "grid changes preserve cell placement")
    assert(context.panels[1].container.properties.w < savedWidth, "live preview uses the new grid")
    chooseGrid(8)
    equal(#context.editorUi.cells, 64, "eight-row editor builds every cell")
    equal(#context.root.children, rootChildren, "grid changes reuse the editor screen")
    local state = context.editorUi
    local from, target = state.controls[1].rect, state.cells[64].rect
    refresh(EVT_TOUCH_FIRST, { x = from.x + 45, y = from.y + 35 })
    refresh(EVT_TOUCH_SLIDE, { x = target.x + 45, y = target.y + 35 })
    refresh(EVT_TOUCH_BREAK)
    equal(context.editorSession.draft.panels[1].col, 7, "drag reaches the last column")
    equal(context.editorSession.draft.panels[1].row, 7, "drag reaches the last row")
    chooseGrid(4)
    equal(context.editorSession.draft.grid.columns, 8, "smaller grid cannot cut off a panel")
    assert(context.editorUi.statusError, "rejected grid change is reported")
    exitWith("Discard changes")
    widget.pump(context, 60)
    equal(context.document.grid.columns, 4, "discard restores the saved grid")
    equal(context.panels[1].container.properties.w, savedWidth, "discard restores saved pixel geometry")
    for _, size in ipairs({ 6, 8 }) do
        write("edit-grid-" .. size, document(1, size))
        load("edit-grid-" .. size, nil, zone)
        local expected = assert(context.grid.rect(context.zone, context.document.panels[1], size, size, 4))
        equal(context.panels[1].container.properties.w, expected.w, "loaded dashboard uses its saved grid")
        open()
        local state = context.editorUi
        local add = state.addRect
        tap(add.x + add.w / 2, add.y + add.h / 2)
        settleDrawer()
        local menu = widget.lvglMock.menu()
        for index, item in ipairs(state.handlers.editor.CATALOG) do
            if item.type == "metric" then
                menu.set(index)
                break
            end
        end
        settleDrawer()
        back()
        local newPanel = context.panels[2]
        assert(newPanel and newPanel.placement.col == 1, "larger grid can add panels")
        local rect = assert(context.grid.rect(context.zone, newPanel.placement, size, size, 4))
        equal(newPanel.container.properties.x, rect.x, "new panel preview uses the draft grid")
        local from, target = state.controls[1].rect, state.cells[size * size].rect
        refresh(EVT_TOUCH_FIRST, { x = from.x + 45, y = from.y + 35 })
        refresh(EVT_TOUCH_SLIDE, { x = target.x + 45, y = target.y + 35 })
        refresh(EVT_TOUCH_BREAK)
        exitWith("Save")
        settleSave()
        widget.pump(context, 150)
        equal(context.editorUi, nil, "larger grid saves and exits")
        equal(context.document.grid.columns, size, "save keeps the selected grid")
        equal(context.document.panels[1].col, size - 1, "save keeps the last-column placement")
        equal(context.document.panels[1].row, size - 1, "save keeps the last-row placement")
        local stored = assert(hostIo.open(path .. "AEROGRID/layouts/edit-grid-" .. size .. ".yaml", "r"))
        local text = stored:read("*a")
        stored:close()
        local parsed = assert(context.yaml.parse(text))
        equal(parsed.grid.columns, size, "persisted YAML keeps grid dimensions")
        equal(parsed.panels[1].col, size - 1, "persisted YAML keeps edge placements")
    end
    -- Touch jitter within a tap's slop neither moves the panel nor dirties the draft.
    load("edit-pair", nil, zone)
    open()
    local from = context.editorUi.controls[1].rect
    for _, corner in ipairs({ false, true }) do
        local x = corner and from.x + from.w - 8 or from.x + math.floor(from.w / 2)
        local y = corner and from.y + from.h - 8 or from.y + math.floor(from.h / 2)
        refresh(EVT_TOUCH_FIRST, { x = x, y = y })
        refresh(EVT_TOUCH_SLIDE, { x = x + 4, y = y })
        refresh(EVT_TOUCH_BREAK)
        equal(context.editorSession.dirty, false, "jitter leaves the draft clean")
        equal(context.editorUi.mode, "configure", "jitter still taps the panel")
        settleDrawer()
        back()
    end
    -- Leaving fullscreen while the changed grid is still being built keeps the draft.
    tap(10, 10)
    settleDrawer()
    widget.lvglMock.menu().set(2)
    local draft = context.editorSession
    for _ = 1, 10 do
        if draft.dirty and context.editorUi.buildStage then
            break
        end
        refresh(nil, nil, true)
    end
    assert(draft.dirty and context.editorUi.buildStage, "grid change rebuilds the editor")
    widget.lvglMock.setFullScreen(false)
    refresh()
    equal(context.editorStash, draft, "a draft left mid-rebuild is kept")
    widget.pump(context, 80)
    widget.lvglMock.setFullScreen(true)
    settle()
    equal(context.editorSession.draft.grid.columns, 6, "the resumed draft keeps its grid")
    exitWith("Discard changes")
    widget.pump(context, 60)
    -- Changing the grid of a full layout spreads its panel updates over callbacks.
    load("edit-full", nil, zone)
    open()
    chooseGrid(8)
    for _ = 1, 40 do
        if not context.editorUi.geometryPending then
            break
        end
        refresh()
    end
    equal(context.editorUi.geometryPending, nil, "every panel reaches the new grid")
    for _, entry in ipairs(context.panels) do
        local expected = assert(context.grid.rect(context.zone, entry.placement, 8, 8, 4))
        equal(entry.container.properties.w, expected.w, entry.placement.id .. ": previewed on the new grid")
    end
    exitWith("Discard changes")
    widget.pump(context, 60)
    load("edit-pair", nil, zone)
    open()
    chooseGrid(6)
    exitWith("Save")
    settleSave()
    widget.pump(context, 150)
    equal(context.document.grid.columns, 6, "saving a grid change rebuilds with the new dimensions")
    equal(#context.errors, 0, "changing a saved layout's grid introduces no load errors")
    local expected = assert(context.grid.rect(context.zone, context.document.panels[1], 6, 6, 4))
    equal(context.panels[1].container.properties.w, expected.w, "reloaded panels use the changed grid")
    for _, size in ipairs({ 6, 8 }) do
        local name = "edit-dense-" .. size
        write(name, document(size * size, size))
        load(name, nil, zone)
        refresh(EVT_VIRTUAL_ENTER)
        settle()
        local state = context.editorUi
        equal(state.addRect, nil, "dense larger grids hide the add tile")
        local first, last = state.controls[1].rect, state.controls[size * size].rect
        refresh(EVT_TOUCH_FIRST, { x = first.x + 45, y = first.y + 35 })
        while state.drag.pending do
            refresh()
        end
        equal(#state.drag.positions, size * size, "dense larger grids offer every swap")
        refresh(EVT_TOUCH_SLIDE, { x = last.x + 45, y = last.y + 35 })
        refresh(EVT_TOUCH_BREAK)
        equal(context.editorSession.draft.panels[1].col, size - 1, "dense grid can swap into the last column")
        equal(context.editorSession.draft.panels[1].row, size - 1, "dense grid can swap into the last row")
        exitWith("Save")
        settleSave()
        for _ = 1, 150 do
            refresh()
        end
        equal(context.editorUi, nil, "dense grid saves and exits")
        equal(#context.errors, 0, "dense save reloads cleanly")
        equal(context.document.panels[1].col, size - 1, "dense save keeps the swap")
    end
    for _, size in ipairs({ 6, 8 }) do
        local name = "edit-resize-" .. size
        local text = string.gsub(
            document(1, size),
            "          label: ALT",
            "          label: ALT\n          unit: m\n          precision: 1\n          rangeMin: 0\n          rangeMax: 100"
                .. "\n        - source: RxBt\n          label: RX\n          unit: V\n          precision: 1\n          rangeMin: 0\n          rangeMax: 100"
                .. "\n        - source: Curr\n          label: CURRENT\n          unit: A\n          precision: 1\n          rangeMin: 0\n          rangeMax: 100"
        )
        write(name, text)
        load(name, nil, zone)
        open()
        local state = context.editorUi
        local from = state.controls[1].rect
        refresh(EVT_TOUCH_FIRST, { x = from.x + from.w - 8, y = from.y + from.h - 8 })
        assert(state.drag.pending, "large-grid resize candidates are prepared incrementally")
        local pending = state.drag.pending
        refresh()
        assert(pending.rowSpan <= 3, "one callback must not validate the whole large grid")
        local target = state.cells[size * size].rect
        refresh(EVT_TOUCH_SLIDE, { x = target.x + target.w - 8, y = target.y + target.h - 8 })
        refresh(EVT_TOUCH_BREAK)
        equal(state.session.draft.panels[1].colSpan, size, "queued drag expands to full grid width")
        equal(state.session.draft.panels[1].rowSpan, size, "queued drag expands to full grid height")
        equal(#state.session.draft.panels[1].config.metrics, 3, "resize retains all configured readings")
        from = state.controls[1].rect
        refresh(EVT_TOUCH_FIRST, { x = from.x + 8, y = from.y + 8 })
        assert(state.drag.pending, "opposite-corner resize is also staged")
        refresh(EVT_TOUCH_SLIDE, { x = target.x + 8, y = target.y + 8 })
        refresh(EVT_TOUCH_BREAK)
        equal(state.session.draft.panels[1].col, size - 1, "queued opposite-corner drag preserves right anchor")
        equal(state.session.draft.panels[1].row, size - 1, "queued opposite-corner drag preserves bottom anchor")
        equal(state.session.draft.panels[1].colSpan, 1, "opposite-corner drag shrinks width")
        equal(state.session.draft.panels[1].rowSpan, 1, "opposite-corner drag shrinks height")
        exitWith("Discard changes")
        widget.pump(context, 60)
    end
end

widget.lvglMock.setAppMode(false)
for name in pairs(events) do
    rawset(_G, name, previous[name])
end
setmetatable(_G, oldMetatable)
print = originalPrint
print("Editor UI integration passed; worst callback: " .. worst .. " instructions")
