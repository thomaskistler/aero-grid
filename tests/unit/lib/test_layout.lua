-- SPDX-License-Identifier: GPL-2.0-only

local root = (... and ... ~= "" and ...) or "."

local assertions = assert(loadfile(root .. "/tests/support/assertions.lua"))()
local yaml = assert(loadfile(root .. "/src/WIDGETS/AeroGrid/lib/yaml.lua"))()
local grid = assert(loadfile(root .. "/src/WIDGETS/AeroGrid/lib/grid.lua"))()
local layout = assert(loadfile(root .. "/src/WIDGETS/AeroGrid/lib/layout.lua"))(function()
    return assert(loadfile(root .. "/src/WIDGETS/AeroGrid/lib/debrief_config.lua"))()
end)

local function testVersionOneBatteryMigration()
    local document = assert(yaml.parse([[
version: 1
grid:
  columns: 4
  rows: 4
panels:
  - id: monitored-pack
    type: cell-battery
    col: 0
    row: 0
    colSpan: 2
    rowSpan: 1
    config:
      sourceType: cells
      source: Cels
      lowestSource: Cels-
      cells: 4
      reading: lowest
      cellFull: 4.15
      critical: 3.25
  - id: receiver-pack
    type: cell-battery
    col: 2
    row: 0
    colSpan: 2
    rowSpan: 1
    config:
      sourceType: pack
      source: RxBt
      cells: 6
      reading: pack
      warning: 3.55
  - id: legacy-cells-default
    type: cell-battery
    col: 0
    row: 1
    colSpan: 2
    rowSpan: 1
    config:
      source: Cels
      cells: 4
      reading: average
]]))
    local normalized, errors = layout.validate(document, grid)
    assertions.assertEqual(#errors, 0)
    assertions.assertEqual(normalized.version, 5)
    local cells = normalized.panels[1]
    assertions.assertEqual(cells.type, "rx-battery")
    assertions.assertEqual(cells.config.reading, "cell")
    assertions.assertEqual(cells.config.lowestSource, nil)
    assertions.assertEqual(cells.config.cells, nil)
    assertions.assertEqual(cells.config.cellFull, 4.15)
    assertions.assertEqual(cells.config.cellCritical, 3.25)
    assertions.assertEqual(cells.config.cellWarning, nil, "migration materialized an omitted old default")
    assertions.assertEqual(cells.config.critical, nil)
    local pack = normalized.panels[2]
    assertions.assertEqual(pack.type, "rx-battery")
    assertions.assertEqual(pack.config.reading, "pack")
    assertions.assertEqual(pack.config.cells, 6)
    assertions.assertEqual(pack.config.cellWarning, 3.55)
    assertions.assertEqual(pack.config.warning, nil)
    local legacyCells = normalized.panels[3]
    assertions.assertEqual(legacyCells.type, "rx-battery")
    assertions.assertEqual(legacyCells.config.sourceType, nil)
    assertions.assertEqual(legacyCells.config.cells, nil)
    assertions.assertEqual(legacyCells.config.reading, "cell")
end

local function testCurrentBatteryThresholdNormalization()
    local panel = { type = "rx-battery", config = { cellWarning = 3.6, cellCritical = 3.4 } }
    layout.normalizePanel(panel)
    assertions.assertEqual(panel.config.cellWarning, 3.6)
    assertions.assertEqual(panel.config.cellCritical, 3.4)

    panel.type = "tx-battery"
    panel.config = { warning = 7.2, critical = 6.8 }
    layout.normalizePanel(panel)
    assertions.assertEqual(panel.config.warning, 7.2, "other panel settings must remain unchanged")
    assertions.assertEqual(panel.config.critical, 6.8)
    assertions.assertEqual(panel.config.cellWarning, nil)
end

local function testRemovedFlightMinimumFallsBackToSource()
    local panel = { type = "link-status", config = { extrema = "flight", reading = "rssi", label = "Link" } }
    layout.normalizePanel(panel)
    assertions.assertEqual(panel.config.extrema, "source")
    assertions.assertEqual(panel.config.reading, "rssi", "other settings must be kept")
    assertions.assertEqual(panel.config.label, "Link")

    panel.config = { extrema = "none" }
    layout.normalizePanel(panel)
    assertions.assertEqual(panel.config.extrema, "none")
end

local function testAdjacentMigrationSteps()
    local header = { version = 1, grid = { columns = 4, rows = 4 }, panels = {} }
    local validated, errors, sourceVersion = layout.validateHeader(header)
    assertions.assertEqual(#errors, 0)
    assertions.assertEqual(sourceVersion, 1)
    assertions.assertEqual(validated.version, 1, "header validation must not skip migration steps")
    local migrated, nextVersion = layout.migrateHeaderStep(validated)
    assert(migrated)
    assertions.assertEqual(nextVersion, 2)
    assertions.assertEqual(validated.version, 2)
    assertions.assertEqual(layout.finalizeHeader(validated), nil, "each adjacent step is required")
    migrated, nextVersion = layout.migrateHeaderStep(validated)
    assert(migrated)
    assertions.assertEqual(nextVersion, 3)
    assertions.assertEqual(layout.finalizeHeader(validated), nil, "the version-5 step is required")
    migrated, nextVersion = layout.migrateHeaderStep(validated)
    assert(migrated)
    assertions.assertEqual(nextVersion, 5)
    local finalized, finalizeErrors = layout.finalizeHeader(validated)
    assertions.assertEqual(#finalizeErrors, 0)
    assertions.assertEqual(finalized.version, 5)

    local panel = {
        type = "cell-battery",
        config = { sourceType = "cells", cells = 4, reading = "lowest" },
    }
    migrated, nextVersion = layout.migratePanelStep(panel, 1)
    assert(migrated)
    assertions.assertEqual(nextVersion, 2)
    assertions.assertEqual(panel.type, "rx-battery")
    assertions.assertEqual(panel.config.cells, nil)
    assertions.assertEqual(panel.config.reading, "cell")
    migrated, nextVersion = layout.migratePanelStep(panel, 2)
    assert(migrated)
    assertions.assertEqual(nextVersion, 3)
    assertions.assertEqual(layout.supportsVersion(6), false, "future versions require registered adjacent helpers")
end

local function testUnsupportedFutureVersion()
    local document = {
        version = layout.VERSION + 1,
        grid = { columns = 4, rows = 4 },
        panels = {},
    }
    local normalized, errors = layout.validate(document, grid)
    assertions.assertEqual(normalized, nil)
    assert(string.match(errors[1], "unsupported layout version"))
end

local function testNavigationMigration()
    for _, case in ipairs({
        { "distance", 4, 4, false, false },
        { "bearing", 4, 4, false, false },
        { "compass", 2, 2, true, false },
        { "detailed", 2, 2, true, true },
        { "auto", 1, 1, false, false },
        { "auto", 2, 1, false, false },
        { "auto", 2, 2, true, false },
        { "auto", 3, 2, true, true },
        { nil, 3, 3, true, true },
    }) do
        for _, sourceVersion in ipairs({ 1, 2 }) do
            for _, showBearing in ipairs({ false, true }) do
                local panel = {
                    type = "navigation",
                    colSpan = case[2],
                    rowSpan = case[3],
                    config = {
                        presentation = case[1],
                        showBearing = showBearing,
                        source = "GPS2",
                        label = "HOME",
                        accent = "amber",
                        bearingFormat = "quadrant",
                        warning = 500,
                        critical = 1000,
                    },
                }
                layout.migratePanel(panel, sourceVersion)
                assertions.assertEqual(panel.config.showTape, case[4])
                assertions.assertEqual(panel.config.showCoordinates, case[5])
                assertions.assertEqual(panel.config.presentation, nil)
                assertions.assertEqual(panel.config.showBearing, nil)
                assertions.assertEqual(panel.config.source, "GPS2")
                assertions.assertEqual(panel.config.bearingFormat, "quadrant")
                assertions.assertEqual(panel.config.warning, 500)
                assertions.assertEqual(panel.config.critical, 1000)
                assertions.assertEqual(panel.config.accent, "amber")
                assertions.assertEqual(panel.config.label, "HOME")
            end
        end
    end
    for _, enabled in ipairs({ false, true }) do
        local panel = { type = "navigation", config = { presentation = "detailed", showCoordinates = enabled } }
        layout.migratePanel(panel, 2)
        assertions.assertEqual(panel.config.showCoordinates, enabled)
    end
    local panel = { type = "navigation", colSpan = 2, rowSpan = 2 }
    layout.migratePanel(panel, 2)
    assertions.assertEqual(panel.config.showTape, true, "omitted legacy config must resolve auto by saved span")
    panel = { type = "navigation", colSpan = 2, rowSpan = 2, config = {} }
    layout.migratePanel(panel, 3)
    assertions.assertEqual(panel.config.showTape, nil, "new widgets must not inherit legacy auto")
    for _, version in ipairs({ 1, 2, 3 }) do
        panel = {
            type = "navigation",
            config = {
                warning = 500,
                critical = 1000,
                satelliteSource = "Sats",
                satelliteWarning = 9,
                satelliteCritical = 5,
            },
        }
        layout.migratePanel(panel, version)
        layout.normalizePanel(panel)
        assertions.assertEqual(panel.config.warning, nil)
        assertions.assertEqual(panel.config.critical, nil)
        assertions.assertEqual(panel.config.satelliteSource, "Sats")
        assertions.assertEqual(panel.config.satelliteWarning, 9)
        assertions.assertEqual(panel.config.satelliteCritical, 5)
    end
end

local function testDebriefSection()
    local header = {
        version = layout.VERSION,
        grid = { columns = 4, rows = 4 },
        debrief = { tiles = { { title = "", series = {} } } },
    }
    local errors = layout.validateDebrief(header)
    assert(#errors == 1 and string.find(errors[1], "debrief tile 1", 1, true))
    local bare = { version = layout.VERSION, grid = { columns = 4, rows = 4 } }
    assert(#layout.validateDebrief(bare) == 0 and bare.debrief == nil, "no section means no debrief")
end

local function testGridDimensions()
    for _, size in ipairs({ 4, 6, 8 }) do
        local document = {
            version = layout.VERSION,
            grid = { columns = size, rows = size },
            panels = {
                { id = "edge", type = "metric", col = size - 1, row = size - 1, colSpan = 1, rowSpan = 1 },
                { id = "outside", type = "metric", col = size, row = 0, colSpan = 1, rowSpan = 1 },
            },
        }
        local validated, errors = layout.validate(document, grid)
        assert(validated and #validated.panels == 1 and validated.panels[1].id == "edge")
        assert(#errors == 1 and string.find(errors[1], "exceeds grid columns", 1, true))
    end
    for _, dimensions in ipairs({
        { columns = 5, rows = 5 },
        { columns = 4, rows = 6 },
        { columns = 8, rows = 6 },
        { columns = 0, rows = 0 },
        { columns = 6 },
        { columns = "6", rows = "6" },
    }) do
        local validated, errors = layout.validateHeader({ version = layout.VERSION, grid = dimensions })
        assert(not validated and #errors == 1)
    end
end

local function run()
    local panel = {
        type = "flight-counter",
        config = { label = "FLT", announcements = true, history = true, motorSource = "ch7", armSwitch = "SFv" },
    }
    layout.normalizePanel(panel)
    assertions.assertEqual(panel.config.announcements, nil, "obsolete audio settings must not reject older panels")
    assertions.assertEqual(panel.config.history, nil, "obsolete CSV settings must not reject older panels")
    assertions.assertEqual(panel.config.motorSource, nil, "flight detection moved to model settings")
    assertions.assertEqual(panel.config.armSwitch, nil, "the model Armed condition replaced panel arm switches")
    assertions.assertEqual(panel.config.label, "FLT")
    testVersionOneBatteryMigration()
    testCurrentBatteryThresholdNormalization()
    testRemovedFlightMinimumFallsBackToSource()
    testAdjacentMigrationSteps()
    testUnsupportedFutureVersion()
    testNavigationMigration()
    testDebriefSection()
    testGridDimensions()
end

run()

do
    -- Touch hit tests use cell math; it must match pixel rectangles exactly, gutters included.
    local zone = { w = 101, h = 67 }
    local items = {
        { col = 0, row = 0, colSpan = 1, rowSpan = 1 },
        { col = 1, row = 2, colSpan = 3, rowSpan = 2 },
        { col = 4, row = 0, colSpan = 2, rowSpan = 4 },
    }
    for y = -1, zone.h do
        for x = -1, zone.w do
            local col, row, colGap, rowGap = grid.cellAt(zone, x, y, 6, 4, 4)
            for _, item in ipairs(items) do
                local rect = assert(grid.rect(zone, item, 6, 4, 4))
                local inside = x >= rect.x and x < rect.x + rect.w and y >= rect.y and y < rect.y + rect.h
                local covered = col ~= nil and grid.covers(item, col, row, colGap, rowGap)
                assert(inside == covered, string.format("(%d, %d) disagrees for col %d", x, y, item.col))
            end
        end
    end
end
