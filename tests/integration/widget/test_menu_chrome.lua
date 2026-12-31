-- SPDX-License-Identifier: GPL-2.0-only

-- The AeroGrid button replaces EdgeTX's own in the same callback, and stays
-- while the layout editor is open without taking the editor's touches.
local root = assert(...)
EVT_TOUCH_FIRST, EVT_TOUCH_TAP = 9601, 9602
local fixture = assert(loadfile(root .. "/tests/support/widget_fixture.lua"))(root).new()
fixture.reset()
local definition = fixture.module("main.lua")
local context = fixture.createLoaded(nil, { Layout = "Default", Theme = "modern-dark" })
fixture.pump(context, 40)

local function shown()
    local menu = context.aerogridMenu
    return not context.chromeRoot.hidden and not menu.root.hidden
end

local preloaded = assert(context.aerogridMenu, "the button must be built before the first fullscreen entry")
assert(context.chromeRoot.hidden and preloaded.root.hidden, "preloading must not cover the native App icon")
assert(not preloaded.screen, "preloading must not construct the menu popup")
assert(type(preloaded.image.properties.file) == "string", "the hidden PNG must not wait for a visible callback")
local children = #preloaded.root.children
-- Flight work spending the whole budget first must not delay the button.
local broker = { documentLoaded = true, filename = context.aerogridMenu.modelFilename }
function broker.tasks()
    return {}
end
context.flightFactory = { broker = broker }
context.flightTask = {
    broker = broker,
    cost = context.scheduler.budget.slots,
    step = function(_, _, slots)
        return slots, false
    end,
}
fixture.requeue(context)
-- EdgeTX calls update while entering fullscreen, before its next redraw.
fixture.lvglMock.setFullScreen(true)
definition.update(context, { Layout = "Default", Theme = "modern-dark" })
assert(shown(), "the button must appear before EdgeTX redraws")
assert(context.aerogridMenu == preloaded and #preloaded.root.children == children, "first entry only shows the icon")
fixture.lvglMock.setFullScreen(false)
definition.refresh(context)
assert(context.chromeRoot.hidden, "the button hides as fullscreen ends")
fixture.lvglMock.setFullScreen(true)
definition.refresh(context)
assert(shown(), "the button must appear in the first fullscreen callback")
context.flightFactory, context.flightTask = nil, nil
fixture.pump(context, 20)

context.openRequest = { kind = "editor", page = context.page, modelFilename = model.getInfo().filename }
fixture.pump(context, 30)
assert(context.editorUi and not context.editorUi.buildStage, "the editor must open")
assert(shown(), "the button stays while editing")

local handle, taken = context.aeroMenuModule.handle, 0
context.aeroMenuModule.handle = function(...)
    local handled = handle(...)
    taken = taken + (handled and 1 or 0)
    return handled
end
local touch = { x = 5, y = 5 }
local menu = context.aerogridMenu
assert(
    menu.editShown and string.find(menu.editImage.properties.file, "aerogrid%-mark%-edit%-"),
    "the button shows a gear while editing"
)
definition.event(context, EVT_TOUCH_FIRST, touch)
fixture.pump(context, 10)
assert(taken == 0, "a press on the button still reaches the editor for dragging")
definition.event(context, EVT_TOUCH_TAP, touch)
fixture.pump(context, 30)
assert(taken == 1, "a tap on the button is not passed to panels")
assert(not menu.open and not menu.pending, "the button opens no AeroGrid menu while editing")
assert(context.editorUi and context.editorUi.mode == "menu", "the tap does not open panel settings")
assert(fixture.lvglMock.menu().title == "Grid size", "the tap opens the grid size picker")
assert(shown())

fixture.lvglMock.setFullScreen(false)
local refreshOnly = fixture.createLoaded(nil, { Layout = "Empty", Theme = "modern-dark" })
fixture.pump(refreshOnly, 20)
local refreshPreloaded = assert(refreshOnly.aerogridMenu)
assert(refreshOnly.chromeRoot.hidden and refreshPreloaded.root.hidden)
fixture.lvglMock.setFullScreen(true)
definition.refresh(refreshOnly)
assert(not refreshOnly.chromeRoot.hidden and not refreshPreloaded.root.hidden)
assert(refreshOnly.aerogridMenu == refreshPreloaded, "first refresh must show the preloaded icon even without update")
local dashboardRoot = refreshOnly.root
assert(
    refreshOnly.themeBuilder.setCatalog(
        assert(loadfile(root .. "/tests/support/theme_catalog.lua"))()(root, refreshOnly.yaml)
    )
)
refreshOnly.theme = refreshOnly.themeBuilder.build("modern-light")
fixture.pump(refreshOnly, 20)
local lightMenu = refreshOnly.aerogridMenu
assert(refreshOnly.root == dashboardRoot, "recoloring menu chrome must not rebuild dashboard panels")
assert(
    lightMenu ~= refreshPreloaded and #refreshPreloaded.root.children == 0,
    "a theme change replaces the static icon"
)
assert(string.find(lightMenu.image.properties.file, "aerogrid-mark-light-45.png", 1, true))
assert(lightMenu.backgroundColor == refreshOnly.theme.color.surfaceRaised)
assert(lightMenu.background[1].painted.radius == refreshOnly.theme.spacing.radius)
assert(not refreshOnly.chromeRoot.hidden and not lightMenu.root.hidden)
print("AeroGrid button follows fullscreen and stays while editing")
