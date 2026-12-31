-- SPDX-License-Identifier: GPL-2.0-only

-- Debrief history: messages, paging, damaged and newer rows, files removed
-- by hand, opening a flight and returning, a reboot, and a pending save.

local root = assert(...)
local fixture = assert(loadfile(root .. "/tests/support/widget_fixture.lua"))(root).new()
fixture.reset()
fixture.lvglMock.setAppMode(true)
fixture.lvglMock.setFullScreen(true)
EVT_TOUCH_FIRST, EVT_TOUCH_BREAK, EVT_TOUCH_TAP = 9101, 9102, 9103
EVT_VIRTUAL_EXIT, EVT_VIRTUAL_NEXT, EVT_VIRTUAL_PREV = 9106, 9108, 9109

local layout = [[
version: 5
grid:
  columns: 4
  rows: 4
panels: []
debrief:
  size: wide
  tiles:
    - title: Pack
      series:
        - source: RxBt
          statistic: min
]]
local path = fixture.makeWidget("debrief-history", layout)
fixture.modelSettings({ armed = "L01", flightCount = 0 }, path)
local definition = fixture.module("main.lua")
local context = fixture.createLoaded(nil, { Layout = "Default", Theme = "modern-dark" }, path, definition)

local worst = 0
local function callback(event, touch)
    local instructions = 0
    debug.sethook(function()
        instructions = instructions + 100
    end, "", 100)
    definition.refresh(context, event, touch)
    debug.sethook()
    worst = math.max(worst, instructions)
end
local function pumpUntil(predicate, message)
    for _ = 1, 3000 do
        if predicate() then
            return
        end
        fixture.tick(5)
        callback()
    end
    error(message or "did not settle")
end
local function settled()
    local history = context.debriefHistory
    return not context.inputQueue
        and not context.openRequest
        and history
        and not context.debriefHistoryModule.busy(context)
end
local function input(event, touch)
    fixture.tick(5)
    callback(event, touch)
    pumpUntil(function()
        return not context.inputQueue and not context.openRequest and not context.hostKind
    end, "input did not settle")
end
local function tap(rect)
    local point = { x = rect.x + 4, y = rect.y + 4 }
    input(EVT_TOUCH_FIRST, point)
    input(EVT_TOUCH_BREAK, point)
end
local function open()
    pumpUntil(function()
        return context.aerogridMenu
    end, "the AeroGrid menu was not built")
    context.aerogridMenu.handlers.debriefHistory()
    pumpUntil(settled, "history did not settle")
    return context.debriefHistory
end
local function message(state)
    return state.messageLines[1].properties.text
end
local function rows(state)
    local shown = {}
    for _, row in ipairs(state.rows) do
        if row.name then
            shown[#shown + 1] = row
        end
    end
    return shown
end

local function choose(rect, choice)
    local previous = fixture.lvglMock.menu()
    tap(rect)
    pumpUntil(function()
        return fixture.lvglMock.menu() ~= previous
    end, "the flight menu did not open")
    local menu = fixture.lvglMock.menu()
    for index, value in ipairs(menu.values) do
        if value == choice then
            menu.set(index)
            return menu
        end
    end
    error("missing flight action: " .. choice)
end

local function askDelete(row)
    local previous = fixture.lvglMock.confirm()
    local menu = choose(row.rect, "Delete")
    pumpUntil(function()
        return fixture.lvglMock.confirm() ~= previous
    end, "the delete confirmation did not open")
    return fixture.lvglMock.confirm(), menu
end

pumpUntil(function()
    local owner = context.flightBroker
    return not context.stage and owner and owner:debriefOwner() == "owned"
end, "model settings did not link")

-- An empty archive explains itself.
local state = open()
assert(message(state) == "No saved flights for this model yet.", message(state))
-- Opening lists the folder once; later polls don't list it again.
local archiveModule = context.flightFactory.debriefArchive.archive
local makeLister, listings = archiveModule.lister, 0
archiveModule.lister = function(...)
    listings = listings + 1
    return makeLister(...)
end
input(EVT_VIRTUAL_EXIT)
state = open()
fixture.tick(60)
callback()
fixture.tick(60)
pumpUntil(settled)
assert(listings == 1, "the folder is listed once: " .. listings)
archiveModule.lister = makeLister
assert(not state.newer.enabled and not state.older.enabled)
local folder = state.folder
assert(string.find(folder, "/AEROGRID/debriefs/AGTEST/Default$"), folder)
input(EVT_VIRTUAL_EXIT)
assert(not context.debriefHistory)

-- Saved files: three special rows on top, then flights 1 to 12.
local chartColumns = context.chartColumns
local view = fixture.module("lib/debrief_view.lua")
local archive = fixture.module("lib/debrief_archive.lua")
local codec = assert(loadfile(root .. "/src/WIDGETS/AeroGrid/lib/debrief_file.lua"))(chartColumns, view.range)
local files = assert(loadfile(root .. "/tests/support/debrief_files.lua"))()(codec, 2000)
local function flight(number, day, level, tileCount)
    local columns = chartColumns.new(100, 1000, nil, { passive = true })
    for at = 0, 1000, 10 do
        columns:sample(at, 4.2 - at / 1500, false, false, 0)
    end
    local started = { year = 2026, mon = 12, day = day, hour = 10, min = 0, sec = 0 }
    local tiles = {}
    for index = 1, tileCount or 1 do
        local series = {}
        for _ = 1, tileCount and 3 or 1 do
            series[#series + 1] = {
                config = { source = "RxBt", statistic = "min" },
                unit = "V",
                value = 3.6,
                level = level or "normal",
                columns = columns,
                levels = {},
            }
        end
        tiles[index] = { config = { title = "Pack", colSpan = 4, rowSpan = 2 }, series = series }
    end
    local bytes = files.encode({
        flight = number,
        model = "Ranger",
        duration = 30000 + number * 100,
        started = started,
        marks = { [100] = {} },
        tiles = tiles,
    })
    return folder .. "/" .. archive.name(archive.stamp(started), 1), bytes
end
os.execute("mkdir -p '" .. folder .. "'")
local paths = {}
for number = 1, 12 do
    local file, bytes = flight(number, number, number == 12 and "critical" or nil)
    fixture.writeFile(file, bytes)
    paths[number] = file
end
local damagedPath, good = flight(99, 18)
-- The header reads fine but the checksum fails when opened.
fixture.writeFile(damagedPath, string.sub(good, 1, 200) .. "x" .. string.sub(good, 202))
local _, newer = flight(100, 20)
fixture.writeFile(folder .. "/2026-12-20-100000.bin", string.sub(newer, 1, 4) .. "\2" .. string.sub(newer, 6))
fixture.writeFile(folder .. "/2026-12-19-100000.bin", "garbage")
fixture.writeFile(folder .. "/2026-12-21-100000.bin.tmp", "unfinished")

state = open()
local page = rows(state)
local size = #state.rows
assert(size >= 4 and #page == size, "rows fill the page: " .. #page)
assert(#state.names == 15, "listed " .. #state.names)
assert(not fstat(folder .. "/2026-12-21-100000.bin.tmp"), "an unfinished save is removed when listing")
assert(page[1].right.properties.text == "Saved by a newer AeroGrid" and page[1].enabled)
assert(page[2].right.properties.text == "Damaged" and page[2].enabled)
assert(
    page[1].left.properties.color == context.theme.color.textFaint
        and page[2].left.properties.color == context.theme.color.textFaint,
    "unreadable flights stay faint even when their row menu is available"
)
assert(page[2].left.properties.text == "Dec 19, 10:00", "a damaged row is dated from its name")
assert(page[3].enabled and page[3].left.properties.text == "Flight 99  Dec 18, 10:00", page[3].left.properties.text)
assert(page[4].left.properties.text == "Flight 12  Dec 12, 10:00")
assert(page[4].accent.properties.color == context.theme.color.critical, "the worst level colors the row")
assert(not state.newer.enabled and state.older.enabled)

-- A file that fails to open is marked Damaged and kept.
choose(page[3].rect, "Open")
pumpUntil(settled)
assert(not context.debriefSelected and rows(state)[3].right.properties.text == "Damaged")
assert(rows(state)[3].enabled and fstat(damagedPath), "a damaged file is kept and still has actions")
input(EVT_VIRTUAL_EXIT)
state = open()
assert(rows(state)[3].right.properties.text == "Damaged", "a failed open stays Damaged until restart")

-- Paging with keys and buttons; files removed by hand are skipped.
local function firstFlight()
    return string.match(rows(state)[1].left.properties.text, "^Flight (%d+)")
end
local shownBefore = 12 - (size - 3)
os.remove(paths[shownBefore])
input(EVT_VIRTUAL_NEXT)
pumpUntil(settled)
assert(state.page == 1 and #state.names == 14, "a removed file is dropped while paging")
assert(tonumber(firstFlight()) == shownBefore - 1, tostring(firstFlight()))
input(EVT_VIRTUAL_PREV)
pumpUntil(settled)
assert(state.page == 0)
tap(state.older.rect)
pumpUntil(settled)
assert(state.page == 1 and state.newer.enabled)

-- A listed flight removed before it's opened is dropped too.
local removed = tonumber(firstFlight())
os.remove(paths[removed])
choose(rows(state)[1].rect, "Open")
pumpUntil(settled)
assert(not context.debriefSelected and #state.names == 13 and tonumber(firstFlight()) ~= removed)

-- Opening a flight shows loading progress, then its debrief over the history.
local target = rows(state)[1]
local number = tonumber(firstFlight())
local progress = {}
choose(target.rect, "Open")
pumpUntil(function()
    local pill = context.debriefPill
    if pill and pill.progress then
        progress[#progress + 1] = pill.progress
    end
    return context.debrief and context.debrief.shown
end, "the flight did not open")
assert(#progress > 0 and progress[#progress] >= 50, "loading shows progress")
assert(context.debrief.result.flight == number and context.debriefHistoryOverlay.hidden)
input(EVT_VIRTUAL_EXIT)
pumpUntil(settled)
assert(context.debriefHistory == state and not context.debriefSelected and state.page == 1)
assert(not context.debriefHistoryOverlay.hidden, "closing the flight returns to the same page")

-- Close still works while a flight loads, and closes its file.
local bigPath, big = flight(50, 26, nil, 8)
fixture.writeFile(bigPath, big)
input(EVT_VIRTUAL_EXIT)
state = open()
assert(rows(state)[1].left.properties.text == "Flight 50  Dec 26, 10:00")
local ops, handles = state.ops, 0
local openFile, closeFile = ops.open, ops.close
ops.open = function(...)
    local handle = openFile(...)
    handles = handles + (handle and 1 or 0)
    return handle
end
ops.close = function(handle)
    handles = handles - 1
    return closeFile(handle)
end
local function press(rect)
    local point = { x = rect.x + 4, y = rect.y + 4 }
    fixture.tick(5)
    callback(EVT_TOUCH_FIRST, point)
    fixture.tick(5)
    callback(EVT_TOUCH_BREAK, point)
end
choose(rows(state)[1].rect, "Open")
pumpUntil(function()
    local selected = context.debriefSelected
    return selected and selected.progress > 0
end, "the flight did not start loading")
assert(handles == 1 and not context.debriefSelected.result, "still decoding")
press(state.closeButton.rect)
pumpUntil(function()
    return not context.debriefHistory
end, "Close did not work while loading")
assert(not context.debriefSelected and handles == 0, "cancelling closes the file: " .. handles)
-- Retiring the page while a flight loads closes its file too.
state = open()
ops, handles = state.ops, 0
ops.open = function(...)
    local handle = openFile(...)
    handles = handles + (handle and 1 or 0)
    return handle
end
ops.close = function(handle)
    handles = handles - 1
    return closeFile(handle)
end
choose(rows(state)[1].rect, "Open")
pumpUntil(function()
    local selected = context.debriefSelected
    return selected and selected.progress > 0
end, "the flight did not start loading again")
context.dashboardLifecycle.retirePage(context)
assert(handles == 0, "retiring the page closes the file: " .. handles)
assert(not context.debriefSelected and not context.debriefHistory, "retiring the page ends the history")
pumpUntil(function()
    return context.page and context.aerogridMenu and not context.stage
end, "the page was not rebuilt")
os.remove(bigPath)

-- A save that starts while the folder is listed keeps its unfinished file
-- and disables rows; the folder is listed again once the save ends.
local owner = context.flightBroker
local saves = owner.debriefSaves
local pending, finished = false, 0
owner.debriefSaves = {
    pending = function()
        return pending
    end,
    saved = function()
        return finished
    end,
}
local function saveFlight(number, day)
    local file, contents = flight(number, day)
    fixture.writeFile(file, contents)
    finished = finished + 1
end
local unfinished = folder .. "/2026-12-25-100000.bin.tmp"
fixture.writeFile(unfinished, "unfinished")
context.aerogridMenu.handlers.debriefHistory()
pumpUntil(function()
    return context.debriefHistory and context.debriefHistory.lister
end, "listing did not start")
pending = true
fixture.tick(60)
pumpUntil(settled)
state = context.debriefHistory
assert(fstat(unfinished), "a running save keeps its file")
assert(state.status.properties.text == "Saving a flight...")
for _, row in ipairs(rows(state)) do
    assert(not row.enabled, "rows wait for the save")
end
saveFlight(13, 25)
os.remove(unfinished)
pending = false
fixture.tick(60)
pumpUntil(settled)
assert(#state.names == 14 and rows(state)[1].left.properties.text == "Flight 13  Dec 25, 10:00")
-- The listing after a save completes and stays complete over the next poll.
assert(state.names and not state.lister, "the listing after a save completes")
fixture.tick(60)
callback()
assert(state.names and not state.lister, "a finished save is listed once")
-- Polling goes on with no save running, so a later save is noticed too.
fixture.tick(60)
pumpUntil(settled)
pending = true
fixture.tick(60)
pumpUntil(settled)
assert(state.status.properties.text == "Saving a flight...", "a save started later is noticed")
assert(not rows(state)[1].enabled, "rows wait for the later save")
pending = false
fixture.tick(60)
pumpUntil(settled)
assert(rows(state)[1].enabled, "rows return once the later save ends")
-- A save that starts between touching a row and lifting opens nothing.
local point = { x = rows(state)[1].rect.x + 4, y = rows(state)[1].rect.y + 4 }
fixture.tick(5)
callback(EVT_TOUCH_FIRST, point)
pending = true
fixture.tick(5)
callback(EVT_TOUCH_BREAK, point)
pumpUntil(settled)
assert(not context.debriefSelected and not context.debrief, "no flight opens while a save runs")
pending = false
fixture.tick(60)
pumpUntil(settled)
-- A save that starts and ends between polls is still listed.
saveFlight(14, 27)
fixture.tick(60)
pumpUntil(function()
    return state.lister
end, "the quick save was not noticed")
assert(#rows(state) > 0 and firstFlight() == "13", "the current list stays while relisting")
pumpUntil(settled)
assert(#state.names == 15 and firstFlight() == "14", "a quick save is listed")
-- So is one that runs while a flight opened from the history is shown.
choose(rows(state)[2].rect, "Open")
pumpUntil(function()
    return context.debrief and context.debrief.shown
end, "the flight did not open")
pending = true
fixture.tick(60)
callback()
saveFlight(15, 28)
pending = false
fixture.tick(60)
callback()
input(EVT_VIRTUAL_EXIT)
fixture.tick(60)
pumpUntil(settled)
fixture.tick(60)
pumpUntil(settled)
assert(#state.names == 16 and firstFlight() == "15", "a save during an opened flight is listed")
-- A save starting after the confirmation opens prevents the removal.
local prompt = askDelete(rows(state)[1])
pending = true
prompt.confirm()
pumpUntil(settled)
assert(fstat(folder .. "/2026-12-28-100000.bin") and firstFlight() == "15")
assert(state.status.properties.text == "Saving a flight...")
pending = false
fixture.tick(60)
pumpUntil(settled)
owner.debriefSaves = saves
input(EVT_VIRTUAL_EXIT)

-- The latest flight's pill hides while the history shows, and comes back
-- once a flight opened from it and the history are closed.
local function pillText()
    local ui = context.debriefPill and context.debriefPill.ui
    if not ui or context.pillLayer.hidden then
        return nil
    end
    return ui.label.properties.text
end
local runtime = context.serviceRuntime
local recorder = runtime.byId.debrief
local latestPath, latestBytes = flight(15, 28)
local latest = files.decode(latestBytes)
latest.saveAttempted = true
runtime.byId.debrief = {
    result = function()
        return latest
    end,
}
pumpUntil(function()
    return pillText() ~= nil
end, "the latest pill did not show")
state = open()
assert(pillText() == nil, "no latest pill over the history")
choose(rows(state)[2].rect, "Open")
pumpUntil(function()
    return context.debrief and context.debrief.shown
end, "the flight did not open")
assert(context.debrief.result ~= latest, "the selected flight is shown, not the latest")
input(EVT_VIRTUAL_EXIT)
pumpUntil(settled)
assert(pillText() == nil, "back on the history, still no latest pill")
local removeFile = state.ops.remove
state.ops.remove = function(file)
    assert(file == latestPath)
    return false, "write protected"
end
prompt = askDelete(rows(state)[1])
assert(prompt.title == "Delete flight 15?" and prompt.message == "This can't be undone.")
prompt.cancel()
prompt.confirm()
pumpUntil(settled)
assert(not fixture.lvglMock.message() and fstat(latestPath) and firstFlight() == "15", "cancel leaves the file alone")
prompt = askDelete(rows(state)[1])
prompt.confirm()
pumpUntil(settled)
assert(fixture.lvglMock.message().title == "Delete failed")
assert(fstat(latestPath) and firstFlight() == "15", "failed deletion keeps the file and row")
state.ops.remove = removeFile
prompt = askDelete(rows(state)[1])
prompt.confirm()
pumpUntil(settled)
assert(not fstat(latestPath) and #state.names == 15 and firstFlight() == "14", "latest file and row are gone")
input(EVT_VIRTUAL_EXIT)
pumpUntil(function()
    return pillText() ~= nil and context.debrief and context.debrief.result == latest
end, "the latest pill did not return")
runtime.byId.debrief = recorder
pumpUntil(function()
    return pillText() == nil
end, "the latest pill did not clear")

-- A folder that exists but can't be listed shows a read error.
fixture.radio.unreadable = { [folder] = true }
state = open()
assert(message(state) == "Cannot read saved flights from the SD card.", message(state))
fixture.radio.unreadable = nil
input(EVT_VIRTUAL_EXIT)

-- After a reboot the saved flights are listed again, here on a 320x240 screen.
definition = fixture.module("main.lua")
local small = { x = 0, y = 0, w = 320, h = 240 }
context = fixture.createLoaded(small, { Layout = "Default", Theme = "modern-dark" }, path, definition)
pumpUntil(function()
    local broker = context.flightBroker
    return not context.stage and broker and broker:debriefOwner() == "owned"
end, "model settings did not link after reboot")
state = open()
assert(#state.names == 15 and rows(state)[1].left.properties.text == "Flight 14  Dec 27, 10:00")
local last = state.rows[#state.rows].rect
assert(#state.rows >= 3 and last.y + last.h <= state.newer.rect.y, "rows fit above the paging controls")
assert(state.older.rect.x + state.older.rect.w <= 320 and state.newer.rect.y + state.newer.rect.h <= 240)
local menu
prompt, menu = askDelete(rows(state)[3])
assert(#menu.values == 1 and menu.values[1] == "Delete", "a newer-format flight can be deleted but not opened")
assert(prompt.title == "Delete Dec 20, 10:00?")
prompt.confirm()
pumpUntil(settled)
assert(not fstat(folder .. "/2026-12-20-100000.bin") and #state.names == 14)
prompt = askDelete(rows(state)[3])
assert(prompt.title == "Delete Dec 19, 10:00?", "damaged rows also have a date-based delete action")
input(EVT_VIRTUAL_EXIT)

print("  debrief history worst callback " .. worst)
assert(worst < 17500, "history callback exceeded budget: " .. worst)
