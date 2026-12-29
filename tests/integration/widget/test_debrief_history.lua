-- SPDX-License-Identifier: GPL-2.0-only

-- Debrief history: messages, damaged and newer rows, files removed by hand,
-- opening a flight onto the debrief bar, stepping with the bar's arrows,
-- dismissing the bar, pending saves, a reboot, and rows added on scrolling.

local root = assert(...)
local fixture = assert(loadfile(root .. "/tests/support/widget_fixture.lua"))(root).new()
fixture.reset()
fixture.lvglMock.setAppMode(true)
fixture.lvglMock.setFullScreen(true)
EVT_TOUCH_FIRST, EVT_TOUCH_BREAK, EVT_TOUCH_TAP, EVT_TOUCH_SLIDE = 9101, 9102, 9103, 9104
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
local flightConfig = fixture.module("lib/flight_config.lua")
fixture.modelSettings({
    armed = "L01",
    flightCount = 0,
    flight = flightConfig.resolve({ minFlightDuration = 1, disarmDuration = 1, countSource = "gv9" }),
}, path)
fixture.radio.fields.ch3 = { id = 306, name = "ch3" }
fixture.radio.values[306] = 0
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
    return state.messageLabel.properties.text
end
local function rows(state)
    local shown = {}
    for _, row in ipairs(state.rows) do
        if row.name and not row.hidden then
            shown[#shown + 1] = row
        end
    end
    return shown
end
-- The number of the highlighted flight: the one on the bar.
local function highlighted(state)
    local found
    for _, row in ipairs(rows(state)) do
        if row.fill.properties.color == lcd.getColor(COLOR_THEME_FOCUS) then
            assert(not found, "one row is highlighted")
            found = string.match(row.left.properties.text, "^Flight (%d+)")
            assert(row.left.properties.color == lcd.getColor(COLOR_THEME_PRIMARY2))
        end
    end
    return found
end
local function pressRow(row)
    fixture.tick(5)
    row.button.properties.press()
    callback()
end
local function choose(row, choice)
    local previous = fixture.lvglMock.menu()
    pressRow(row)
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
    local menu = choose(row, "Delete")
    pumpUntil(function()
        return fixture.lvglMock.confirm() ~= previous
    end, "the delete confirmation did not open")
    return fixture.lvglMock.confirm(), menu
end
local function pillText()
    local ui = context.debriefPill and context.debriefPill.ui
    if not ui or context.pillLayer.hidden then
        return nil
    end
    return ui.label.properties.text
end
local function barFlight()
    local bar = context.debriefBar
    return bar and bar.result and bar.result.flight
end
local function closed()
    return not context.debriefBrowse
        and not context.debriefSelected
        and not (context.debrief and context.debrief.shown)
        and not context.inputQueue
end
local function closeDebrief()
    input(EVT_VIRTUAL_EXIT)
    pumpUntil(closed, "the debrief did not close")
end
-- A tap on the middle of the bar, open or closed.
local function tapBar()
    local sheet = context.debrief
    local y = sheet and sheet.shown and -sheet.offset or context.zone.h - 12
    tap({ x = context.zone.w // 2, y = y })
end
-- The arrows sit at the ends of the open debrief's bar.
local function tapArrow(direction)
    local sheet = context.debrief
    local ui = context.debriefPill.ui
    assert(sheet.shown and ui.stepping, "the open bar has no arrows")
    local x = direction == "older" and ui.x or ui.x + ui.w - 12
    tap({ x = x, y = -sheet.offset })
end

pumpUntil(function()
    local owner = context.flightBroker
    return not context.stage and owner and owner:debriefOwner() == "owned"
end, "model settings did not link")

-- An empty archive explains itself.
local state = open()
assert(message(state) == "No saved flights for this model yet.", message(state))
assert(state.dialog and state.dialog.properties.title == "Debrief history", "the history is a native dialog")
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
local folder = state.folder
assert(string.find(folder, "/AEROGRID/debriefs/AGTEST/Default$"), folder)
-- The dialog's own close ends the history.
lvgl.close(state.dialog)
pumpUntil(function()
    return not context.debriefHistory
end, "closing the dialog did not end the history")

-- Saved files: three special rows on top, then flights 1 to 12.
local chartColumns = context.chartColumns
local view = fixture.module("lib/debrief_view.lua")
local archive = fixture.module("lib/debrief_archive.lua")
local codec = assert(loadfile(root .. "/src/WIDGETS/AeroGrid/lib/debrief_file.lua"))(chartColumns, view.range)
local files = assert(loadfile(root .. "/tests/support/debrief_files.lua"))()(codec, 2000)
local function waitFlight(number)
    pumpUntil(function()
        local state = context.debrief
        return state
            and state.shown
            and state.result.flight == number
            and not context.debriefHistoryModule.busy(context)
    end, "flight " .. number .. " did not open and settle")
    return context.debrief.result
end
local function flight(number, day, level, tileCount, minute)
    local columns = chartColumns.new(100, 1000, nil, { passive = true })
    for at = 0, 1000, 10 do
        columns:sample(at, 4.2 - at / 1500, false, false, 0)
    end
    local started = { year = 2026, mon = 12, day = day, hour = 10, min = minute or 0, sec = 0 }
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
assert(#state.names == 15 and #page == 15, "every flight has a row: " .. #page)
assert(not fstat(folder .. "/2026-12-21-100000.bin.tmp"), "an unfinished save is removed when listing")
-- Rows are edge to edge, one list row apart, like an EdgeTX list.
for index = 2, #page do
    local above, row = page[index - 1].button.properties, page[index].button.properties
    assert(row.y == above.y + state.rowHeight and row.w == state.box.properties.w + 4, "rows form a list")
end
assert(page[1].right.properties.text == "Saved by a newer AeroGrid" and page[1].enabled)
assert(page[3].left.properties.font == 0 and page[1].right.properties.font == 0, "wide rows use the standard font")
-- The list fills the dialog's unpadded body exactly, so the body never
-- scrolls.
local box = state.box.properties
assert(box.x == 0 and box.w == math.floor(context.zone.w * 0.8), "the list is as wide as the dialog")
assert(
    box.y + box.h == math.floor(context.zone.h * 0.8) - (lvgl.UI_ELEMENT_HEIGHT or 32),
    "the list is as tall as the dialog's body"
)
assert(page[2].right.properties.text == "Damaged" and page[2].enabled)
assert(
    page[1].left.properties.color == lcd.getColor(COLOR_THEME_DISABLED)
        and page[2].left.properties.color == lcd.getColor(COLOR_THEME_DISABLED),
    "unreadable flights stay dimmed even when their row menu is available"
)
assert(page[2].left.properties.text == "Dec 19, 10:00", "a damaged row is dated from its name")
assert(page[3].enabled and page[3].left.properties.text == "Flight 99  Dec 18, 10:00", page[3].left.properties.text)
assert(page[4].left.properties.text == "Flight 12  Dec 12, 10:00")
assert(page[4].accent.properties.color == context.theme.color.critical, "the worst level colors the row")

-- Open closes the history and puts the flight on the bar. A step past a
-- flight that fails to decode and unreadable rows leaves the current flight
-- open when there is no newer one to show.
choose(page[4], "Open")
waitFlight(12)
assert(not context.debriefHistory, "opening a flight closes the history")
assert(barFlight() == 12, "the opened flight takes the bar")
assert(context.debrief.arrows.newer, "the next header is readable before decoding")
tapArrow("newer")
waitFlight(12)
assert(not context.debrief.arrows.newer, "no usable newer flight remains")
closeDebrief()
assert(barFlight() == 12 and pillText() == "DEBRIEF READY (TAP TO OPEN)", "the flight stays on the bar")
state = open()
assert(highlighted(state) == "12", "the bar's flight is highlighted")
assert(rows(state)[3].right.properties.text == "Damaged")
assert(rows(state)[3].enabled and fstat(damagedPath), "a damaged file is kept and still has actions")
input(EVT_VIRTUAL_EXIT)
state = open()
assert(rows(state)[3].right.properties.text == "Damaged", "a failed open stays Damaged until restart")
input(EVT_VIRTUAL_EXIT)

-- Files removed by hand are skipped: one before listing, one before it's opened.
local function rowOf(number)
    for _, row in ipairs(rows(state)) do
        if string.find(row.left.properties.text, "^Flight " .. number .. " ") then
            return row
        end
    end
end
local function firstFlight()
    return string.match(rows(state)[1].left.properties.text, "^Flight (%d+)")
end
os.remove(paths[9])
state = open()
assert(#state.names == 14 and not rowOf(9), "a file removed before listing isn't shown")
os.remove(paths[11])
choose(rowOf(11), "Open")
pumpUntil(settled)
assert(context.debriefHistory == state and not context.debriefSelected, "the history stays open")
assert(#state.names == 13 and not rowOf(11) and #rows(state) == 13, "a removed file is dropped when opened")

-- Opening a flight shows loading progress on the bar, then its debrief; the
-- flight stays on the bar once closed, and a tap on the bar opens it again.
local progress = {}
choose(rowOf(10), "Open")
pumpUntil(function()
    local pill = context.debriefPill
    if pill and pill.progress then
        progress[#progress + 1] = pill.progress
    end
    return context.debrief and context.debrief.shown
end, "the flight did not open")
assert(#progress > 0 and progress[#progress] >= 50, "loading shows progress")
assert(context.debrief.result.flight == 10 and not context.debriefHistory)
waitFlight(10)
assert(pillText() == "DEBRIEF (TAP TO CLOSE, LONG-TAP TO DISMISS)", tostring(pillText()))
tapBar()
pumpUntil(closed, "a tap on the open bar did not close it")
assert(barFlight() == 10 and pillText() == "DEBRIEF READY (TAP TO OPEN)")
tapBar()
waitFlight(10)

-- Holding the open bar dismisses it, but not after a slide, and not on a
-- tap. The flight's file stays in the history.
local hold = { x = context.zone.w // 2, y = 4 - context.debrief.offset }
fixture.tick(5)
callback(EVT_TOUCH_FIRST, hold)
fixture.tick(5)
callback(EVT_TOUCH_SLIDE, { x = hold.x + 60, y = hold.y })
fixture.tick(200)
callback()
assert(context.debrief.shown and barFlight() == 10, "a slide is no long press")
input(EVT_TOUCH_BREAK, hold)
assert(context.debrief.shown, "releasing a slide doesn't close the debrief")
if context.debrief.offset > 0 then
    input(EVT_VIRTUAL_PREV)
end
hold.y = 4 - context.debrief.offset
fixture.tick(5)
callback(EVT_TOUCH_FIRST, hold)
fixture.tick(140)
callback()
assert(context.debrief.shown, "a shorter hold does nothing yet")
fixture.tick(10)
callback()
pumpUntil(function()
    return closed() and not pillText()
end, "a long press did not dismiss the bar")
assert(context.debriefBar and not context.debriefBar.result, "the bar is dismissed")
input(EVT_TOUCH_BREAK, hold)
pumpUntil(closed)
assert(not pillText() and not context.debriefBrowse, "releasing after the dismissal opens nothing")
assert(fstat(paths[10]), "dismissing keeps the saved flight")

-- Close still works while a flight loads, and closes its file.
local bigPath, big = flight(50, 26, nil, 8)
fixture.writeFile(bigPath, big)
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
choose(rows(state)[1], "Open")
pumpUntil(function()
    local selected = context.debriefSelected
    return selected and selected.progress > 0
end, "the flight did not start loading")
assert(handles == 1 and not context.debriefSelected.result, "still decoding")
fixture.tick(5)
callback(EVT_VIRTUAL_EXIT)
pumpUntil(function()
    return not context.debriefBrowse
end, "Exit did not work while loading")
assert(not context.debriefSelected and handles == 0, "cancelling closes the file: " .. handles)
assert(not pillText(), "a cancelled flight doesn't take the bar")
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
choose(rows(state)[1], "Open")
pumpUntil(function()
    local selected = context.debriefSelected
    return selected and selected.progress > 0
end, "the flight did not start loading again")
context.dashboardLifecycle.retirePage(context)
assert(handles == 0, "retiring the page closes the file: " .. handles)
assert(not context.debriefSelected and not context.debriefBrowse, "retiring the page ends the history")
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
    return file, contents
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
assert(state.box.properties.y == state.lineHeight, "the status line pushes the list down")
for _, row in ipairs(rows(state)) do
    assert(not row.enabled, "rows wait for the save")
end
saveFlight(13, 25)
os.remove(unfinished)
pending = false
fixture.tick(60)
pumpUntil(settled)
assert(#state.names == 14 and firstFlight() == "13" and rows(state)[1].enabled)
assert(state.box.properties.y == 0 and state.status.properties.text == "", "the list starts under the title")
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
-- A save that starts before a row's press is handled opens nothing.
local before = fixture.lvglMock.menu()
pending = true
pressRow(rows(state)[1])
pumpUntil(settled)
assert(fixture.lvglMock.menu() == before and not context.debriefSelected, "no flight opens while a save runs")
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
-- A save starting after the confirmation opens prevents the removal.
local prompt = askDelete(rows(state)[1])
pending = true
prompt.confirm()
pumpUntil(settled)
assert(fstat(folder .. "/2026-12-27-100000.bin") and firstFlight() == "14")
assert(state.status.properties.text == "Saving a flight...")
pending = false
fixture.tick(60)
pumpUntil(settled)
-- A save while a flight opened from the history is shown is listed next time.
choose(rows(state)[2], "Open")
waitFlight(13)
pending = true
fixture.tick(60)
callback()
local latestPath, latestBytes = saveFlight(15, 28)
pending = false
fixture.tick(60)
callback()
closeDebrief()
state = open()
assert(#state.names == 16 and firstFlight() == "15", "a save during an opened flight is listed")
owner.debriefSaves = saves
input(EVT_VIRTUAL_EXIT)

-- A new latest takes the bar. Stepping from a flight opened from the history
-- reuses the latest and recently decoded flights, and each step puts the
-- flight on the bar.
local runtime = context.serviceRuntime
local recorder = runtime.byId.debrief
local latest = files.decode(latestBytes)
latest.saveAttempted, latest.savedPath = true, latestPath
latest.savedSize = 55 * 1024
local published = latest
local stub = {
    generation = 1000,
    result = function()
        return published
    end,
}
runtime.byId.debrief = stub
pumpUntil(function()
    return pillText() ~= nil and context.debrief and context.debrief.result == latest
end, "the new latest did not take the bar")
local opens, sizes, predecode = {}, {}, nil
local realOpen, realStat = io.open, fstat
io.open = function(file, mode)
    opens[file] = (opens[file] or 0) + 1
    if predecode then
        predecode(file)
    end
    return realOpen(file, mode)
end
fstat = function(file)
    local info = realStat(file)
    if info and sizes[file] then
        info.size = sizes[file]
    end
    return info
end
state = open()
assert(pillText() == nil, "no bar over the history")
-- Only reads that open flights count, not the rows' header reads.
for file in pairs(opens) do
    opens[file] = nil
end
local previousPath, previousBytes = flight(14, 27)
local flight13, flight13Bytes = flight(13, 25)
sizes[previousPath], sizes[flight13], sizes[paths[12]] = 62 * 1024, 9 * 1024, 62 * 1024
choose(rows(state)[2], "Open")
local previous = waitFlight(14)
local previousReads = assert(opens[previousPath])
input(EVT_VIRTUAL_NEXT)
assert(context.debrief.result == previous, "the virtual next key scrolls rather than switching flights")
if context.debrief.offset > 0 then
    input(EVT_VIRTUAL_PREV)
end
tapArrow("newer")
assert(waitFlight(15) == latest and not opens[latestPath], "the latest is reused without opening its file")
assert(not context.debrief.arrows.newer and context.debrief.arrows.older)
tapArrow("older")
assert(waitFlight(14) == previous and opens[previousPath] == previousReads, "a revisit reuses the decoded result")
assert(context.debriefBar.result == previous, "a step puts the flight on the bar")
local previousName = string.match(previousPath, "[^/]+$")
local function nav()
    return context.debriefBrowse.nav
end
tapArrow("older")
local nearby = waitFlight(13)
assert(nav().cache[previousName], "two archived flights fit beside the latest by file size")
local evictedBeforeOpen, stepFreed
predecode = function(file)
    local browse = context.debriefBrowse
    if file == paths[12] and browse and browse.nav.from and stepFreed == nil then
        evictedBeforeOpen = not browse.nav.cache[previousName]
        stepFreed = not browse.nav.from.result and not context.debrief
    end
end
tapArrow("older")
waitFlight(12)
predecode = nil
assert(evictedBeforeOpen, "reserve evicts before opening a cache miss")
assert(stepFreed, "a step lets go of the previous flight and its view before decoding")
tapArrow("newer")
assert(waitFlight(13) == nearby, "byte-based eviction keeps the smaller recent flight")
tapArrow("newer")
assert(
    waitFlight(14) ~= previous and opens[previousPath] > previousReads,
    "revisiting an evicted flight opens its file"
)
previousReads = opens[previousPath]
local shown = context.debrief.result

-- Leaving while a step loads keeps the flight last shown on the bar, and a
-- saved latest off the bar lets go of its charts.
context.debriefHistoryModule.step(context, 1)
pumpUntil(function()
    return context.debriefBrowse.nav.from and not (context.debrief and context.debrief.shown)
end, "the step did not reach loading")
fixture.tick(5)
callback(EVT_VIRTUAL_EXIT)
pumpUntil(closed, "Exit did not end the step")
assert(context.debriefBar.result == shown and pillText(), "the bar keeps the flight last shown")
assert(latest.released and not latest.tiles, "the latest off the bar is released")
-- The flight on the bar isn't read again when opened from the history.
state = open()
previousReads = opens[previousPath]
choose(rows(state)[2], "Open")
assert(waitFlight(14) == shown and opens[previousPath] == previousReads, "the bar's flight is reused")
tapArrow("older")
local here = waitFlight(13)

-- When the heap estimate doesn't fit, cached flights go, then the saved
-- flights held for the bar; the flight loads anyway. A held flight without
-- its file stays in memory.
local realCollect, full = collectgarbage, nil
local function squeeze(predicate)
    full = predicate
    _G.collectgarbage = function(option, ...)
        if option == "count" and full and full() then
            return 1e6
        end
        return realCollect(option, ...)
    end
end
local function unsqueeze()
    _G.collectgarbage, full = realCollect, nil
end
local seen
predecode = function()
    local browse = context.debriefBrowse
    if browse and browse.nav.from then
        seen = { recent = #browse.nav.recent, released = here.released }
    end
end
squeeze(function()
    return true
end)
os.remove(flight13)
tapArrow("older")
local twelve = waitFlight(12)
fixture.writeFile(flight13, flight13Bytes)
assert(seen.recent == 0 and not seen.released and here.tiles, "a flight without its file stays in memory")
predecode = function()
    local browse = context.debriefBrowse
    if browse and browse.nav.from then
        seen = { recent = #browse.nav.recent, released = twelve.released }
    end
end
tapArrow("older")
waitFlight(10)
unsqueeze()
predecode = nil
assert(seen.recent == 0 and seen.released and twelve.tiles == nil, "with nothing left to free the flight still opens")
closeDebrief()
assert(barFlight() == 10)
-- The released latest is read back from its file when opened.
state = open()
choose(rows(state)[1], "Open")
pumpUntil(function()
    return context.debriefSelected or context.debrief and context.debrief.shown
end, "the released latest did not start loading")
assert(context.debriefSelected.reload == latest, "the released latest loads from its file")
assert(waitFlight(15) == latest and latest.tiles and not latest.released, "the latest is back in memory")
closeDebrief()
assert(context.debriefBar.result == latest and context.debrief.result == latest, "the reloaded latest stays built")
io.open, fstat = realOpen, realStat

-- Deleting a flight that isn't on the bar leaves the bar; deleting the
-- flight on the bar removes it.
state = open()
choose(rows(state)[2], "Open")
waitFlight(14)
closeDebrief()
state = open()
prompt = askDelete(rows(state)[1])
prompt.confirm()
pumpUntil(settled)
assert(not fstat(latestPath) and firstFlight() == "14")
input(EVT_VIRTUAL_EXIT)
pumpUntil(function()
    return pillText()
end, "deleting another flight leaves the bar")
assert(barFlight() == 14, "deleting another flight leaves the bar")
state = open()
assert(highlighted(state) == "14", "the highlight follows the bar")
prompt = askDelete(rows(state)[1])
prompt.confirm()
pumpUntil(settled)
assert(not fstat(previousPath))
input(EVT_VIRTUAL_EXIT)
pumpUntil(function()
    return not context.debriefHistory and not pillText()
end, "deleting the bar's flight did not remove the bar")
fixture.writeFile(previousPath, previousBytes)
local function republish()
    fixture.writeFile(latestPath, latestBytes)
    latest = files.decode(latestBytes)
    latest.saveAttempted, latest.savedPath, latest.savedSize = true, latestPath, 55 * 1024
    published = latest
    stub.generation = stub.generation + 1
    pumpUntil(function()
        return pillText() ~= nil and context.debrief and context.debrief.result == latest
    end, "the republished latest did not return")
end
republish()

-- From the latest on the bar, a step skips a flight that fails to decode.
local function barBrowse()
    pumpUntil(function()
        return pillText() ~= nil and context.debrief and context.debriefModule.ready(context.debrief)
    end, "the latest bar was not ready")
    tapBar()
    assert(waitFlight(15) == latest)
    return context.debriefBrowse
end
local function corrupt(file, bytes)
    local last = string.byte(bytes, #bytes)
    fixture.writeFile(file, string.sub(bytes, 1, -2) .. string.char((last + 1) % 256))
end
barBrowse()
corrupt(previousPath, previousBytes)
tapArrow("older")
assert(waitFlight(13) ~= latest, "a step from the latest skips a damaged flight to the next older one")
fixture.writeFile(previousPath, previousBytes)
context.flightFactory.debriefDamaged[previousPath] = nil
closeDebrief()
republish()

-- A step that releases the latest and finds nothing reloads the latest.
local reloads = 0
local function failOlder(onOpen)
    local browse = barBrowse()
    local ops, gone = browse.ops, {}
    local open, stat = ops.open, ops.stat
    ops.open = function(file, mode)
        if file == latestPath then
            reloads = reloads + 1
            return open(file, mode)
        end
        onOpen(file)
        gone[file] = true
    end
    ops.stat = function(file)
        if not gone[file] then
            return stat(file)
        end
    end
    squeeze(function()
        return true
    end)
    tapArrow("older")
    return function()
        unsqueeze()
        ops.open, ops.stat = open, stat
    end
end
local restore = failOlder(function() end)
assert(waitFlight(15) == latest, "the released latest did not come back")
restore()
assert(reloads > 0 and latest.tiles and not latest.released, "falling back to a released latest reloads it")
closeDebrief()

-- A step from a failed latest that finds nothing closes instead of reselecting it.
restore = failOlder(function()
    context.debriefFailure = latest
end)
pumpUntil(function()
    return not context.debriefBrowse and not context.debriefSelected
end, "a step from a failed latest did not close")
restore()
assert(#context.errors == 0, "a failed latest isn't reselected")
republish()

-- A released latest whose file is damaged reports why it can't reload.
state = open()
choose(rows(state)[2], "Open")
waitFlight(14)
closeDebrief()
assert(latest.released, "the latest off the bar is released")
corrupt(latestPath, latestBytes)
state = open()
choose(rows(state)[1], "Open")
pumpUntil(function()
    return context.debriefSelected
end, "the damaged latest did not start loading")
pumpUntil(function()
    return not context.debriefBrowse and not context.debriefSelected
end, "a damaged released latest did not go")
local notice = context.errors[#context.errors]
assert(notice and string.find(notice, latestPath, 1, true), "a damaged released latest reports an error")
assert(context.debriefFailure == latest and barFlight() == 14, "the bar keeps its flight")
context.flightFactory.debriefDamaged[latestPath] = nil
republish()

-- Deleting asks first, and a failed deletion keeps the file.
state = open()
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
assert(not pillText(), "deleting the latest on the bar removes the bar")
state = open()
choose(rows(state)[1], "Open")
waitFlight(14)
assert(not context.debrief.arrows.newer, "the deleted latest isn't an arrow target")
tapArrow("older")
waitFlight(13)
-- A step that finds nothing reopens the flight it came from.
local browse = context.debriefBrowse
local gone, reopened = {}, 0
here = context.debrief.result
local browseStat, browseOpen = browse.ops.stat, browse.ops.open
browse.ops.open = function(file, mode)
    if file == flight13 then
        reopened = reopened + 1
        return browseOpen(file, mode)
    end
    gone[file] = true
end
browse.ops.stat = function(file)
    if not gone[file] then
        return browseStat(file)
    end
end
squeeze(function()
    return #browse.nav.recent > 0
end)
tapArrow("older")
pumpUntil(function()
    local sheet = context.debrief
    return reopened > 0
        and sheet
        and sheet.shown
        and not browse.nav.from
        and not context.debriefHistoryModule.busy(context)
end, "the failed step did not return to the previous flight")
unsqueeze()
browse.ops.stat, browse.ops.open = browseStat, browseOpen
assert(context.debrief.result == here and here.tiles, "the previous flight on the bar is read back from its file")
os.remove(previousPath)
tapArrow("newer")
waitFlight(13)
assert(
    not context.debrief.arrows.newer and not context.debriefBrowse.nav.cache[previousName],
    "a cached flight removed by hand cannot be reopened"
)
closeDebrief()
assert(barFlight() == 13 and pillText(), "closing leaves the last flight on the bar")
fixture.writeFile(previousPath, previousBytes)

-- A flight that couldn't be saved is the newest step; dismissing it leaves
-- nothing behind.
local unsaved = files.decode(latestBytes)
unsaved.saveAttempted, unsaved.saveError = true, "Cannot save the debrief."
published = unsaved
stub.generation = stub.generation + 1
state = open()
choose(rows(state)[1], "Open")
waitFlight(14)
tapArrow("newer")
assert(waitFlight(15) == unsaved, "a failed save is the newest target")
-- A step from the live latest keeps no result and falls back to the latest.
browse = context.debriefBrowse
local liveOpen, liveStat, liveGone, stubbed = browse.ops.open, browse.ops.stat, {}, false
browse.ops.open = function(file)
    local from = browse.nav and browse.nav.from
    stubbed = stubbed or from ~= nil and from.live and from.result == nil
    liveGone[file] = true
end
browse.ops.stat = function(file)
    if not liveGone[file] then
        return liveStat(file)
    end
end
browse.nav.cache, browse.nav.recent, browse.nav.bytes = {}, {}, 0
tapArrow("older")
pumpUntil(function()
    local sheet = context.debrief
    return sheet
        and sheet.shown
        and sheet.result == unsaved
        and not browse.nav.from
        and not context.debriefHistoryModule.busy(context)
end, "the failed step did not return to the live latest")
browse.ops.open, browse.ops.stat = liveOpen, liveStat
assert(stubbed and next(liveGone), "a step from the live latest keeps no result")
local point = { x = context.zone.w // 2, y = 4 - context.debrief.offset }
fixture.tick(5)
callback(EVT_TOUCH_FIRST, point)
fixture.tick(150)
callback()
pumpUntil(function()
    return closed() and not pillText()
end, "a long press did not dismiss the unsaved flight")
input(EVT_TOUCH_BREAK, point)
assert(not context.debriefHistoryModule.state(context) and not pillText(), "the unsaved flight is gone")
state = open()
assert(not highlighted(state), "no row is highlighted without a bar")
input(EVT_VIRTUAL_EXIT)
runtime.byId.debrief = recorder
-- Prime the recording session with a bench arm/disarm before publishing the fixture result.
fixture.radio.rssi = 0
fixture.radio.logicalSwitches[1] = true
pumpUntil(function()
    return recorder.session.segment > 0
end, "the bench arm did not start a recording segment")
fixture.radio.logicalSwitches[1] = false
pumpUntil(function()
    return recorder.armSeen > 0
end, "the recorder did not see the bench disarm")
recorder.latest = unsaved
pumpUntil(function()
    return pillText()
        and context.debrief
        and context.debrief.result == unsaved
        and context.debriefModule.ready(context.debrief)
end, "the live recorder's bar did not return")
tapBar()
waitFlight(15)
tapArrow("older")
waitFlight(14)
fixture.radio.logicalSwitches[1] = true
pumpUntil(function()
    return not recorder:result()
end, "the arm did not clear the live recorder")
pumpUntil(function()
    return not context.debriefBrowse and not context.debriefSelected and not context.debrief and not pillText()
end, "arming must close a browse and drop the bar")
fixture.radio.logicalSwitches[1] = false
fixture.radio.rssi = 80

-- A flight opened from the history while a new one is being captured gives
-- way to the new latest once it's saved.
fixture.radio.logicalSwitches[1] = true
pumpUntil(function()
    return context.flightBroker.state.active
end, "the flight did not start")
for _ = 1, 30 do
    fixture.tick(5)
    callback()
end
state = open()
-- Hold the capture, with no slots for its work, until the flight is opened.
local capture, stalled = recorder.update, true
function recorder:update(now, slots)
    if stalled then
        if self.job then
            return 1, true
        end
        return capture(self, now, 0)
    end
    return capture(self, now, slots)
end
fixture.radio.logicalSwitches[1], fixture.radio.rssi = false, 0
pumpUntil(function()
    return recorder.job
end, "the capture did not start")
local function openFromHistory()
    choose(rows(state)[2], "Open")
    pumpUntil(function()
        local sheet = context.debrief
        return sheet
            and sheet.shown
            and context.debriefBar
            and sheet.result == context.debriefBar.result
            and not context.debriefHistoryModule.busy(context)
    end, "the flight did not open from the history")
    return context.debrief.result
end
local opened = openFromHistory()
assert(recorder.job, "the flight opened while the new one was captured")
stalled = false
recorder.update = nil
pumpUntil(function()
    local latest, sheet = recorder:result(), context.debrief
    return latest and latest.savedPath and pillText() and sheet and sheet.result == latest and not sheet.shown
end, "the new latest did not take the bar")
assert(opened ~= recorder:result() and not context.debriefBrowse, "the opened flight gave way")
local capturedPath = recorder:result().savedPath
fixture.radio.rssi = 80

-- Holding an arrow of the open bar doesn't dismiss it.
state = open()
opened = openFromHistory()
local arrow = { x = context.debriefPill.ui.x, y = -context.debrief.offset }
fixture.tick(5)
callback(EVT_TOUCH_FIRST, arrow)
for _ = 1, 40 do
    fixture.tick(5)
    callback()
end
assert(context.debrief.shown and pillText(), "a hold on an arrow dismissed the bar")
input(EVT_TOUCH_BREAK, arrow)
pumpUntil(function()
    local sheet = context.debrief
    return sheet and sheet.shown and not context.debriefHistoryModule.busy(context)
end, "the arrow release did not settle")
assert(pillText() and context.debriefBar and context.debriefBar.result, "the bar stays after a hold on an arrow")
opened = context.debrief.result
closeDebrief()

-- The bar's flight goes on a session reset, a model change and a layout
-- change.
local function barGone(message)
    pumpUntil(function()
        local sheet = context.debrief
        return not pillText() or sheet and sheet.result ~= opened and context.debriefModule.ready(sheet)
    end, message)
end
context.sessionResetPending = true
barGone("a session reset left the flight on the bar")
-- A reset while the history is open takes the highlight off the bar's flight.
local function highlighted()
    for _, row in ipairs(rows(state)) do
        if row.current then
            return row
        end
    end
end
state = open()
opened = openFromHistory()
closeDebrief()
state = open()
assert(highlighted(), "the bar's flight is highlighted")
context.sessionResetPending = true
pumpUntil(function()
    return not context.debriefBar and settled()
end, "the reset did not settle")
assert(context.debriefHistory == state and not highlighted(), "the highlight outlived the bar")
input(EVT_VIRTUAL_EXIT)
local function relinked()
    pumpUntil(function()
        local owner = context.flightBroker
        return not context.stage and not context.reloadState and owner and owner:debriefOwner() == "owned"
    end, "model settings did not link again")
end
state = open()
opened = openFromHistory()
closeDebrief()
local modelFile = fixture.radio.modelFilename
fixture.radio.modelFilename = "other.yml"
barGone("a model change left the flight on the bar")
fixture.radio.modelFilename = modelFile
relinked()
state = open()
opened = openFromHistory()
closeDebrief()
-- A layout change also replaces the recorder, so the old bar is given the
-- new recorder and generation: only its layout tells it apart.
local stale = context.debriefBar
fixture.writeFile(path .. "layouts/Other.yaml", layout)
definition.update(context, { Layout = "Other", Theme = "modern-dark" })
relinked()
local other = context.serviceRuntime.byId.debrief
stale.service, stale.generation = other, other.generation
context.debriefBar = stale
barGone("a layout change left the flight on the bar")
assert(not context.debriefBar, "a layout change keeps the bar's flight")
definition.update(context, { Layout = "Default", Theme = "modern-dark" })
relinked()
os.remove(capturedPath)

local live = context.serviceRuntime.byId.debrief

-- A hold ends with the view it started on: a view rebuilt during the hold
-- isn't dismissed.
local function publish()
    local result = files.decode(latestBytes)
    result.saveAttempted, result.saveError = true, "Cannot save the debrief."
    live.latest, live.generation = result, live.generation + 1
    pumpUntil(function()
        local sheet = context.debrief
        return pillText() and sheet and sheet.result == result and context.debriefModule.ready(sheet)
    end, "the published latest did not take the bar")
    return result
end
local latestShown = publish()
tapBar()
waitFlight(15)
point = { x = context.zone.w // 2, y = 4 - context.debrief.offset }
fixture.tick(5)
callback(EVT_TOUCH_FIRST, point)
assert(context.debriefHold, "the hold did not start")
local held = context.debrief
held.stale = true
pumpUntil(function()
    return context.debrief ~= held
end, "the held view was not rebuilt")
fixture.tick(150)
callback()
input(EVT_TOUCH_BREAK, point)
pumpUntil(function()
    local sheet = context.debrief
    return live:result() ~= latestShown
        or sheet and sheet.result == latestShown and context.debriefModule.ready(sheet) and pillText()
end, "the rebuilt view did not return")
assert(live:result() == latestShown and not context.debriefBar, "a hold from a rebuilt view dismissed the flight")
if context.debrief.shown then
    closeDebrief()
end

-- A new latest that arrives during a hold, while a theme change rebuilds the
-- dashboard, is neither dismissed nor dropped.
tapBar()
pumpUntil(function()
    local sheet = context.debrief
    return sheet and sheet.shown and not context.debriefHistoryModule.busy(context)
end, "the debrief did not reopen")
point = { x = context.zone.w // 2, y = 4 - context.debrief.offset }
fixture.tick(5)
callback(EVT_TOUCH_FIRST, point)
assert(context.debriefHold, "the hold did not start")
local holdStart = getTime()
definition.update(context, { Layout = "Default", Theme = "modern-light" })
local recorderNow
pumpUntil(function()
    recorderNow = context.serviceRuntime and context.serviceRuntime.byId.debrief
    return recorderNow and recorderNow ~= live and not context.stage and not context.reloadState
end, "the theme change did not finish")
assert(getTime() - holdStart < context.gesture.LONG_PRESS, "the reload outlasted the hold")
local arrived = files.decode(latestBytes)
arrived.saveAttempted, arrived.saveError = true, "Cannot save the debrief."
recorderNow.latest, recorderNow.generation = arrived, recorderNow.generation + 1
while getTime() - holdStart <= context.gesture.LONG_PRESS + 10 do
    fixture.tick(5)
    callback()
end
input(EVT_TOUCH_BREAK, point)
pumpUntil(function()
    local sheet = context.debrief
    return recorderNow:result() ~= arrived
        or pillText() and sheet and sheet.result == arrived and context.debriefModule.ready(sheet)
end, "the new latest did not take the bar")
assert(recorderNow:result() == arrived, "a hold dismissed the new latest that arrived during it")

-- A recreated recorder with the same generation drops the bar's flight.
state = open()
opened = openFromHistory()
closeDebrief()
context.serviceRuntime.byId.debrief = {
    generation = context.debriefBar.generation,
    result = function() end,
}
barGone("a recreated recorder left the flight on the bar")
assert(not context.debriefBar, "a recreated recorder keeps the bar's flight")
context.serviceRuntime.byId.debrief = recorderNow

-- The history closes once Model settings no longer own the debriefs.
state = open()
local broker = context.flightFactory.broker
broker.debriefOwner = function()
    return "none"
end
pumpUntil(function()
    return not context.debriefHistory
end, "the history stayed open after Model settings unlinked")
broker.debriefOwner = nil

-- A folder that exists but can't be listed shows a read error.
fixture.radio.unreadable = { [folder] = true }
state = open()
assert(message(state) == "Cannot read saved flights from the SD card.", message(state))
fixture.radio.unreadable = nil
input(EVT_VIRTUAL_EXIT)

-- After a reboot the saved flights are listed again, here on a 320x240
-- screen, and there's no debrief bar.
definition = fixture.module("main.lua")
local small = { x = 0, y = 0, w = 320, h = 240 }
context = fixture.createLoaded(small, { Layout = "Default", Theme = "modern-dark" }, path, definition)
pumpUntil(function()
    local broker = context.flightBroker
    return not context.stage and broker and broker:debriefOwner() == "owned"
end, "model settings did not link after reboot")
assert(not pillText() and not context.debriefBar, "no debrief bar after a restart")
state = open()
assert(#state.names == 15 and rows(state)[1].left.properties.text == "Flight 14  Dec 27, 10:00")
-- Narrow rows use the small font, a reason too wide even for that is
-- shortened, and every text fits its label without wrapping.
local reasons = {}
for _, row in ipairs(rows(state)) do
    local left, right = row.left.properties, row.right.properties
    assert(right.x + right.w <= state.box.properties.w - 12 and left.x + left.w <= right.x, "row labels overlap")
    for _, label in ipairs({ left, right }) do
        assert(row.header.reason or label.font == SMLSIZE, "narrow flight rows use the small font: " .. label.text)
        assert(lcd.sizeText(label.text, label.font) <= label.w, '"' .. label.text .. '" does not fit')
    end
    reasons[right.text] = true
end
assert(reasons["Newer AeroGrid"] and reasons.Damaged, "a reason too wide for the small font is shortened")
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

-- Rows are added in batches as scrolling nears the last one.
for minute = 1, 30 do
    local file, bytes = flight(200 + minute, 2, nil, nil, minute)
    fixture.writeFile(file, bytes)
end
state = open()
assert(#state.names == 44 and #rows(state) == 20, "the first rows show straight away: " .. #rows(state))
state.box.properties.scrolled(0, 40)
pumpUntil(settled)
assert(#rows(state) == 20, "a short scroll adds no rows")
local spacing = state.rowHeight
state.box.properties.scrolled(0, 20 * spacing - 2 * state.boxHeight)
pumpUntil(settled)
assert(#rows(state) == 40, "scrolling near the last row adds more: " .. #rows(state))
state.box.properties.scrolled(0, 40 * spacing - 2 * state.boxHeight)
pumpUntil(settled)
assert(#rows(state) == 44, "every flight is reachable")
input(EVT_VIRTUAL_EXIT)

print("  debrief history worst callback " .. worst)
assert(worst < 17500, "history callback exceeded budget: " .. worst)
