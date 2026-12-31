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
local function tapArrow(direction)
    local sheet = context.debrief
    local arrow = assert(sheet.arrows[direction])
    tap({ x = arrow.x, y = arrow.y + sheet.ui.content.properties.y + view.TOP - sheet.offset })
end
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

-- A step past a flight that fails to decode and unreadable rows leaves the
-- current flight open when there is no newer one to show.
choose(page[4].rect, "Open")
waitFlight(12)
assert(context.debrief.arrows.newer.enabled, "the next header is readable before decoding")
tapArrow("newer")
waitFlight(12)
assert(not context.debrief.arrows.newer.enabled, "no usable newer flight remains")
input(EVT_VIRTUAL_EXIT)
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
latest.saveAttempted, latest.savedPath = true, latestPath
latest.savedSize = 55 * 1024
local published = latest
runtime.byId.debrief = {
    result = function()
        return published
    end,
}
pumpUntil(function()
    return pillText() ~= nil
end, "the latest pill did not show")
state = open()
assert(pillText() == nil, "no latest pill over the history")
local opens, openSaved = {}, state.ops.open
local predecode
state.ops.open = function(file, mode)
    opens[file] = (opens[file] or 0) + 1
    if predecode then
        predecode(file)
    end
    return openSaved(file, mode)
end
local previousPath, previousBytes = flight(14, 27)
local flight13 = flight(13, 25)
local statSaved = state.ops.stat
local sizes = { [previousPath] = 62 * 1024, [flight13] = 9 * 1024, [paths[12]] = 62 * 1024 }
state.ops.stat = function(file)
    local info = statSaved(file)
    if info and sizes[file] then
        info.size = sizes[file]
    end
    return info
end
choose(rows(state)[2].rect, "Open")
local previous = waitFlight(14)
local previousReads = assert(opens[previousPath])
input(EVT_VIRTUAL_NEXT)
assert(context.debrief.result == previous, "the virtual next key scrolls rather than switching flights")
if context.debrief.offset > 0 then
    input(EVT_VIRTUAL_PREV)
end
tapArrow("newer")
assert(waitFlight(15) == latest and not opens[latestPath], "the latest is reused without opening its file")
assert(not context.debrief.arrows.newer.enabled and context.debrief.arrows.older.enabled)
tapArrow("older")
assert(waitFlight(14) == previous and opens[previousPath] == previousReads, "a revisit reuses the decoded result")
local previousName = string.match(previousPath, "[^/]+$")
tapArrow("older")
local nearby = waitFlight(13)
assert(state.nav.cache[previousName], "two archived flights fit beside the latest by file size")
local evictedBeforeOpen, stepFreed
predecode = function(file)
    if file == paths[12] and state.nav.from and stepFreed == nil then
        evictedBeforeOpen = not state.nav.cache[previousName]
        stepFreed = not state.nav.from.result and not context.debrief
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

-- A tap at the hidden Close button while switching returns to the same page.
context.debriefHistoryModule.step(context, 1)
pumpUntil(function()
    return state.nav.from and not (context.debrief and context.debrief.shown)
end, "the step did not reach loading")
local close = state.closeButton.rect
local closeTap = { x = close.x + 4, y = close.y + 4 }
context.debriefHistoryModule.handle(context, EVT_TOUCH_FIRST, closeTap)
context.debriefHistoryModule.handle(context, EVT_TOUCH_BREAK, closeTap)
pumpUntil(settled)
assert(context.debriefHistory == state and not context.debriefSelected, "closing a step returns to history")

assert(not state.nav and pillText() == nil, "back on the history without the browsing cache or latest pill")
choose(rows(state)[2].rect, "Open")
assert(waitFlight(14) ~= previous and opens[previousPath] > previousReads, "a new view starts a fresh cache")
tapArrow("older")
waitFlight(13)
-- When the heap estimate doesn't fit, cached flights go, then a saved latest
-- is released; the flight loads anyway.
local realCollect, full, seen = collectgarbage, nil, nil
_G.collectgarbage = function(option, ...)
    if option == "count" and full and full() then
        return 1e6
    end
    return realCollect(option, ...)
end
predecode = function()
    if state.nav.from then
        seen = { recent = #state.nav.recent, released = latest.released }
    end
end
full = function()
    return true
end
os.remove(latestPath)
tapArrow("older")
waitFlight(12)
fixture.writeFile(latestPath, latestBytes)
assert(seen.recent == 0 and not seen.released and latest.tiles, "a latest without its file stays in memory")
full = function()
    return true
end
tapArrow("older")
waitFlight(11)
_G.collectgarbage, full, predecode = realCollect, nil, nil
assert(seen.recent == 0 and seen.released and latest.tiles == nil, "with nothing left to free the flight still opens")
input(EVT_VIRTUAL_EXIT)
pumpUntil(settled)
input(EVT_VIRTUAL_EXIT)
pumpUntil(function()
    return pillText() ~= nil and not context.debrief
end, "the released latest keeps its pill")
local function tapLatest()
    tap({ x = context.debriefPill.ui.x, y = context.zone.h - 8 })
end
tapLatest()
pumpUntil(function()
    local text = pillText()
    return text and string.find(text, "PREPARING")
end, "the released latest did not prepare")
assert(context.debriefSelected.reload == latest, "the released latest loads from its file")
assert(waitFlight(15) == latest and latest.tiles and not latest.released, "the latest is back in memory")
input(EVT_VIRTUAL_EXIT)
pumpUntil(function()
    return not context.debriefBrowse and context.debrief and context.debrief.result == latest
end, "the reloaded latest stays built")

-- A released latest whose file is deleted goes away quietly, like a deleted flight.
local function releaseByStep()
    state = open()
    choose(rows(state)[2].rect, "Open")
    waitFlight(14)
    full = function()
        return true
    end
    _G.collectgarbage = function(option, ...)
        if option == "count" and full and full() then
            return 1e6
        end
        return realCollect(option, ...)
    end
    tapArrow("older")
    waitFlight(13)
    _G.collectgarbage, full = realCollect, nil
    assert(latest.released, "the step did not release the latest")
    input(EVT_VIRTUAL_EXIT)
    pumpUntil(settled)
end
local function republish()
    fixture.writeFile(latestPath, latestBytes)
    latest = files.decode(latestBytes)
    latest.saveAttempted, latest.savedPath, latest.savedSize = true, latestPath, 55 * 1024
    published = latest
    pumpUntil(function()
        return pillText() ~= nil and context.debrief and context.debrief.result == latest
    end, "the republished latest did not return")
end
releaseByStep()
prompt = askDelete(rows(state)[1])
prompt.confirm()
pumpUntil(settled)
input(EVT_VIRTUAL_EXIT)
pumpUntil(function()
    return not context.debriefHistory
end)
fixture.tick(60)
callback()
assert(context.debriefFailure == latest and not pillText(), "deleting a released latest removes its pill")
assert(#context.errors == 0, "deleting a released latest isn't an error")
republish()
releaseByStep()
input(EVT_VIRTUAL_EXIT)
pumpUntil(function()
    return pillText() ~= nil
end, "the released latest lost its pill")
os.remove(latestPath)
tapLatest()
pumpUntil(function()
    return not context.debriefBrowse and not pillText()
end, "a released latest removed by hand did not go")
assert(context.debriefFailure == latest and #context.errors == 0, "a released latest removed by hand goes quietly")
republish()

-- From the pill-opened latest, a step skips a flight that fails to decode.
local function pillBrowse()
    pumpUntil(function()
        return pillText() ~= nil and context.debrief and context.debriefModule.ready(context.debrief)
    end, "the latest pill was not ready")
    tapLatest()
    assert(waitFlight(15) == latest)
    return context.debriefBrowse
end
local function corrupt(file, bytes)
    local last = string.byte(bytes, #bytes)
    fixture.writeFile(file, string.sub(bytes, 1, -2) .. string.char((last + 1) % 256))
end
local function closeBrowse()
    input(EVT_VIRTUAL_EXIT)
    pumpUntil(function()
        return not context.debriefBrowse and pillText() ~= nil
    end, "the pill-origin browse did not close")
end
pillBrowse()
corrupt(previousPath, previousBytes)
tapArrow("older")
assert(waitFlight(13) ~= latest, "a step from the latest skips a damaged flight to the next older one")
fixture.writeFile(previousPath, previousBytes)
context.flightFactory.debriefDamaged[previousPath] = nil
closeBrowse()

-- A step that releases the latest and finds nothing reloads the latest.
local reloads = 0
local function failOlder(onOpen)
    local pillState = pillBrowse()
    local ops, gone = pillState.ops, {}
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
    full = function()
        return true
    end
    _G.collectgarbage = function(option, ...)
        if option == "count" and full and full() then
            return 1e6
        end
        return realCollect(option, ...)
    end
    tapArrow("older")
    return function()
        _G.collectgarbage, full = realCollect, nil
        ops.open, ops.stat = open, stat
    end
end
local restore = failOlder(function() end)
assert(waitFlight(15) == latest, "the released latest did not come back")
restore()
assert(reloads > 0 and latest.tiles and not latest.released, "falling back to a released latest reloads it")
closeBrowse()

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
releaseByStep()
input(EVT_VIRTUAL_EXIT)
pumpUntil(function()
    return pillText() ~= nil
end, "the released latest lost its pill")
corrupt(latestPath, latestBytes)
tapLatest()
pumpUntil(function()
    return not context.debriefBrowse and not pillText()
end, "a damaged released latest did not go")
local notice = context.errors[#context.errors]
assert(notice and string.find(notice, latestPath, 1, true), "a damaged released latest reports an error")
context.flightFactory.debriefDamaged[latestPath] = nil
republish()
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
pumpUntil(function()
    return pillText() ~= nil and context.debrief and context.debrief.result == latest
end, "the latest pill did not return")
tapLatest()
assert(waitFlight(15) == latest and not context.debriefHistory, "the latest opens without the history page")
tapArrow("older")
waitFlight(14)
assert(not context.debrief.arrows.newer.enabled, "the deleted latest isn't an arrow target")
tapArrow("older")
waitFlight(13)
-- A step that finds nothing reopens the flight it came from.
local browse = context.debriefBrowse
local here, gone, reopened = context.debrief.result, {}, 0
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
full = function()
    return #browse.nav.recent > 0
end
_G.collectgarbage = function(option, ...)
    if option == "count" and full and full() then
        return 1e6
    end
    return realCollect(option, ...)
end
tapArrow("older")
pumpUntil(function()
    local sheet = context.debrief
    return sheet and sheet.shown and sheet.result ~= here and not context.debriefHistoryModule.busy(context)
end, "the failed step did not return to the previous flight")
_G.collectgarbage, full = realCollect, nil
browse.ops.stat, browse.ops.open = browseStat, browseOpen
assert(context.debrief.result.flight == 13 and reopened > 0, "the previous flight is reopened from its file")
os.remove(previousPath)
tapArrow("newer")
waitFlight(13)
assert(
    not context.debrief.arrows.newer.enabled
        and not context.debriefBrowse.nav.cache[string.match(previousPath, "[^/]+$")],
    "a cached flight removed by hand cannot be reopened"
)
input(EVT_VIRTUAL_EXIT)
pumpUntil(function()
    return not context.debriefBrowse and context.debrief and context.debrief.result == latest and pillText()
end, "closing a pill-origin view releases its cache and restores the latest")
fixture.writeFile(previousPath, previousBytes)

local unsaved = files.decode(latestBytes)
unsaved.saveAttempted, unsaved.saveError = true, "Cannot save the debrief."
published = unsaved
state = open()
choose(rows(state)[1].rect, "Open")
waitFlight(14)
tapArrow("newer")
assert(waitFlight(15) == unsaved, "a failed save is the newest target")
-- A step from the live latest keeps no result and falls back to the latest.
local liveOpen, liveStat, liveGone, stubbed = state.ops.open, state.ops.stat, {}, false
state.ops.open = function(file)
    local from = state.nav and state.nav.from
    stubbed = stubbed or from ~= nil and from.live and from.result == nil
    liveGone[file] = true
end
state.ops.stat = function(file)
    if not liveGone[file] then
        return liveStat(file)
    end
end
state.nav.cache, state.nav.recent, state.nav.bytes = {}, {}, 0
tapArrow("older")
pumpUntil(function()
    local sheet = context.debrief
    return sheet
        and sheet.shown
        and sheet.result == unsaved
        and not state.nav.from
        and not context.debriefHistoryModule.busy(context)
end, "the failed step did not return to the live latest")
state.ops.open, state.ops.stat = liveOpen, liveStat
assert(stubbed and next(liveGone), "a step from the live latest keeps no result")
input(EVT_VIRTUAL_EXIT)
pumpUntil(settled)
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
end, "the live recorder's pill did not return")
tapLatest()
waitFlight(15)
tapArrow("older")
waitFlight(14)
fixture.radio.logicalSwitches[1] = true
pumpUntil(function()
    return not recorder:result()
end, "the arm did not clear the live recorder")
pumpUntil(function()
    return not context.debriefBrowse and not context.debriefSelected and not context.debrief and not pillText()
end, "arming must close a pill-origin browse and release its cache")
fixture.radio.logicalSwitches[1] = false
fixture.radio.rssi = 80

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
