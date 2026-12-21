-- SPDX-License-Identifier: GPL-2.0-only

-- Span galleries: every shipped panel, in each of its presentations, at every
-- span it declares on a 4 x 4, 6 x 6 and 8 x 8 grid, tiled as densely as the
-- span allows, in both display modes. 480 x 272 gets every grid; the other
-- screens get the grid that makes their smallest cells.

local root = assert(..., "repository root argument is required")
local fixture = assert(loadfile(root .. "/tests/support/widget_fixture.lua"))(root).new()
local geometry = assert(loadfile(root .. "/tests/support/widget_geometry.lua"))(fixture)
local assertEqual = assert(loadfile(root .. "/tests/support/assertions.lua"))().assertEqual
local SWEEP_CONFIG = assert(loadfile(root .. "/tests/support/sweep_configs.lua"))()
local sourcePath = root .. "/src/WIDGETS/AeroGrid/"
local panelHost = fixture.module("lib/panel_host.lua")
local definition = fixture.module("main.lua")
local themeModule = fixture.module("lib/theme.lua")
assert(
    themeModule.setCatalog(
        assert(loadfile(root .. "/tests/support/theme_catalog.lua"))()(root, fixture.module("lib/yaml.lua"))
    )
)

-- Read from the directory, so a panel added to the catalogue is swept from the
-- moment it exists.
local kinds, modules = {}, {}
local listingPath = root .. "/build/gallery-types.txt"
os.execute("ls '" .. sourcePath .. "panels' > '" .. listingPath .. "'")
local listing = assert(fixture.hostIo.open(listingPath, "r"))
for name in listing:lines() do
    local kind = string.match(name, "^(.+)%.lua$")
    if kind then
        kinds[#kinds + 1] = kind
        modules[kind] = fixture.module("panels/" .. name)
    end
end
listing:close()
os.remove(listingPath)
assert(#kinds >= 10, "the panel catalogue was not found")

-- Settings that change what a panel draws, beyond what the sweep config gives
-- it. Each variant is placed as its own entry; `only` replaces the sweep
-- config rather than adding to it.
local VARIANTS = {
    ["flight-mode"] = { { "      showIndex: true" } },
    ["model-identity"] = {
        { "      presentation: name", "      showLabels: true" },
        { only = true, "      presentation: both" },
    },
    navigation = {
        { "      showCoordinates: true", "      showSatellites: true" },
        { "      showTape: true" },
    },
    metric = { { "      visual: bar" }, { "      visual: radial" } },
    ["rx-battery"] = {
        { "      visual: bar", "      showDelta: true" },
        { "      visual: battery" },
        { "      visual: none", "      showDelta: true" },
    },
    ["tx-battery"] = {
        { "      visual: bar", "      showPercent: true" },
        { "      visual: battery", "      showPercent: true" },
        { "      visual: none", "      showPercent: true" },
    },
}

local entries = {}
for _, kind in ipairs(kinds) do
    local base = SWEEP_CONFIG[kind] or { "      label: Probe" }
    for index, extra in ipairs(VARIANTS[kind] or { {} }) do
        local config = {}
        for _, line in ipairs(extra.only and {} or base) do
            config[#config + 1] = line
        end
        for _, line in ipairs(extra) do
            config[#config + 1] = line
        end
        entries[#entries + 1] = { kind = kind, name = kind .. "#" .. index, config = table.concat(config, "\n") }
    end
end

-- Screens per grid. 320 x 240 offers no 8 x 8 grid.
local SCREENS = {
    [4] = { { 480, 272 } },
    [6] = { { 480, 272 }, { 320, 240 } },
    [8] = { { 480, 272 }, { 800, 480 } },
}

local function layoutFor(size, colSpan, rowSpan, placed)
    local lines = { "version: 1", "grid:", "  columns: " .. size, "  rows: " .. size, "panels:" }
    for index, item in ipairs(placed) do
        lines[#lines + 1] = "  - id: p" .. index
        lines[#lines + 1] = "    type: " .. item.entry.kind
        lines[#lines + 1] = "    col: " .. item.col
        lines[#lines + 1] = "    row: " .. item.row
        lines[#lines + 1] = "    colSpan: " .. colSpan
        lines[#lines + 1] = "    rowSpan: " .. rowSpan
        lines[#lines + 1] = "    config:"
        lines[#lines + 1] = item.entry.config
    end
    return table.concat(lines, "\n") .. "\n"
end

local widget = fixture.makeWidget("span-galleries")
local checked, galleries, failures = {}, 0, {}
local function kindsOf(placed)
    local names = {}
    for index, item in ipairs(placed) do
        names[#names + 1] = "p" .. index .. "=" .. item.entry.name
    end
    return table.concat(names, " ")
end
for _, kind in ipairs(kinds) do
    checked[kind] = 0
end

for _, size in ipairs({ 4, 6, 8 }) do
    for colSpan = 1, size do
        for rowSpan = 1, size do
            local supported = {}
            for _, entry in ipairs(entries) do
                if panelHost.supportsSpan(modules[entry.kind], colSpan, rowSpan) then
                    supported[#supported + 1] = entry
                end
            end
            -- Every tile filled, cycling through the panels, until each panel
            -- that declares this span has been placed at least once.
            local tiles = {}
            for row = 0, size - rowSpan, rowSpan do
                for col = 0, size - colSpan, colSpan do
                    tiles[#tiles + 1] = { col = col, row = row }
                end
            end
            local next = 1
            while next <= #supported do
                local placed = {}
                for index, tile in ipairs(tiles) do
                    local entry = supported[(next + index - 2) % #supported + 1]
                    placed[index] = { entry = entry, col = tile.col, row = tile.row }
                    checked[entry.kind] = checked[entry.kind] + 1
                end
                next = next + #tiles
                galleries = galleries + 1
                fixture.writeFile(widget .. "layouts/Default.yaml", layoutFor(size, colSpan, rowSpan, placed))
                for _, screen in ipairs(SCREENS[size]) do
                    for _, mode in ipairs({ "full screen", "app mode" }) do
                        local label = string.format(
                            "%s %dx%d, %dx%d grid, %dx%d",
                            mode,
                            screen[1],
                            screen[2],
                            size,
                            size,
                            colSpan,
                            rowSpan
                        )
                        local ok, problem = pcall(function()
                            fixture.reset()
                            LCD_W, LCD_H = screen[1], screen[2]
                            local zone = mode == "app mode" and fixture.lvglMock.appZone()
                                or fixture.lvglMock.fullScreenZone()
                            -- The mock is 480 x 272; keep its top bar, if any.
                            zone.w, zone.h = screen[1], screen[2] - (272 - zone.h)
                            local context = fixture.createLoaded(
                                zone,
                                { Layout = "main", Theme = "modern-dark" },
                                widget,
                                definition
                            )
                            fixture.pump(context, 60)
                            assertEqual(#context.errors, 0, label .. ": " .. table.concat(context.errors, "\n"))
                            assertEqual(#context.panels, #placed, label .. ": placed panels did not load")
                            fixture.assertContained(context, label)
                            fixture.assertNoOverlap(context)
                            geometry.assertNothingOverlaps(label, context)
                            if mode == "app mode" then
                                geometry.assertMenuClear(label, context)
                            end
                        end)
                        if not ok then
                            failures[#failures + 1] = tostring(problem) .. "\n  panels: " .. kindsOf(placed)
                        end
                    end
                end
            end
        end
    end
end

LCD_W, LCD_H = nil, nil
for _, kind in ipairs(kinds) do
    assert(checked[kind] > 0, kind .. " was never placed")
end
assert(#failures == 0, #failures .. " gallery failures:\n" .. table.concat(failures, "\n"))
print("Span galleries passed: " .. galleries .. " layouts on three grids and three screens")
