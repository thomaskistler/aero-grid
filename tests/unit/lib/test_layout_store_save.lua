-- SPDX-License-Identifier: GPL-2.0-only

local root = (... and ... ~= "" and ...) or "."
local layoutStore = assert(loadfile(root .. "/src/WIDGETS/AeroGrid/lib/layout_store.lua"))()
local yaml = assert(loadfile(root .. "/src/WIDGETS/AeroGrid/lib/yaml.lua"))()
local layout = assert(loadfile(root .. "/src/WIDGETS/AeroGrid/lib/layout.lua"))(function()
    return assert(loadfile(root .. "/src/WIDGETS/AeroGrid/lib/debrief_config.lua"))()
end)
local grid = assert(loadfile(root .. "/src/WIDGETS/AeroGrid/lib/grid.lua"))()

local memoryFiles = assert(loadfile(root .. "/tests/support/memory_files.lua"))()

local function makeDocument(label)
    return {
        version = 1,
        grid = { columns = 4, rows = 4 },
        panels = {
            {
                id = "panel",
                type = "example",
                col = 0,
                row = 0,
                colSpan = 1,
                rowSpan = 1,
                config = { label = label },
            },
        },
    }
end

local function testCommitAndBackup()
    local files, operations = memoryFiles()
    local saved, saveError, filename =
        layoutStore.save("/widget", "main", makeDocument("first"), yaml, layout, grid, operations)
    assert(saved, saveError)
    assert(files[filename])
    assert(not files[filename .. ".bak"])

    saved, saveError = layoutStore.save("/widget", "main", makeDocument("second"), yaml, layout, grid, operations)
    assert(saved, saveError)
    local backup = assert(yaml.parse(files[filename .. ".bak"]))
    assert(backup.panels[1].config.label == "first")
    local primary = assert(yaml.parse(files[filename]))
    assert(primary.panels[1].config.label == "second")
end

local function testFailedCommitLeavesBackup()
    local files, operations = memoryFiles()
    local filename = layoutStore.path("/widget", "main")
    files[filename] = assert(yaml.serialize(makeDocument("last good")))
    local rename = operations.rename
    operations.rename = function(from, to)
        if to == filename then
            return nil, "injected rename failure"
        end
        return rename(from, to)
    end
    local saved, saveError = layoutStore.save("/widget", "main", makeDocument("new"), yaml, layout, grid, operations)
    assert(not saved and string.find(saveError, "injected", 1, true))
    assert(not files[filename])
    local preserved = assert(yaml.parse(files[filename .. ".bak"]))
    assert(preserved.panels[1].config.label == "last good")
end

local function testFutureVersionIsNotSaved()
    local files, operations = memoryFiles()
    local saved, saveError = layoutStore.save(
        "/widget",
        "main",
        { version = 99, grid = { columns = 4, rows = 4 }, panels = {} },
        yaml,
        layout,
        grid,
        operations
    )
    assert(not saved and string.find(saveError, "validation", 1, true))
    assert(next(files) == nil)
end

local function testExplicitSavePersistsMigratedBattery()
    local files, operations = memoryFiles()
    local document = {
        version = 1,
        grid = { columns = 4, rows = 4 },
        panels = {
            {
                id = "pack",
                type = "cell-battery",
                col = 0,
                row = 0,
                colSpan = 2,
                rowSpan = 2,
                config = {
                    sourceType = "cells",
                    source = "Cels",
                    lowestSource = "Cels-",
                    cells = 4,
                    reading = "average",
                    cellFull = 4.15,
                },
            },
        },
    }
    local saved, saveError, filename = layoutStore.save("/widget", "upgraded", document, yaml, layout, grid, operations)
    assert(saved, saveError)
    local persisted = assert(yaml.parse(files[filename]))
    assert(persisted.version == 5)
    assert(persisted.panels[1].type == "rx-battery")
    assert(persisted.panels[1].config.reading == "cell")
    assert(persisted.panels[1].config.lowestSource == nil)
    assert(persisted.panels[1].config.cells == nil)
    assert(persisted.panels[1].config.cellFull == 4.15)
    assert(persisted.panels[1].config.cellWarning == nil, "save materialized an omitted old default")
end

local function testStagedSaveMigratesLegacyBattery()
    local files, operations = memoryFiles()
    local document = {
        version = 1,
        grid = { columns = 4, rows = 4 },
        panels = {
            {
                id = "legacy",
                type = "cell-battery",
                col = 0,
                row = 0,
                colSpan = 2,
                rowSpan = 2,
                config = {
                    sourceType = "cells",
                    source = "Cels",
                    cells = 4,
                    lowestSource = "Cels-",
                    reading = "lowest",
                },
            },
        },
    }
    local state = layoutStore.startSave("/widget", "legacy-staged", document, yaml, layout, grid, operations)
    local done, saved, saveError
    local calls = 0
    repeat
        done, saved, saveError = layoutStore.advanceSave(state)
        calls = calls + 1
        if calls == 1 then
            assert(not done and state.header.version == 1, "header setup must not apply a migration chain")
        elseif calls == 2 then
            assert(not done and state.header.version == 2, "one header step runs in one save cycle")
        elseif calls == 3 then
            assert(not done and state.header.version == 3, "second header step runs in its own save cycle")
        elseif calls == 4 then
            assert(not done and state.header.version == 5, "third header step runs in its own save cycle")
        elseif calls == 6 then
            assert(not done and state.pendingPanel.type == "rx-battery", "one panel step runs in one save cycle")
        elseif calls == 9 then
            assert(not done and state.panelText and not state.parsedPanel, "a panel is encoded in its own cycle")
        elseif calls == 10 then
            assert(not done and state.parsedPanel and next(files) == nil, "and parsed in another")
        end
    until done
    assert(calls == 12, "staged legacy save should use separate header, panel, validation and persistence cycles")
    assert(saved, saveError)
    local persisted = assert(yaml.parse(files[state.filename]))
    assert(persisted.version == 5)
    assert(persisted.panels[1].type == "rx-battery")
    assert(persisted.panels[1].config.reading == "cell")
    assert(persisted.panels[1].config.cells == nil)
    assert(persisted.panels[1].config.lowestSource == nil)
end

local function testStagedSave()
    local files, operations = memoryFiles()
    local document = makeDocument("staged")
    document.version = 3
    document.panels[2] = {
        id = "second",
        type = "example",
        col = 1,
        row = 0,
        colSpan = 1,
        rowSpan = 1,
        config = { future = { enabled = true } },
    }
    local state = layoutStore.startSave("/widget", "main", document, yaml, layout, grid, operations)
    for _ = 1, 11 do
        local done = layoutStore.advanceSave(state)
        assert(not done and next(files) == nil, "staging must not write before validation finishes")
    end
    local done, saved, saveError = layoutStore.advanceSave(state)
    assert(done and saved, saveError)
    local parsed = assert(yaml.parse(files[state.filename]))
    assert(parsed.version == 5, "staged save did not write the current layout schema")
    assert(parsed.panels[2].config.future.enabled == true, "unknown keys must survive staged save")
    assert(not files[state.filename .. ".tmp"])
    local previousContent = files[state.filename]

    local broken = makeDocument("broken")
    broken.version = 3
    broken.panels[2] = broken.panels[1]
    state = layoutStore.startSave("/widget", "main", broken, yaml, layout, grid, operations)
    for _ = 1, 11 do
        done, saved, saveError = layoutStore.advanceSave(state)
        if done then
            break
        end
    end
    assert(done and not saved and saveError, "overlapping/duplicate placements must not be saved")
    assert(files[state.filename] == previousContent, "failed staging must preserve primary")
end

local function stagedSave(name, document, operations)
    local state = layoutStore.startSave("/widget", name, document, yaml, layout, grid, operations)
    local done, saved, saveError
    for _ = 1, 120 do
        done, saved, saveError = layoutStore.advanceSave(state)
        if done then
            break
        end
    end
    assert(done, "save did not finish")
    return saved, saveError, state.filename
end

local function testLargeGridRoundTrip()
    for _, size in ipairs({ 6, 8 }) do
        local files, operations = memoryFiles()
        local document = makeDocument("large grid")
        document.version = layout.VERSION
        document.grid = { columns = size, rows = size }
        document.panels[1].col, document.panels[1].row = size - 1, size - 1
        local saved, saveError, filename = stagedSave("large-grid", document, operations)
        assert(saved, saveError)
        local parsed = assert(yaml.parse(files[filename]))
        local validated, errors = layout.validate(parsed, grid)
        assert(validated and #errors == 0)
        assert(validated.grid.columns == size and validated.grid.rows == size)
        assert(validated.panels[1].col == size - 1 and validated.panels[1].row == size - 1)
        local previousContent = files[filename]
        document.grid = { columns = 4, rows = 4 }
        saved, saveError = stagedSave("large-grid", document, operations)
        assert(not saved and string.find(saveError, "exceeds grid", 1, true))
        assert(files[filename] == previousContent, "failed smaller-grid save must preserve the layout")
    end
end

local function testDebriefSaveBudget()
    local files, operations = memoryFiles()
    local document = makeDocument("maximum debrief")
    document.version = layout.VERSION
    document.debrief = { size = "wide", future = { enabled = true }, tiles = {} }
    for index = 1, 12 do
        local tile = { title = "Tile " .. index, series = {} }
        for position = 1, 3 do
            tile.series[position] = {
                source = "Alt",
                statistic = "max",
                label = "Altitude",
                unit = "m",
                precision = 1,
                rangeMin = 0,
                rangeMax = 100,
                accent = "cyan",
            }
        end
        document.debrief.tiles[index] = tile
    end
    local tileSerializations = 0
    local saveYaml = {
        parse = yaml.parse,
        serialize = function(value)
            if value.tiles then
                tileSerializations = tileSerializations + 1
            end
            return yaml.serialize(value)
        end,
    }
    local state = layoutStore.startSave("/widget", "maximum", document, saveYaml, layout, grid, operations)
    local worst, done, saved, saveError = 0, false, nil, nil
    for _ = 1, 120 do
        local count = 0
        debug.sethook(function()
            count = count + 100
        end, "", 100)
        done, saved, saveError = layoutStore.advanceSave(state)
        debug.sethook()
        worst = math.max(worst, count)
        if done then
            break
        end
        assert(next(files) == nil, "no writes until every tile and panel is validated")
    end
    assert(done and saved, saveError)
    assert(worst < 10000, "debrief save step exceeded budget: " .. worst)
    assert(tileSerializations == 12, "each tile is serialized once without dropping round-trip validation")
    local parsed = assert(yaml.parse(files[state.filename]))
    assert(parsed.debrief.size == "wide" and parsed.debrief.future.enabled and #parsed.debrief.tiles == 12)
    assert(#layout.validateDebrief(parsed) == 0)
    for _, tile in ipairs(parsed.debrief.tiles) do
        assert(tile.colSpan == 4 and tile.rowSpan == 2 and #tile.series == 3)
    end
    document.debrief.tiles[5] = false
    local ok, err, filename = stagedSave("invalid-tile", document, operations)
    assert(not ok and string.find(err, "mapping", 1, true) and not files[filename])
end

local function testDebriefRoundTrip()
    local files, operations = memoryFiles()
    local document = makeDocument("debrief")
    document.version = layout.VERSION
    document.debrief = {
        tiles = {
            {
                title = "Link",
                colSpan = 4,
                rowSpan = 1,
                futureTile = { mode = "new" },
                series = { { source = "RQly", statistic = "min", label = "worst", precision = 0, future = "kept" } },
            },
        },
    }
    local errors, warnings = layout.validateDebrief(document)
    assert(#errors == 0 and #warnings == 2, "unknown settings should be reported on load")
    local saved, saveError, filename = stagedSave("main", document, operations)
    assert(saved, saveError)
    local parsed = assert(yaml.parse(files[filename]))
    local tile = parsed.debrief.tiles[1]
    assert(tile.title == "Link" and tile.colSpan == 4 and tile.series[1].label == "worst")
    assert(tile.futureTile.mode == "new" and tile.series[1].future == "kept")

    saved, saveError, filename = stagedSave("copy", parsed, operations)
    assert(saved, saveError)
    assert(assert(yaml.parse(files[filename])).debrief.tiles[1].series[1].source == "RQly", "Save as keeps the debrief")
    local copy = assert(yaml.parse(files[filename])).debrief.tiles[1]
    assert(copy.futureTile.mode == "new" and copy.series[1].future == "kept")

    local empty = makeDocument("empty")
    empty.version = layout.VERSION
    empty.debrief = { tiles = {} }
    saved, saveError, filename = stagedSave("empty", empty, operations)
    assert(saved, saveError)
    parsed = assert(yaml.parse(files[filename]))
    assert(type(parsed.debrief) == "table" and type(parsed.debrief.tiles) == "table" and #parsed.debrief.tiles == 0)
    assert(#layout.validateDebrief(parsed) == 0, "an empty debrief stays a section")

    local bare = makeDocument("bare")
    bare.version = layout.VERSION
    saved, saveError, filename = stagedSave("bare", bare, operations)
    assert(saved, saveError)
    assert(assert(yaml.parse(files[filename])).debrief == nil)

    local broken = makeDocument("broken")
    broken.version = layout.VERSION
    broken.debrief = { tiles = { { title = "Bad", series = { { source = "VCel", statistic = "last" } } } } }
    saved, saveError, filename = stagedSave("broken", broken, operations)
    assert(not saved and saveError and not files[filename], "an invalid debrief must not be saved")
end

local function testRadioFileOperations()
    local files, operations = memoryFiles()
    local originalIo, originalOs, originalStat, originalRename, originalDelete = io, os, fstat, rename, del
    io, os, fstat = operations, nil, operations.stat
    rename = function(from, to)
        return operations.rename(from, to) and 0 or 4
    end
    del = function(filename)
        return operations.remove(filename) and 0 or 4
    end
    local saved, saveError, filename = layoutStore.save("/widget", "radio", makeDocument("first"), yaml, layout, grid)
    assert(saved, saveError)
    saved, saveError = layoutStore.save("/widget", "radio", makeDocument("second"), yaml, layout, grid)
    assert(saved and files[filename .. ".bak"], saveError)
    rename = function()
        return 7
    end
    saved, saveError = layoutStore.save("/widget", "radio", makeDocument("third"), yaml, layout, grid)
    assert(not saved and string.find(saveError, "filesystem error 7", 1, true))
    -- A failed mkdir stops the save before the temporary file is opened.
    local originalMkdir, open, opened = mkdir, operations.open, false
    mkdir = function()
        return 7
    end
    operations.open = function(name, mode)
        opened = opened or string.find(name, "%.tmp$") ~= nil
        return open(name, mode)
    end
    saved, saveError = layoutStore.save("/widget", "fresh", makeDocument("fresh"), yaml, layout, grid)
    assert(not saved and string.find(saveError, "filesystem error 7", 1, true) and not opened)
    io, os, fstat, rename, del = originalIo, originalOs, originalStat, originalRename, originalDelete
    mkdir, operations.open = originalMkdir, open
end

local function testTemporaryMismatch()
    local files, operations = memoryFiles()
    local filename = layoutStore.path("/widget", "verify")
    files[filename] = assert(yaml.serialize(makeDocument("old")))
    local previousContent = files[filename]
    local read = operations.read
    operations.read = function(handle, size)
        local content = read(handle, size)
        return content and string.gsub(content, "new", "bad") or nil
    end
    local saved, saveError = layoutStore.save("/widget", "verify", makeDocument("new"), yaml, layout, grid, operations)
    assert(not saved and string.find(saveError, "differs", 1, true))
    assert(files[filename] == previousContent and not files[filename .. ".bak"])
    assert(not files[filename .. ".tmp"], "mismatching temporary file must be removed")
end

testCommitAndBackup()
testFailedCommitLeavesBackup()
testFutureVersionIsNotSaved()
testExplicitSavePersistsMigratedBattery()
testStagedSave()
testLargeGridRoundTrip()
testDebriefRoundTrip()
testDebriefSaveBudget()
testStagedSaveMigratesLegacyBattery()
testRadioFileOperations()
testTemporaryMismatch()
