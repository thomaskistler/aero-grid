-- SPDX-License-Identifier: GPL-2.0-only

--- The radio, as far as the test suites are concerned.
---
--- Five defects reached a radio while this project's tests stayed green, and
--- every one had the same cause: a fixture encoded what we assumed rather than
--- what the firmware does, so it could not fail when the assumption was wrong.
--- A green suite meant nothing, because the mock and the code under test
--- shared the same mistake.
---
--- The values here are therefore split into two namespaces, and which one a
--- value lives in is the first thing a reviewer should look at.
---
--- `firmware` is a claim about the radio. Every entry names the firmware file
--- and symbol it was read from, and this module refuses to load if one does
--- not, so a number nobody checked cannot quietly acquire the authority of a
--- number somebody did. When one of these is wrong, the dashboard is wrong on
--- hardware and the suite will not notice.
---
--- `scaffold` is invented. Sensor ids, model names, a pilot standing in
--- Zurich. Nothing in it is a claim about anything, and a reviewer can skip it.
---
--- The obligation covers behaviour as well as values. The arc arithmetic, the
--- deferred clear ordering and the colour encoding below are reproductions of
--- firmware the dashboard depends on, and each cites its source: three of the
--- five incidents were wrong behaviour rather than a wrong constant, so a
--- citation rule that stopped at numbers would have caught almost none of them.

local support = {}

--------------------------------------------------------------------------
-- The firmware namespace, and the obligation that comes with it
--------------------------------------------------------------------------

local firmware = {}
local citations = {}

local function refuse(message)
    -- Level 0: the message is about this file, not about the caller's line.
    error("tests/support/edgetx.lua: " .. message, 0)
end

--- Record a value, arithmetic, or message that EdgeTX really produces.
---
--- The citation is not documentation, it is the price of entry. An uncited
--- claim is indistinguishable from a guess, and a guess is what shipped five
--- times. There is deliberately no way to skip this and no warning-only mode:
--- the module raises before any test runs, and the suite does not start.
---
---@param name string Key within `firmware`.
---@param file string Path in the EdgeTX tree, starting at `radio/src/`.
---@param symbol string Function, macro, enum, or member the value comes from.
---@param value any The value itself, which may be a table.
---@return any value
local function claim(name, file, symbol, value)
    if type(name) ~= "string" or name == "" then
        refuse("a claim needs a name")
    end

    if citations[name] then
        refuse("duplicate claim for " .. name)
    end
    if type(file) ~= "string" or not string.match(file, "^radio/src/") then
        refuse(
            name
                .. " cites "
                .. tostring(file)
                .. ", which is not a path in "
                .. "the EdgeTX tree. Cite the file you read it from, starting at "
                .. "radio/src/, or move the value to scaffold if it is invented."
        )
    end
    if type(symbol) ~= "string" or symbol == "" then
        refuse(
            name
                .. " cites "
                .. file
                .. " but names no symbol in it. Name the "
                .. "function, macro, enum, or member, so the next reader can check it "
                .. "without searching."
        )
    end
    if value == nil then
        refuse(name .. " claims nothing")
    end

    citations[name] = { file = file, symbol = symbol }
    rawset(firmware, name, value)
    return value
end

--- Where a firmware value came from.
---@param name string
---@return table citation `{file, symbol}`
function support.citation(name)
    local citation = citations[name]
    if not citation then
        refuse("no such firmware value: " .. tostring(name))
    end
    return { file = citation.file, symbol = citation.symbol }
end

--------------------------------------------------------------------------
-- Fonts
--------------------------------------------------------------------------

-- EdgeTX exports font constants as LcdFlags, not as indices: FONT(xx) is
-- `unsigned(FONT_##xx##_INDEX) << 8u`, so SMLSIZE reaches a script as 768. The
-- fixtures used to publish 2 through 6, which made STRING, a widget option
-- type that really is 3, collide with SMLSIZE. On a radio they are 3 and 768
-- and cannot be confused; here they could be, and nothing would have noticed a
-- panel asking for a font where an option type belongs.
local FONTS_H = "radio/src/gui/colorlcd/fonts.h"
local LUA_CONSTANTS = "radio/src/lua/api_general.cpp"

claim("CHAR_DELTA", "radio/src/translations/untranslated.h", "CHAR_DELTA", "\194\136")
claim("TINSIZE", LUA_CONSTANTS, "LROT_NUMENTRY(TINSIZE, FONT(XXS))", 2 * 256)
claim("SMLSIZE", LUA_CONSTANTS, "LROT_NUMENTRY(SMLSIZE, FONT(XS))", 3 * 256)
claim("MIDSIZE", LUA_CONSTANTS, "LROT_NUMENTRY(MIDSIZE, FONT(L))", 4 * 256)
claim("DBLSIZE", LUA_CONSTANTS, "LROT_NUMENTRY(DBLSIZE, FONT(XL))", 5 * 256)
claim("XXLSIZE", LUA_CONSTANTS, "LROT_NUMENTRY(XXLSIZE, FONT(XXL))", 6 * 256)
claim("BOLD", LUA_CONSTANTS, "LROT_NUMENTRY(BOLD, FONT(BOLD))", 1 * 256)
claim("FONT_MASK", FONTS_H, "FONT_MASK", 0x0F00)
claim("RIGHT", "radio/src/gui/colorlcd/libui/libopenui_defines.h", "RIGHT", 0x08)

-- A widget option type, sharing no numbering with the fonts above.
claim("STRING", LUA_CONSTANTS, "LROT_NUMENTRY(STRING, WidgetOption::String)", 3)
claim("CHOICE", LUA_CONSTANTS, "LROT_NUMENTRY(CHOICE, WidgetOption::Choice)", 10)
claim("SWITCH", LUA_CONSTANTS, "LROT_NUMENTRY(SWITCH, WidgetOption::Switch)", 6)

--- Line heights of the font set a 480 x 272 radio is built with.
---
--- `radio/src/fonts/CMakeLists.txt` selects `sml` for 320 x 240 and `lrg` for
--- 800 x 480; everything else, this display included, falls through to `std`.
--- Reading these out of the wrong set is an easy and expensive mistake: the
--- `sml` figures are 54, 33, 23, 14 and 10, and adopting them would rescale
--- every text fitting decision the dashboard makes.
claim(
    "FONT_HEIGHT",
    "radio/src/fonts/lvgl/std/",
    "lv_font_en_{bold_XXL,bold_XL,L,STD,XS,XXS}.c lv_font_t.line_height",
    {
        [firmware.XXLSIZE] = 69,
        [firmware.DBLSIZE] = 40,
        [firmware.MIDSIZE] = 29,
        [firmware.SMLSIZE] = 17,
        [firmware.TINSIZE] = 12,
        -- The standard font, flags 0.
        [0] = 21,
    }
)

--- Baseline offsets of the same font set: pixels from the bottom of a
--- font's line box up to the baseline its glyphs sit on.
---
--- **EdgeTX does not expose this to Lua.** The only font metric a script can
--- ask for is `lcd.sizeText`, and its second return is `getFontHeight`, which
--- is `lv_font_get_line_height` (`gui/colorlcd/fonts.cpp`). There is no
--- binding for ascent or baseline anywhere in `radio/src/lua/`.
---
--- It is nonetheless exactly knowable, because these are compile-time
--- constants of the fonts the firmware ships, in the same generated files the
--- line heights above come from. `decompressFont` copies `base_line` straight
--- from the stored font into the `lv_font_t`, and
--- `lv_draw_sw_letter` places a glyph at
--- `pos.y + (line_height - base_line) - box_h - ofs_y`, so a label whose top
--- is `y` puts its baseline at `y + line_height - base_line`.
---
--- Without them, two labels of different sizes can only be aligned by their
--- tops or their bottoms, and both are wrong: see the test that measures how
--- wrong.
claim(
    "FONT_BASE_LINE",
    "radio/src/fonts/lvgl/std/",
    "lv_font_en_{bold_XXL,bold_XL,L,STD,XS,XXS}.c lv_font_t.base_line",
    {
        [firmware.XXLSIZE] = 15,
        [firmware.DBLSIZE] = 9,
        [firmware.MIDSIZE] = 6,
        [firmware.SMLSIZE] = 4,
        [firmware.TINSIZE] = 3,
        [0] = 5,
    }
)

local FONT_NAMES = {
    [0] = "STDSIZE",
    [firmware.TINSIZE] = "TINSIZE",
    [firmware.SMLSIZE] = "SMLSIZE",
    [firmware.MIDSIZE] = "MIDSIZE",
    [firmware.DBLSIZE] = "DBLSIZE",
    [firmware.XXLSIZE] = "XXLSIZE",
    [firmware.BOLD] = "BOLD",
}

--- How far below the baseline each glyph that descends actually reaches, as
--- a fraction of the font's line height.
---
--- **This is what makes measuring a reading by its ink safe or unsafe.** The
--- dashboard reserves a band from a font's ascent, so the space between a
--- label's baseline and the bottom of its line box is not reserved for
--- anything: whatever is drawn below it may sit there. That is correct for
--- digits, a minus, a point and a colon, none of which reach it, and wrong
--- the moment a label carries a `g` or a `p`.
---
--- Read out of `lv_font_en_STD.c`, whose `glyph_dsc` is uncompressed in the
--- tree. `lv_draw_sw_letter` places a glyph at
--- `pos.y + (line_height - base_line) - box_h - ofs_y`, so a glyph's bottom
--- edge sits `ofs_y` above the baseline and a negative `ofs_y` is a
--- descender of that many pixels. STD's line height is 21 and its base line
--- 5, so the deepest descender in the font -- a bracket at 4 -- still lands
--- inside the line box, which is why the ratios are scaled rather than
--- capped by anything other than the box itself.
---
--- Same limitation as `ADVANCE` below: this is one font's proportions
--- applied to every size, because every font the dashboard actually draws
--- with is LZ4-compressed in `lz4_fonts.h`. It reproduces the shape --
--- which characters descend, and roughly how far -- rather than the radio's
--- exact pixels.
claim("GLYPH_DESCENT", "radio/src/fonts/lvgl/std/", "lv_font_en_STD.c glyph_dsc ofs_y", {
    ["$"] = 2 / 21,
    ["("] = 4 / 21,
    [")"] = 4 / 21,
    [","] = 3 / 21,
    ["/"] = 1 / 21,
    [";"] = 3 / 21,
    ["@"] = 3 / 21,
    ["Q"] = 2 / 21,
    ["["] = 3 / 21,
    ["\\"] = 1 / 21,
    ["]"] = 3 / 21,
    ["_"] = 2 / 21,
    ["g"] = 3 / 21,
    ["j"] = 3 / 21,
    ["p"] = 3 / 21,
    ["q"] = 3 / 21,
    ["y"] = 3 / 21,
    ["{"] = 3 / 21,
    ["|"] = 2 / 21,
    ["}"] = 3 / 21,
})

--- Pixels a string reaches below its baseline in a given font.
---
--- Zero for everything this dashboard's readings are made of. A caller that
--- has measured a label by its ink adds this to find the bottom edge the
--- glyphs actually reach.
---@param font any
---@param text any
---@return integer
function support.textDescent(font, text)
    local height = firmware.FONT_HEIGHT[font]
    if not height then
        return 0
    end

    local deepest = 0
    text = tostring(text == nil and "" or text)
    for index = 1, #text do
        local ratio = firmware.GLYPH_DESCENT[string.sub(text, index, index)]
        if ratio and ratio > deepest then
            deepest = ratio
        end
    end
    if deepest == 0 then
        return 0
    end

    -- Never past the line box: `base_line` is measured from the bottom of the
    -- line, so it is the whole of the space below the baseline and a glyph
    -- cannot be drawn outside the box it is composited into.
    return math.min(math.floor(deepest * height + 0.5), firmware.FONT_BASE_LINE[font])
end

--- Name a font constant, so a failure reads as a font rather than as a number.
--- The real values are four figures, and "expected 1536, got 1280" tells a
--- reader nothing that "expected XXLSIZE, got DBLSIZE" does not tell them at
--- a glance.
---@param value any
---@return string
function support.fontName(value)
    return FONT_NAMES[value] or ("unknown font " .. tostring(value))
end

--------------------------------------------------------------------------
-- Colours
--------------------------------------------------------------------------

local COLORS_H = "radio/src/gui/colorlcd/colors.h"
local COLOR_API = "radio/src/lua/api_colorlcd.cpp"

claim("RGB_FLAG", COLORS_H, "RGB_FLAG", 0x8000)

-- COLOR2FLAGS(color) is `LcdFlags(unsigned(color) << 16u)` and the theme role
-- constants are exported through it, so a script receives the role index
-- shifted into the upper half rather than the index itself.
-- COLOR_THEME_PRIMARY1 is therefore zero, which is worth knowing before
-- writing `if role then`.
claim("COLOR_THEME", COLOR_API, "LROT_NUMENTRY(COLOR_THEME_*, COLOR2FLAGS(*_INDEX))", {
    primary1 = 0 * 65536,
    primary2 = 1 * 65536,
    primary3 = 2 * 65536,
    secondary1 = 3 * 65536,
    secondary2 = 4 * 65536,
    secondary3 = 5 * 65536,
    focus = 6 * 65536,
    edit = 7 * 65536,
    active = 8 * 65536,
    warning = 9 * 65536,
    disabled = 10 * 65536,
})

--- The EdgeTX Default theme, exactly as the firmware ships it.
---
--- These were once invented to match the role *names*, with a green ACTIVE, an
--- amber WARNING and an orange EDIT. The firmware ships none of those: ACTIVE
--- is yellow, EDIT is green and WARNING is red. Mapping dashboard accents onto
--- them by name therefore drew healthy panels yellow and warnings in a red
--- indistinguishable from critical, and the fixture agreed with the mistake so
--- no test could see it.
---
--- The firmware stores these as RGB565 through its RGB() macro; they are
--- written here as the 24-bit values that macro is given.
claim("DEFAULT_COLORS", "radio/src/gui/colorlcd/colors.cpp", "defaultColors", {
    primary1 = 0x000000,
    primary2 = 0xFFFFFF,
    primary3 = 0x0C3F66,
    secondary1 = 0x125E99,
    secondary2 = 0xB6E0F2,
    secondary3 = 0xE4EEF2,
    focus = 0x14A1E5,
    edit = 0x009909,
    active = 0xFFDE00,
    warning = 0xE00000,
    disabled = 0x8C8C8C,
})

--------------------------------------------------------------------------
-- Screen geometry
--------------------------------------------------------------------------

-- Registered beside the colour constants and exported through COLOR2FLAGS, so
-- it arrives shifted left sixteen bits: a TX16S reports 2949120, not 45. A
-- host that never unshifts it falls back to a hard-coded default and is then
-- wrong on every radio whose display class scales the constant.
claim("MENU_HEADER_HEIGHT_PX", "radio/src/gui/colorlcd/libui/etx_lv_theme.h", "EdgeTxStyles::MENU_HEADER_HEIGHT", 45)
claim(
    "MENU_HEADER_HEIGHT_FLAGS",
    LUA_CONSTANTS,
    "LROT_NUMENTRY(MENU_HEADER_HEIGHT, COLOR2FLAGS(...))",
    firmware.MENU_HEADER_HEIGHT_PX * 65536
)

-- The width the firmware keeps clear beside the EdgeTX button. Not exported to
-- Lua at all, which is why the host cannot read it and the dashboard has to
-- carry the number itself.
claim(
    "MENU_HEADER_BUTTONS_LEFT",
    "radio/src/gui/colorlcd/mainview/datastructs_screen.h",
    "MENU_HEADER_BUTTONS_LEFT",
    47
)

--------------------------------------------------------------------------
-- The instruction budget
--------------------------------------------------------------------------

-- MAX_INSTRUCTIONS is (20000/100), used as the LUA_MASKCOUNT interval, and
-- luaHook raises "CPU limit" once its counter passes 100. So the allowance is
-- 20000 instructions, observed 200 at a time.
claim("INSTRUCTION_BUDGET", "radio/src/lua/widgets.cpp", "MAX_INSTRUCTIONS", 20000)
claim(
    "INSTRUCTION_HOOK_COUNT",
    "radio/src/lua/widgets.cpp",
    "lua_sethook(L, luaHook, LUA_MASKCOUNT, MAX_INSTRUCTIONS)",
    200
)

--------------------------------------------------------------------------
-- Telemetry units
--------------------------------------------------------------------------

--- `luaPushLatLon` reports the GPS sensor timeout as delay intervals. The
--- timeout starts at 125 and is decremented every 160 ms; service time uses
--- 10 ms ticks, so each interval is 16 ticks.
claim("GPS_DELAY_TICKS", "radio/src/telemetry/telemetry.cpp", "telemetryInterrupt10ms (160 ms timeout decrement)", 16)

-- getFieldInfo reports a sensor's unit as one of these, and only for telemetry
-- sources: luaGetFieldInfo pushes `unit` inside a MIXSRC_FIRST_TELEM bound, so
-- a switch or a trim carries no unit at all.
claim("UNIT", "radio/src/dataconstants.h", "enum TelemetryUnit", {
    RAW = 0,
    VOLTS = 1,
    AMPS = 2,
    METERS_PER_SECOND = 5,
    FEET_PER_SECOND = 6,
    KMH = 7,
    METERS = 9,
    PERCENT = 13,
    DB = 17,
    DBM = 29,
    CELLS = 38,
    DATETIME = 39,
    GPS = 40,
    -- A sensor whose value is a string rather than a number. Crossfire and
    -- ELRS publish the aircraft's flight mode this way, as `FM`.
    TEXT = 42,
})

--------------------------------------------------------------------------
-- LVGL objects
--------------------------------------------------------------------------

local LVGL_CPP = "radio/src/lua/lua_lvgl_widget.cpp"
local LVGL_H = "radio/src/lua/lua_lvgl_widget.h"

claim(
    "INVALID_OBJECT_MESSAGE",
    LVGL_CPP,
    "LvglWidgetObjectBase::checkLvgl",
    "Invalid object (it has been probably been cleared)."
)

--- A border width only reaches LVGL when the object is built, or when its
--- opacity moves.
---
--- `LvglWidgetBorderedObject::setOpacity` is the only caller of
--- `lv_obj_set_style_border_width`, and it runs behind
--- `LvglParamFuncOrValue::changedValue`, which returns false when the value it
--- is handed equals the one it already holds. `refresh()` passes the current
--- opacity, so a `set{thickness = n}` on an existing object updates the C++
--- member and stops there. A mock that simply stored the thickness reported a
--- weight the radio was never given, which is how a panel could claim a
--- heavier outline for its critical state and draw the resting one.
claim(
    "BORDER_WIDTH_APPLIED_AT",
    LVGL_CPP,
    "LvglWidgetBorderedObject::setOpacity lv_obj_set_style_border_width",
    "build"
)

--- A corner radius is applied in `build` and never again.
--- `LvglWidgetRectangle::build` is the only caller of
--- `lv_obj_set_style_radius` for a rectangle, and `LvglWidgetRectangle` adds
--- no refresh of its own, so `rounded` passed to `set` is parsed and then
--- ignored. It is also raised to the border thickness when thinner:
--- `(rounded >= thickness) ? rounded : thickness`.
claim("ROUNDED_APPLIED_AT", LVGL_CPP, "LvglWidgetRectangle::build lv_obj_set_style_radius", "build")

--- Format of the error an unrecognized property raises.
--- An unknown key is not ignored on a radio: parseParam falls through to
--- luaL_error, so a misspelled property stops the script rather than quietly
--- doing nothing.
claim("INVALID_PROPERTY_FORMAT", LVGL_CPP, "LvglWidgetObjectBase::parseParam", "Invalid property '%s'")

local function keysOf(inherited, ...)
    local set = {}
    for key in pairs(inherited or {}) do
        set[key] = true
    end
    for _, key in ipairs({ ... }) do
        set[key] = true
    end
    return set
end

-- The chain of parseParam overrides for each class, read from the class
-- declarations in lua_lvgl_widget.h. Note that left, right, top and bottom are
-- nested inside borderPad rather than being keys in their own right, and that
-- children, type and name are accepted and ignored rather than rejected.
local OBJECT_BASE = keysOf(
    nil,
    "x",
    "y",
    "w",
    "h",
    "color",
    "opacity",
    "visible",
    "size",
    "pos",
    "floating",
    "children",
    "type",
    "name"
)
local OBJECT = keysOf(OBJECT_BASE, "flexFlow", "flexPad", "borderPad", "active")
local BOX = keysOf(OBJECT, "align", "scrollBar", "scrollDir", "scrollTo", "scrolled")
local BORDERED = keysOf(BOX, "thickness", "filled")
local ROUND = keysOf(BORDERED, "radius")

claim("PROPERTY_KEYS", LVGL_H, "LvglWidget* parseParam overrides", {
    box = BOX,
    rectangle = keysOf(BORDERED, "rounded"),
    arc = keysOf(ROUND, "rounded", "startAngle", "endAngle", "bgColor", "bgOpacity", "bgStartAngle", "bgEndAngle"),
    label = keysOf(OBJECT_BASE, "align", "text", "font"),
    image = keysOf(OBJECT, "file", "fill"),
    triangle = keysOf(OBJECT_BASE, "pts"),
    line = keysOf(OBJECT_BASE, "pts", "thickness", "rounded"),
    -- EdgeTX 2.12.4 LvglWidgetLineBase parses dashed hline/vline styles.
    hline = keysOf(OBJECT, "rounded", "dashGap", "dashWidth"),
    vline = keysOf(OBJECT, "rounded", "dashGap", "dashWidth"),
    dialog = keysOf(OBJECT, "title", "close"),
    setting = keysOf(OBJECT, "title"),
    button = keysOf(OBJECT, "text", "press", "longpress", "textColor", "cornerRadius"),
    choice = keysOf(OBJECT, "title", "values", "get", "set", "filter", "popupWidth"),
    toggle = keysOf(OBJECT, "get", "set"),
    numberEdit = keysOf(OBJECT, "get", "set", "edited", "min", "max", "display"),
    textEdit = keysOf(OBJECT, "value", "length", "set"),
    source = keysOf(OBJECT, "get", "set", "filter"),
    switch = keysOf(OBJECT, "get", "set", "filter"),
    timer = keysOf(OBJECT, "get", "set"),
})

--- Keys EdgeTX reads as a colour.
claim("COLOR_PROPERTY_KEYS", LVGL_CPP, "LvglWidgetObjectBase::parseParam color", { color = true, bgColor = true })

--- The error a radio raises when a field is assigned onto an LVGL object.
---
--- Every object Lua receives from `lvgl.*` is userdata, not a table:
--- `LvglWidgetObjectBase::getRef` calls `lua_newuserdata` for a single
--- pointer and attaches a metatable, and userdata carries no fields of its
--- own. The metatables are `lvgl_base_mt` and `lvgl_mt`
--- (`lua/api_colorlcd_lvgl.cpp`), and neither declares `__newindex` -- they
--- hold `__gc`, `__index` pointing at themselves, and the object methods.
---
--- Lua 5.3 handles an assignment to userdata in `luaV_finishset`: with no
--- `__newindex` to call there is nowhere to put the value, so it raises
--- `luaG_typeerror(L, t, "index")`. The value is silently accepted by any
--- stand-in that is a plain table, which is what let a field written onto a
--- label pass every test here and break every panel on the radio.
claim(
    "OBJECT_FIELD_WRITE_MESSAGE",
    "radio/src/lua/api_colorlcd_lvgl.cpp",
    "lvgl_base_mt / lvgl_mt have no __newindex",
    "attempt to index a userdata value"
)

--------------------------------------------------------------------------
-- Seal the namespace
--------------------------------------------------------------------------

-- Anything that reached `firmware` without going through claim() is caught
-- here, before a single test runs.
for name in pairs(firmware) do
    if not citations[name] then
        refuse(
            "firmware."
                .. name
                .. " has no citation.\n"
                .. "  Every value in the firmware namespace is a claim about the radio, "
                .. "and an uncited claim is indistinguishable from a guess.\n"
                .. "  Add it with claim(name, file, symbol, value), naming the file "
                .. "under radio/src/ and the symbol you read it from,\n"
                .. "  or put it in support.scaffold if it is invented test data."
        )
    end
end

setmetatable(firmware, {
    __newindex = function(_, name)
        refuse(
            "firmware."
                .. tostring(name)
                .. " was assigned directly. Add it "
                .. "with claim(name, file, symbol, value) so it carries a citation."
        )
    end,
    __metatable = false,
})

support.firmware = firmware

--------------------------------------------------------------------------
-- The scaffold namespace: invented, and owed nothing
--------------------------------------------------------------------------

--- Values this suite made up. A reviewer can skip all of it.
---
--- The display size is here rather than in `firmware` deliberately. Which
--- panel to test against is a choice we made, not something read out of the
--- firmware: EdgeTX sets LCD_W and LCD_H per target, and 480 x 272 is simply
--- the TX16S-class screen this project aims at.
support.scaffold = {
    DISPLAY_WIDTH = 480,
    DISPLAY_HEIGHT = 272,
    MODEL_FILENAME = "test-model.yml",
    MODEL_NAME = "Test Model",
    MODEL_BITMAP = "plane.png",
    MODEL_LABELS = "fpv",
    -- A pilot in Zurich, with the model a little to the north east.
    PILOT_LATITUDE = 47.3700,
    PILOT_LONGITUDE = 8.5400,
    MODEL_LATITUDE = 47.3769,
    MODEL_LONGITUDE = 8.5417,
}

--------------------------------------------------------------------------
-- Installers
--------------------------------------------------------------------------

--- Publish the constants any Lua module may read.
---
--- Deliberately small, and deliberately separate from the rest. The unit suite
--- installs this and the colour surface and nothing else, which is what proves
--- a lib module works without a host: if one call installed everything, a
--- module that had quietly started reading `lvgl` or `model` would keep
--- passing here and fail on a radio.
function support.constants()
    TINSIZE = firmware.TINSIZE
    SMLSIZE = firmware.SMLSIZE
    MIDSIZE = firmware.MIDSIZE
    DBLSIZE = firmware.DBLSIZE
    XXLSIZE = firmware.XXLSIZE
    BOLD = firmware.BOLD
    RIGHT = firmware.RIGHT
    STRING = firmware.STRING
    CHOICE = firmware.CHOICE
    SWITCH = firmware.SWITCH
end

--- Publish `lcd`, and the theme role constants it answers for.
---
---@param options? table `{roles = <role name to 24-bit colour>}`, to test a
---   palette other than the one the firmware ships.
---@return table handle
--- Per-character advances, as a fraction of a font's line height.
---
--- **What this models, and what it does not.** EdgeTX measures text by
--- summing the real advance of every glyph: `luaLcdSizeText` calls
--- `getTextWidth`, which is `lv_txt_get_width(s, len, getFont(flags), 0,
--- LV_TEXT_FLAG_EXPAND)` over the font's own `glyph_dsc`. This reproduces
--- the **shape** of that -- a proportional font where a decimal point is a
--- fifth of a line height and an `m` is two thirds -- and it does not
--- reproduce the **numbers**, because it cannot.
---
--- The ratios below are real, measured out of
--- `radio/src/fonts/lvgl/std/lv_font_en_STD.c`, whose `glyph_dsc` is
--- uncompressed in the tree: `adv_w` is in sixteenths and
--- `lv_font_fmt_txt_get_glyph_dsc` rounds it with `(adv_w + 8) >> 4`, so a
--- digit is 9 px of a 21 px line and a `.` is 4. Every other font the
--- dashboard actually draws with -- XXS, XS, L, bold XL, bold XXL -- is
--- LZ4-compressed in `lz4_fonts.h` and its advances are not readable from
--- source at all. So one font's proportions are applied to every size, and
--- the bold faces in particular will be wider on a radio than they are
--- here.
---
--- That is a limitation worth stating loudly rather than papering over: a
--- mock that looked exact and was not would be worse than this one. What it
--- buys is the thing that matters, which is that it disagrees with the 0.58
--- flat estimate -- `7.9` is 22 px here against the estimate's 37 -- so a
--- test can tell measured placement from estimated placement. A model that
--- merely repeated the estimate could not.
local ADVANCE = {
    ["'"] = 0.134,
    [","] = 0.149,
    [";"] = 0.161,
    ["j"] = 0.182,
    [":"] = 0.185,
    ["i"] = 0.185,
    ["l"] = 0.185,
    ["|"] = 0.185,
    [" "] = 0.188,
    ["!"] = 0.196,
    ["."] = 0.199,
    ["["] = 0.202,
    ["]"] = 0.202,
    ["I"] = 0.208,
    ["-"] = 0.211,
    ["`"] = 0.235,
    ['"'] = 0.244,
    ["t"] = 0.250,
    ["r"] = 0.259,
    ["{"] = 0.259,
    ["}"] = 0.259,
    ["("] = 0.262,
    [")"] = 0.265,
    ["f"] = 0.265,
    ["\\"] = 0.313,
    ["/"] = 0.316,
    ["^"] = 0.319,
    ["*"] = 0.327,
    ["_"] = 0.345,
    ["?"] = 0.360,
    ["y"] = 0.360,
    ["v"] = 0.369,
    ["x"] = 0.378,
    ["z"] = 0.378,
    ["<"] = 0.387,
    ["k"] = 0.387,
    ["s"] = 0.393,
    [">"] = 0.399,
    ["c"] = 0.399,
    ["e"] = 0.405,
    ["L"] = 0.411,
    ["a"] = 0.414,
    ["="] = 0.420,
    ["J"] = 0.420,
    ["h"] = 0.420,
    ["n"] = 0.420,
    ["u"] = 0.420,
    ["F"] = 0.423,
    ["+"] = 0.432,
    ["E"] = 0.435,
    ["o"] = 0.435,
    ["q"] = 0.435,
    ["S"] = 0.452,
    ["T"] = 0.455,
    ["Z"] = 0.455,
    ["Y"] = 0.458,
    ["#"] = 0.470,
    ["R"] = 0.470,
    ["&"] = 0.473,
    ["B"] = 0.473,
    ["K"] = 0.479,
    ["X"] = 0.479,
    ["P"] = 0.482,
    ["V"] = 0.485,
    ["U"] = 0.494,
    ["A"] = 0.497,
    ["C"] = 0.497,
    ["D"] = 0.500,
    ["G"] = 0.518,
    ["~"] = 0.518,
    ["O"] = 0.524,
    ["Q"] = 0.524,
    ["H"] = 0.545,
    ["N"] = 0.545,
    ["%"] = 0.560,
    ["w"] = 0.571,
    ["M"] = 0.667,
    ["m"] = 0.667,
    ["W"] = 0.676,
    ["@"] = 0.685,
}

--- Digits and `$` share one advance, which is what makes a reading's width
--- depend on how many decimal points it has rather than how large it is.
for _, digit in ipairs({ "$", "0", "1", "2", "3", "4", "5", "6", "7", "8", "9", "b", "d", "g", "p" }) do
    ADVANCE[digit] = 0.4286
end

--- Anything outside the table gets a digit's width, which is the middle of
--- the range and the commonest character in a reading.
local DEFAULT_ADVANCE = 0.4286

--- Width of a string at a line height, from the advances above.
---
--- **One model, both callers.** `sizeText` and the wrap model used to hold
--- separate opinions about the same firmware function: this one summed real
--- per-glyph advances while the wrap model charged a flat 0.58 per
--- character. The firmware has no such split -- `lv_txt_get_size` breaks a
--- line and then measures it with `lv_txt_get_width`, the very call
--- `luaLcdSizeText` exposes (`thirdparty/lvgl/src/misc/lv_txt.c`) -- so a
--- fixture carrying two models had one of them contradicting the firmware it
--- cites. The generous one was the wrap model, which reported labels
--- wrapping that a radio draws on a single line.
local function advanceWidth(text, height)
    local width = 0
    for index = 1, #text do
        local ratio = ADVANCE[string.sub(text, index, index)] or DEFAULT_ADVANCE
        width = width + ratio * height
    end
    return math.floor(width + 0.5)
end

function support.lcd(options)
    options = options or {}

    --- Pack a 24-bit colour into RGB565, as EdgeTX's RGB() macro does.
    local function toRgb565(rgb)
        local red = math.floor(rgb / 65536) % 256
        local green = math.floor(rgb / 256) % 256
        local blue = rgb % 256
        return math.floor(red * 31 / 255) * 2048 + math.floor(green * 63 / 255) * 32 + math.floor(blue * 31 / 255)
    end

    --- Build the LcdFlags word EdgeTX hands a script for a colour.
    ---
    --- One encoder, because the firmware has one shape. luaRGB returns
    --- COLOR2FLAGS(RGB(r, g, b)) | RGB_FLAG and luaLcdGetColor returns
    --- colorToRGB(flags) & (COLOR_MASK(~0u) | RGB_FLAG): RGB565 in the upper
    --- half, RGB_FLAG in the lower. Encoding the two separately is exactly how
    --- the read side came to be corrected while the write side spent a day
    --- returning a bare 24-bit value, which made a palette token and a display
    --- value the same number and left nothing able to tell them apart.
    ---
    --- Cached because both firmware entry points are C functions that cost a
    --- script no VM instructions at all. The dashboard's budget should measure
    --- the dashboard, not arithmetic the radio does for free.
    local cache = {}
    local function toLcdFlags(rgb)
        local cached = cache[rgb]
        if cached then
            return cached
        end

        cached = toRgb565(rgb) * 65536 + firmware.RGB_FLAG
        cache[rgb] = cached
        return cached
    end

    local theme = firmware.COLOR_THEME
    COLOR_THEME_PRIMARY1 = theme.primary1
    COLOR_THEME_PRIMARY2 = theme.primary2
    COLOR_THEME_PRIMARY3 = theme.primary3
    COLOR_THEME_SECONDARY1 = theme.secondary1
    COLOR_THEME_SECONDARY2 = theme.secondary2
    COLOR_THEME_SECONDARY3 = theme.secondary3
    COLOR_THEME_FOCUS = theme.focus
    COLOR_THEME_EDIT = theme.edit
    COLOR_THEME_ACTIVE = theme.active
    COLOR_THEME_WARNING = theme.warning
    COLOR_THEME_DISABLED = theme.disabled

    -- Role constant to 24-bit colour, so getColor can answer by role.
    local palette = options.roles or firmware.DEFAULT_COLORS
    local roles = {}
    for name, role in pairs(theme) do
        roles[role] = palette[name]
    end

    --- `lcd.sizeText(text, flags)`: the width and the line height.
    ---
    --- Ungated, unlike every other drawing entry point in `api_colorlcd.cpp`.
    --- `luaLcdSizeText` carries no `luaLcdAllowed` or `luaLcdBuffer` check
    --- because it touches neither: it reads font metrics and returns. That is
    --- why a widget may call it from `create` and `update` rather than only
    --- while painting.
    local function sizeText(text, flags)
        local height = firmware.FONT_HEIGHT[flags]
        if type(height) ~= "number" then
            height = firmware.FONT_HEIGHT[firmware.SMLSIZE]
        end
        if type(text) ~= "string" or text == "" then
            return 0, height
        end

        return advanceWidth(text, height), height
    end

    lcd = {
        -- EdgeTX accepts lcd.RGB(r, g, b) or a single packed lcd.RGB(rgb), and
        -- returns a flag word either way.
        RGB = function(red, green, blue)
            if green ~= nil then
                red = red * 65536 + green * 256 + blue
            end
            return toLcdFlags(red)
        end,
        -- luaLcdGetColor answers nil for a role it does not recognize.
        getColor = function(role)
            local rgb = roles[role]
            if rgb == nil then
                return nil
            end
            return toLcdFlags(rgb)
        end,
        sizeText = sizeText,
    }

    --- Swap the glyph summing out while a callback is being measured.
    ---
    --- `sizeText` is C on a radio -- `lv_txt_get_width` over a decompressed
    --- font -- and costs a script nothing beyond the call itself. Here it is a
    --- Lua loop over the string: measured, 101 instructions against the 34 a
    --- radio pays for the same call. Leaving it in the measured path would
    --- bill the dashboard 67 instructions per call for the fixture's own
    --- arithmetic, which is the mistake property validation and the write
    --- counters are both swapped out to avoid.
    ---
    --- The stand-in answers exactly what the summing would, from a cache, so a
    --- measured callback lays out identically to an unmeasured one. Charging
    --- nothing is the point; answering differently would not be.
    ---
    --- Nested by font and then by string rather than keyed on a concatenation
    --- of the two: building that key was itself most of what the stand-in
    --- cost, and a fixture that charges for the thing it is trying not to
    --- charge for has only moved the problem.
    local measured = {}
    local function cachedSizeText(text, flags)
        local byFont = measured[flags]
        if byFont == nil then
            byFont = {}
            measured[flags] = byFont
        end
        local width = byFont[text]
        if width == nil then
            width = sizeText(text, flags)
            byFont[text] = width
        end
        return width, firmware.FONT_HEIGHT[flags] or firmware.FONT_HEIGHT[firmware.SMLSIZE]
    end

    local function setTextMeasurement(enabled)
        lcd.sizeText = enabled and sizeText or cachedSizeText
    end

    return {
        toRgb565 = toRgb565,
        toLcdFlags = toLcdFlags,
        roles = roles,
        palette = palette,
        sizeText = sizeText,
        setTextMeasurement = setTextMeasurement,
        clearTextMeasurements = function()
            measured = {}
        end,
    }
end

--- Publish `lvgl`, and the screen geometry a host reads from globals.
---@return table handle
function support.lvgl()
    MENU_HEADER_HEIGHT = firmware.MENU_HEADER_HEIGHT_FLAGS

    local objects = {}
    local pendingClears = {}
    local refCallbacks = {}
    local tempParent
    local deferCleanup = false
    local appMode = false
    local fullScreen = false
    local validateProperties = true

    --- Emulate the firmware's post-callback ref cleanup.
    ---
    --- LvglWidgetObjectBase::clear only sets clearRequest and destroys windows.
    --- The reference cleanup happens later, in callRefs, and clearChildRefs then
    --- invalidates every reference in that object's child list, including ones
    --- created after the clear but within the same callback. Modelling clear()
    --- as an immediate flag hid a real defect, so this mirrors the ordering.
    local function reachable(object)
        local parent = object.parent or object.registeredParent
        while parent do
            -- LvglWidgetObjectBase::callRefs visits children only while visible.
            if parent.hidden or parent.clearRequest then
                return false
            end
            parent = parent.parent or parent.registeredParent
        end
        return true
    end

    local function settle()
        if deferCleanup then
            return
        end
        if #pendingClears == 0 and #refCallbacks == 0 then
            return
        end
        local active = {}
        for _, object in ipairs(refCallbacks) do
            if not object.invalid then
                if not object.clearRequest and reachable(object) then
                    rawset(object, "hidden", not object.properties.visible())
                else
                    active[#active + 1] = object
                end
            end
        end
        refCallbacks = active

        local pending = pendingClears
        pendingClears = {}
        for _, object in ipairs(pending) do
            rawset(object, "clearRequest", false)
            for _, child in ipairs(object.children) do
                rawset(child, "invalid", true)
            end
            rawset(object, "children", {})
        end
    end

    --- Model how the firmware actually places a round object.
    ---
    --- EdgeTX positions an arc by its centre but stores a corner, and
    --- LvglWidgetRoundObject::refresh subtracts the radius twice: once inside
    --- setRadius, and again through the inherited setPos, which receives members
    --- that already hold a corner. Every update therefore walks an arc up and to
    --- the left by its own radius. A mock that records the coordinates it was
    --- handed cannot see that, which is why dials drifted off the radio while
    --- these tests stayed green.
    local function newRoundGeometry(properties)
        local fwX = properties.x or 0
        local fwY = properties.y or 0
        local fwRadius = properties.radius or 0
        local drawn = { x = 0, y = 0 }

        -- LvglWidgetRoundObject::setPos, which subtracts the radius before
        -- delegating to LvglWidgetObject::setPos.
        local function setPos(nx, ny)
            fwX = nx - fwRadius
            fwY = ny - fwRadius
            drawn.x, drawn.y = fwX, fwY
        end

        local function setRadius(r)
            fwX = fwX + fwRadius
            fwY = fwY + fwRadius
            fwRadius = r
            setPos(fwX, fwY)
        end

        -- build() runs setPos then setRadius and never calls refresh, which is why
        -- a dial is only ever misplaced after its first update.
        setPos(fwX, fwY)
        setRadius(fwRadius)

        return {
            drawn = drawn,
            radius = function()
                return fwRadius
            end,
            -- update(): getParams overwrites only the supplied members, then
            -- refresh() runs setRadius followed by the inherited setPos.
            refresh = function(changes)
                if changes.x ~= nil then
                    fwX = changes.x
                end
                if changes.y ~= nil then
                    fwY = changes.y
                end
                if changes.radius ~= nil then
                    fwRadius = changes.radius
                end
                setRadius(fwRadius)
                setPos(fwX, fwY)
            end,
        }
    end

    --- Reject exactly what the radio rejects.
    ---
    --- An unknown property raises on hardware, so a mock that accepts every key
    --- turns a misspelling into a silent no-op there and a pass here. A colour
    --- must additionally be a word lcd.RGB produced: the dashboard holds its
    --- palette twice, as 24-bit tokens for arithmetic and as display values for
    --- drawing, and handing an object the former paints a colour belonging to no
    --- theme at all. The radio cannot report that; this can.
    local propertyKeys = firmware.PROPERTY_KEYS
    local colorKeys = firmware.COLOR_PROPERTY_KEYS
    local rgbFlag = firmware.RGB_FLAG

    local function checkProperties(kind, properties)
        local accepted = propertyKeys[kind]
        if not accepted then
            return
        end

        for key, value in pairs(properties) do
            if not accepted[key] then
                error(string.format(firmware.INVALID_PROPERTY_FORMAT, tostring(key)) .. " on " .. kind, 0)
            end
            if colorKeys[key] and (type(value) ~= "number" or value % 65536 ~= rgbFlag) then
                error(kind .. "." .. key .. " is not a colour lcd.RGB returned: " .. tostring(value), 0)
            end
        end
    end

    local function assertUsable(object)
        if object.invalid then
            error(firmware.INVALID_OBJECT_MESSAGE, 0)
        end
    end

    --- Refuse a field written onto an LVGL object, the way a radio does.
    ---
    --- `__metatable` is set so nothing can lift the seal with `setmetatable`,
    --- and the message carries the radio's own wording plus the key, because a
    --- bare type error tells a reader what happened and not what they wrote.
    --- The harness reaches its own bookkeeping with `rawset`, which is the
    --- honest admission that those fields are the fixture's and not the
    --- firmware's.
    local objectSeal = {
        __metatable = false,
        __newindex = function(object, key)
            error(
                firmware.OBJECT_FIELD_WRITE_MESSAGE
                    .. " (assigning '"
                    .. tostring(key)
                    .. "' to a "
                    .. tostring(object.kind)
                    .. "). LVGL objects are userdata on a radio and hold no fields;"
                    .. " keep host bookkeeping beside the object, never on it.",
                0
            )
        end,
    }

    -- The body is repeated rather than shared, and validation is exchanged
    -- rather than tested for, because both a second call and an upvalue test
    -- cost the measured callback instructions the radio never pays. parseParam
    -- is C++; charging our stand-in for it to a Lua budget measures the fixture.
    --- `writes` counts calls from Lua into LVGL on this object. It is this
    --- harness's own bookkeeping, not a firmware value: nothing in EdgeTX
    --- exposes it. It exists so a test can see work that leaves no trace on
    --- screen, such as a panel repositioning a label it has hidden, which is
    --- otherwise invisible to every assertion and therefore free to grow.
    --- firmware: a Lua label is `lv_label_create` with a font style and nothing
    --- else (`etx_label_create`, `gui/colorlcd/libui/etx_lv_theme.cpp`), so its
    --- long mode is LVGL's default, which `lv_label_constructor` sets to
    --- `LV_LABEL_LONG_WRAP` (`thirdparty/lvgl/src/widgets/lv_label.c`). And a
    --- height of zero is not zero: `LvglSimpleWidgetObject::parseParam` turns it
    --- into `LV_SIZE_CONTENT` (`lua/lua_lvgl_widget.cpp`).
    ---
    --- Together those mean a label with an explicit width and `h = 0` whose
    --- text is wider than that width **wraps onto another line and grows
    --- downward**, into whatever the panel draws beneath it. Nothing about the
    --- text's content changes, so no assertion about what a label says can see
    --- it; only its height can.
    ---
    --- The line count is measured with the same per-glyph advances `sizeText`
    --- sums, because the firmware uses one function for both.
    local function wrappedHeight(properties)
        local text = properties.text
        local width = properties.w
        if type(text) ~= "string" or text == "" then
            return nil
        end

        local heights = firmware.FONT_HEIGHT
        local font = properties.font
        local height = type(font) == "function" and heights[font()] or heights[font] or heights[firmware.SMLSIZE]

        -- firmware: a width of zero, or none at all, is not zero. `parseParam`
        -- turns `w == 0` into `LV_SIZE_CONTENT` (`lua/lua_lvgl_widget.cpp`) and a
        -- label that was never given one keeps LVGL's default, which is the same
        -- thing. A label sized to its own content has no edge to wrap at, so it
        -- is one line however long its text is -- and it is the caller's job to
        -- have put it somewhere that much text fits.
        --
        -- Answering nil here instead, as this did, is worse than wrong: a test
        -- asking how many lines a content-sized label took got no answer rather
        -- than the answer, and `assertEqual(lines, 1)` failed on a label that
        -- cannot wrap.
        if type(width) ~= "number" or width <= 0 then
            return height, 1
        end

        -- Measured with the same per-glyph advances `sizeText` sums, because
        -- the firmware uses one function for both: `lv_txt_get_size` breaks a
        -- line with `_lv_txt_get_next_line` and then measures it with
        -- `lv_txt_get_width`, the very call `luaLcdSizeText` exposes
        -- (`thirdparty/lvgl/src/misc/lv_txt.c`).
        --
        -- This used to charge a flat ratio per character while `sizeText` beside
        -- it charged the real ones, so one fixture held two disagreeing models
        -- of the same firmware function -- and the wrap model was the generous
        -- one, which reports a label wrapping that a radio draws on one line.
        local lines = math.max(1, math.ceil(advanceWidth(text, height) / width))
        return lines * height, lines
    end

    --- EdgeTX copies `pts` into a C array (LvglWidgetLine::getPts reads
    --- lua_rawlen points), so later changes to the Lua table don't show.
    local function copyPoints(properties)
        -- The firmware copies in C; keep the copy off instruction counts.
        local hook, mask, count = debug.gethook()
        debug.sethook()
        local copy, points = {}, {}
        for key, value in pairs(properties) do
            copy[key] = value
        end
        for index = 1, rawlen(properties.pts) do
            local point = properties.pts[index]
            points[index] = { point[1], point[2] }
        end
        copy.pts = points
        if hook then
            debug.sethook(hook, mask, count)
        end
        return copy
    end

    local function setChecked(object, changes)
        assertUsable(object)
        if changes.pts then
            changes = copyPoints(changes)
        end
        rawset(object, "writes", object.writes + 1)
        checkProperties(object.kind, changes)
        -- EdgeTX v2.12.4 LvglParamFuncOrValue::parse overwrites the registry
        -- reference without unref'ing the old callback (lua/lua_lvgl_widget.cpp).
        if type(changes.font) == "function" and type(object.properties.font) == "function" then
            local retained = rawget(object, "replacedFontRefs")
            if not retained then
                retained = {}
                rawset(object, "replacedFontRefs", retained)
            end
            retained[#retained + 1] = object.properties.font
        end
        for key, value in pairs(changes) do
            object.properties[key] = value
        end
        if object.kind == "label" then
            local drawn, lines = wrappedHeight(object.properties)
            rawset(object, "drawnHeight", drawn)
            rawset(object, "lines", lines)
        end
        if object.round then
            object.round.refresh(changes)
        end
    end

    --- No write counting here. Turning property validation off is what the
    --- budget harness does before it measures, and the counters have to go
    --- with it: a real object's setter is C++, so counting the call in Lua
    --- would bill the script for work the radio does not do.
    --- No wrap recomputation here, for the same reason there is no write
    --- counting: this is the setter the budget harness swaps in before it
    --- measures, and LVGL lays a label out in C. Charging a Lua stand-in for
    --- it to a widget callback measures the fixture and slowly squeezes the
    --- thing being measured.
    local function setUnchecked(object, changes)
        assertUsable(object)
        if changes.pts then
            changes = copyPoints(changes)
        end
        for key, value in pairs(changes) do
            object.properties[key] = value
        end
        if object.round then
            object.round.refresh(changes)
        end
    end

    local function clearObject(object)
        assertUsable(object)
        rawset(object, "cleared", true)
        if not object.clearRequest then
            rawset(object, "clearRequest", true)
            pendingClears[#pendingClears + 1] = object
            -- A visible callback next runs one callRefs after clearing children.
            if type(object.properties.visible) == "function" then
                refCallbacks[#refCallbacks + 1] = object
            end
        end
    end

    local function newObject(kind, parent, properties)
        if properties.pts then
            properties = copyPoints(properties)
        end
        if validateProperties then
            checkProperties(kind, properties)
        end
        local object = {
            kind = kind,
            parent = parent,
            properties = properties,
            children = {},
            cleared = false,
            hidden = false,
            invalid = false,
            writes = 0,
            visibilityCalls = 0,
            builtFullscreen = fullScreen,
            set = validateProperties and setChecked or setUnchecked,
            clear = clearObject,
        }
        -- What an LVGL object *is*, not merely what it accepts.
        --
        -- Everything above this line is this harness's own inspection surface,
        -- and it is set before the seal goes on because a radio has no equivalent
        -- to set. What a radio hands back is userdata -- see
        -- firmware.OBJECT_FIELD_WRITE_MESSAGE -- and userdata holds no fields, so
        -- decorating one with a Lua value raises rather than being stored.
        --
        -- The refusing setter already models what an object accepts through
        -- `set`. This models what the object is, which is a different thing and
        -- the one that was missing: a field written straight onto a label passed
        -- every test here and broke every panel on the radio, because a table
        -- takes any name you give it and userdata takes none.
        --
        -- A label's drawn height follows its text, because `h = 0` is
        -- `LV_SIZE_CONTENT` and the default long mode wraps.
        if kind == "label" then
            object.drawnHeight, object.lines = wrappedHeight(properties)
        end

        if kind == "arc" then
            object.round = newRoundGeometry(properties)
        end
        -- A rectangle's border width and corner radius reach LVGL when the object
        -- is built and never again, so what the radio actually paints is fixed
        -- here. `properties` keeps whatever Lua last passed; `painted` is what is
        -- on the screen, and the two diverge exactly where the firmware discards
        -- an update.
        if kind == "rectangle" then
            object.painted = {
                borderWidth = properties.filled and 0 or (properties.thickness or 0),
                -- LvglWidgetRectangle::build raises a radius thinner than the border.
                radius = math.max(
                    properties.rounded or 0,
                    (properties.rounded or 0) > 0 and (properties.thickness or 0) or 0
                ),
            }
        end

        -- Sealed last, so everything above is a plain store rather than a
        -- `rawset` call. Behind the same switch as property validation, and for
        -- the same reason: a radio's object is userdata already and pays nothing
        -- to become so, while sealing every object this host builds, and reaching
        -- past the seal afterwards, cost 276 instructions of the worst callback.
        -- A number that moves when only the harness changed is the harness.
        if validateProperties then
            setmetatable(object, objectSeal)
        end

        if parent then
            parent.children[#parent.children + 1] = object
        elseif tempParent then
            -- LuaScriptManager::saveLvglObjectRef files an object created during
            -- another object's construction under that object, not top level.
            rawset(object, "registeredParent", tempParent)
            tempParent.children[#tempParent.children + 1] = object
        end
        objects[#objects + 1] = object
        return object
    end

    local function constructor(kind)
        return function(first, second)
            local properties = second or first
            if kind == "textEdit" then
                assert(type(properties.value) == "string", "native textEdit value must be a string")
            elseif kind == "toggle" and properties.get then
                local value = properties.get()
                assert(type(value) == "number" and value % 1 == 0, "native toggle getter must return an integer")
            end
            local object = second and newObject(kind, first, second) or newObject(kind, nil, first)
            -- LvglWidgetObjectBase::create runs callRefs while luaLvglObjEx still
            -- has the explicit parent installed as the temporary parent.
            if second and type(properties.visible) == "function" then
                local previous = tempParent
                tempParent = first
                local ok, failure = pcall(properties.visible)
                tempParent = previous
                if not ok then
                    error(failure, 0)
                end
            end
            return object
        end
    end

    local function plainHide(object)
        rawset(object, "hidden", true)
    end
    local function plainShow(object)
        rawset(object, "hidden", false)
    end

    local function countedHide(object)
        rawset(object, "visibilityCalls", object.visibilityCalls + 1)
        rawset(object, "hidden", true)
    end

    local function countedShow(object)
        rawset(object, "visibilityCalls", object.visibilityCalls + 1)
        rawset(object, "hidden", false)
    end

    local menu, confirmation, message
    -- `confirm` and `message` are popups (`luaLvglPopup` in
    -- radio/src/lua/api_colorlcd_lvgl.cpp), returning nothing to Lua, with the
    -- keys `LvglWidgetConfirmDialog` and `LvglWidgetMessageDialog` parse.
    local function popupKeys(properties, allowed)
        for key in pairs(properties) do
            assert(allowed[key], "native popup has no property " .. tostring(key))
        end
        assert(type(properties.title) == "string", "native popup needs a title")
    end
    lvgl = {
        -- radio/src/dataconstants.h SwitchTypes, exported by api_colorlcd_lvgl.cpp.
        SW_LOGICAL_SWITCH = 4,
        SW_CLEAR = 1048576,
        clear = function()
            for _, object in ipairs(objects) do
                if not object.parent and not object.registeredParent and not object.invalid then
                    clearObject(object)
                    rawset(object, "hidden", true)
                    rawset(object, "hostRetired", true)
                end
            end
        end,
        box = constructor("box"),
        rectangle = constructor("rectangle"),
        label = constructor("label"),
        arc = constructor("arc"),
        triangle = constructor("triangle"),
        line = constructor("line"),
        hline = constructor("hline"),
        vline = constructor("vline"),
        image = constructor("image"),
        -- radio/src/lua/api_colorlcd_lvgl.cpp: qrcode creates LvglWidgetQRCode;
        -- lua_lvgl_widget.cpp parses data and bgColor in addition to geometry.
        qrcode = constructor("qrcode"),
        dialog = constructor("dialog"),
        setting = constructor("setting"),
        button = constructor("button"),
        choice = constructor("choice"),
        toggle = constructor("toggle"),
        numberEdit = constructor("numberEdit"),
        textEdit = constructor("textEdit"),
        source = constructor("source"),
        switch = constructor("switch"),
        timer = constructor("timer"),
        menu = function(properties)
            assert(type(properties.title) == "string", "native menu needs a title")
            assert(type(properties.values) == "table", "native menu needs selection values")
            menu = properties
        end,
        confirm = function(properties)
            popupKeys(properties, { title = true, message = true, confirm = true, cancel = true })
            confirmation = properties
        end,
        message = function(properties)
            popupKeys(properties, { title = true, message = true, details = true })
            message = properties
        end,
        close = function(object)
            if object.properties.close then
                object.properties.close()
            end
            clearObject(object)
        end,
        -- `visibilityCalls` is counted for the same reason as `writes`: telling
        -- an already-hidden object to hide again changes nothing on screen and
        -- so cannot be seen by any assertion about what is drawn.
        hide = countedHide,
        show = countedShow,
        disable = function(object)
            rawset(object, "disabled", true)
        end,
        isAppMode = function()
            return appMode
        end,
        -- **`isFullScreen`, with a capital S.** The C function is
        -- `luaLvglIsFullscreen` but the name the firmware registers is
        -- `isFullScreen` (radio/src/lua/api_colorlcd_lvgl.cpp:447). Spelled the
        -- other way here, the widget's own guarded read would find nothing,
        -- return false, and every fullscreen assertion would pass against a
        -- radio that never goes fullscreen.
        isFullScreen = function()
            return fullScreen
        end,
    }

    local width = support.scaffold.DISPLAY_WIDTH
    local height = support.scaffold.DISPLAY_HEIGHT
    local handle = { settle = settle, objects = objects }
    function handle.menu()
        return menu
    end
    function handle.confirm()
        return confirmation
    end
    function handle.message()
        return message
    end

    function handle.replacedFontRefCount()
        local count = 0
        for _, object in ipairs(objects) do
            local refs = rawget(object, "replacedFontRefs")
            count = count + (refs and #refs or 0)
        end
        return count
    end

    -- Resource tests must not charge the inspection registry's retained history
    -- to the widget. Call only after deferred cleanup has settled.
    function handle.releaseClearedObjects()
        assert(#pendingClears == 0, "cannot release objects before cleanup settles")
        local retired = {}
        for _, object in ipairs(objects) do
            local ancestor = object
            while ancestor do
                if ancestor.invalid or ancestor.cleared then
                    retired[object] = true
                    break
                end
                ancestor = ancestor.parent
            end
        end
        for index = #objects, 1, -1 do
            local object = objects[index]
            if retired[object] then
                table.remove(objects, index)
            else
                for childIndex = #object.children, 1, -1 do
                    if retired[object.children[childIndex]] then
                        table.remove(object.children, childIndex)
                    end
                end
            end
        end
    end

    --- Turn property validation on or off for every object, existing and future.
    --- Called outside the instruction hook, so the exchange is never counted.
    function handle.setPropertyValidation(enabled)
        validateProperties = enabled
        local method = enabled and setChecked or setUnchecked
        for _, object in ipairs(objects) do
            rawset(object, "set", method)
        end
    end

    --- Swap the visibility counters in or out. Swapped rather than branched,
    --- so that a measured callback pays nothing at all for them, the same way
    --- property validation is swapped out rather than tested for.
    function handle.setCallCounting(enabled)
        lvgl.hide = enabled and countedHide or plainHide
        lvgl.show = enabled and countedShow or plainShow
    end

    --- Withhold deferred cleanup, as the firmware withholds it while the widget
    --- is off screen or once an error has been reported.
    function handle.setDeferCleanup(enabled)
        deferCleanup = enabled
    end

    function handle.setAppMode(enabled)
        appMode = enabled
    end

    --- Take the widget fullscreen, as `ViewMain::onLongPress` does in App mode.
    --- The zone does not change -- on a `Layout1x1AM` screen the widget already
    --- has the whole display -- so this is deliberately *only* a flag, which is
    --- the whole difficulty the widget has to deal with.
    function handle.setFullScreen(enabled)
        fullScreen = enabled
    end

    --- The App mode zone: one widget over the whole display, at the origin.
    --- x and y are always zero for a widget; xabs and yabs carry where the zone
    --- really sits, and those six keys are the whole table
    --- (radio/src/lua/lua_widget_factory.cpp).
    function handle.appZone()
        appMode = true
        fullScreen = false
        return { x = 0, y = 0, xabs = 0, yabs = 0, w = width, h = height }
    end

    --- The ordinary Full screen zone, with EdgeTX's own top bar above it.
    --- ViewMainDecoration::getWidgetsZone starts the widget zone at
    --- MENU_HEADER_HEIGHT and takes the same amount off its height whenever the
    --- bar is shown, so the zone begins below the button rather than under it.
    function handle.fullScreenZone()
        appMode = false
        fullScreen = false
        return {
            x = 0,
            y = 0,
            xabs = 0,
            yabs = firmware.MENU_HEADER_HEIGHT_PX,
            w = width,
            h = height - firmware.MENU_HEADER_HEIGHT_PX,
        }
    end

    return handle
end

--- Publish the radio state services read through EdgeTX's global functions.
---
--- Everything here is driven by one mutable table, so a test changes the radio
--- rather than stubbing a function. The sensor ids and readings are scaffold;
--- the *shapes* are not, and each entry point cites the firmware it imitates.
---
---@param hostIo table The real `io`, since the caller replaces the global.
---@return table handle
function support.radio(hostIo)
    local UNIT = firmware.UNIT
    local scaffold = support.scaffold

    --- Timer key set, as `luaModelGetTimer` pushes it.
    ---
    --- The firmware pushes mode, start, value, countdownBeep, minuteBeep,
    --- persistent, name, showElapsed, switch, countdownStart and extraHaptic,
    --- and answers nil beyond MAX_TIMERS. `showElapsed` matters rather than
    --- merely being present: `model_service` reads it and flips a countdown to
    --- count up, and while the fixture omitted it that branch was permanently
    --- false and never reached a panel.
    local function timer(name, start, value, persistent)
        return {
            mode = 1,
            start = start,
            value = value,
            countdownBeep = 0,
            minuteBeep = false,
            persistent = persistent or 0,
            name = name,
            showElapsed = false,
            switch = 0,
            countdownStart = 0,
            extraHaptic = 0,
        }
    end

    local radio = {
        logicalSwitches = {},
        logicalSwitchDefinitions = {},
        rssi = 80,
        --- The model's name, which is whatever the pilot typed into Model Setup.
        --- It lives here rather than being a constant because it is radio state
        --- like every other value in this table, and because it is the one
        --- string in the dashboard that a test needs to be able to make
        --- hostile: it is the only reading that is free text, so it is the only
        --- reading that can carry a descender.
        modelName = scaffold.MODEL_NAME,
        -- The model's RF alarm thresholds, which getRSSI reports alongside the
        -- reading. Nothing on the dashboard consults them yet; they are here
        -- because the radio returns them, not because a test needs them.
        rfAlarms = { warning = 45, critical = 42 },
        modelFilename = scaffold.MODEL_FILENAME,
        outputs = { [31] = { name = "AGTEST" } },
        fields = {
            RxBt = { id = 100, name = "RxBt", desc = "Rx battery", unit = UNIT.VOLTS },
            Curr = { id = 103, name = "Curr", desc = "Current", unit = UNIT.AMPS },
            Alt = { id = 106, name = "Alt", desc = "Altitude", unit = UNIT.METERS },
            GAlt = { id = 160, name = "GAlt", desc = "GPS altitude", unit = UNIT.METERS },
            ["Alt+"] = { id = 108, name = "Alt+", desc = "Altitude max", unit = UNIT.METERS },
            GPS = { id = 109, name = "GPS", desc = "GPS", unit = UNIT.GPS },
            GSpd = { id = 112, name = "GSpd", desc = "GPS speed", unit = UNIT.KMH },
            Dist = { id = 115, name = "Dist", desc = "Distance", unit = UNIT.METERS },
            -- A switch and a trim are not telemetry sources, so luaGetFieldInfo
            -- pushes no unit for them at all. That absence is load bearing: the
            -- mock uses it to decide what a dead link zeroes.
            gvar1 = { id = 330, name = "gvar1", desc = "Global variable 1" },
            gvar2 = { id = 331, name = "gvar2", desc = "Global variable 2" },
            gvar9 = { id = 338, name = "gvar9", desc = "Global variable 9" },
            sa = { id = 300, name = "sa", desc = "Switch A" },
            sb = { id = 301, name = "sb", desc = "Switch B" },
            sf = { id = 305, name = "sf", desc = "Switch F" },
            ["trim-ail"] = { id = 310, name = "trim-ail", desc = "Aileron trim" },
            ["tx-voltage"] = { id = 320, name = "tx-voltage", desc = "Tx voltage" },
        },
        values = {
            [100] = 24.0,
            [103] = 10,
            [106] = 100,
            [160] = 100,
            [108] = 180,
            [109] = {
                lat = scaffold.MODEL_LATITUDE,
                lon = scaffold.MODEL_LONGITUDE,
                ["pilot-lat"] = scaffold.PILOT_LATITUDE,
                ["pilot-lon"] = scaffold.PILOT_LONGITUDE,
                delay = firmware.GPS_DELAY_TICKS,
            },
            [112] = 42,
            [115] = 812,
            [300] = 1024,
            [301] = 0,
            [305] = -1024,
            [310] = 240,
            [320] = 7.9,
        },
        sensors = {
            [0] = { name = "RxBt", prec = 2 },
            [1] = { name = "Curr", prec = 1 },
            [2] = { name = "Alt", prec = 0 },
        },
        timers = { [0] = timer("Flight", 300, 90, 1) },
        globals = { [0] = 45, [7] = 0, [8] = 0 },
        -- A global variable holds a value per flight mode, and
        -- luaModelGetGlobalVariable(index, flight_mode) reads the one stored for
        -- the mode it is given. A mock that ignores its second argument answers
        -- the same number whatever mode is asked for, so a panel reading the
        -- wrong mode, or no mode at all, is invisible. Index 1 therefore carries
        -- its own value in flight mode 2, and inherits everywhere else.
        globalsByMode = { [1] = { [2] = 60 } },
        globalDetails = {
            [0] = { name = "Rates", min = -100, max = 100, prec = 1, unit = UNIT.RAW },
            [7] = { name = "", min = -1024, max = 1024, prec = 0, unit = UNIT.RAW },
            [8] = { name = "", min = -1024, max = 1024, prec = 0, unit = UNIT.RAW },
        },
        --- The radio's battery meter range, as a 2S LiPo, which is what the
        --- fixture transmitter has. Every radio carries one of these.
        battMin = 6.4,
        battMax = 8.4,
        battWarn = 6.6,
        flightMode = 1,
        --- firmware: `MAX_FLIGHT_MODES` is 9 and `LEN_FLIGHT_MODE_NAME` is 10 on
        --- colour targets (`radio/src/dataconstants.h`). `luaGetFlightMode` reads
        --- `g_model.flightModeData[mode].name`, so every mode has its own name and
        --- an unnamed one is the empty string.
        ---
        --- Named per index rather than one name for every mode, because a mock
        --- that answered the same name whatever it was asked cannot tell a host
        --- reading the active mode apart from one reading all nine, and the
        --- dashboard now does both.
        flightModeNames = {
            [0] = "Normal",
            [1] = "Sport",
            [2] = "",
            [3] = "Launch",
            [4] = "LongRange7",
        },
    }

    -- Sixteen generic sensors, so a layout that fills the grid can reference a
    -- distinct live source per cell instead of sixteen names the radio rejects.
    for index = 1, 16 do
        local name = "S" .. index
        radio.fields[name] = { id = 400 + index, name = name, unit = UNIT.METERS }
        radio.values[400 + index] = index * 3
        radio.sensors[index + 2] = { name = name, prec = 1 }
    end

    -- The remaining sources the service diagnostics layouts reference.
    radio.fields["trim-ele"] = { id = 311, name = "trim-ele", desc = "Elevator trim" }
    radio.fields["trim-rud"] = { id = 312, name = "trim-rud", desc = "Rudder trim" }
    radio.fields["trim-thr"] = { id = 313, name = "trim-thr", desc = "Throttle trim" }
    radio.fields.GPS2 = { id = 118, name = "GPS2", desc = "GPS 2", unit = UNIT.GPS }
    radio.values[311] = -120
    radio.values[312] = 0
    radio.values[313] = 64
    radio.values[118] = radio.values[109]
    radio.timers[1] = timer("Up", 0, 64)
    radio.timers[2] = timer("Glide", 60, 12)
    for index = 1, 3 do
        radio.globals[index] = index * 10
        radio.globalDetails[index] = {
            name = "GV" .. (index + 1),
            min = -100,
            max = 100,
            prec = 0,
            unit = UNIT.VOLTS,
        }
    end

    -- Vertical speed, which the altitude metric takes as its secondary
    -- reading. It is never derived from altitude; an absent sensor simply leaves
    -- the secondary row unavailable.
    radio.fields.VSpd = {
        id = 120,
        name = "VSpd",
        desc = "Vertical speed",
        unit = UNIT.METERS_PER_SECOND,
    }
    radio.values[120] = 2.5
    radio.sensors[19] = { name = "VSpd", prec = 1 }

    -- A flight pack. EdgeTX returns a table of individual cell voltages for the
    -- base cells source and a plain number for its extremes, which is exactly
    -- the shape mismatch rx-battery has to survive.
    radio.fields.Cels = { id = 130, name = "Cels", desc = "Cells", unit = UNIT.CELLS }
    radio.fields["Cels-"] = { id = 131, name = "Cels-", desc = "Cell min", unit = UNIT.CELLS }
    radio.fields["Cels+"] = { id = 132, name = "Cels+", desc = "Cell max", unit = UNIT.CELLS }
    radio.values[130] = { 4.11, 4.13, 4.09, 4.12 }
    radio.values[131] = 4.09
    radio.values[132] = 4.13
    radio.sensors[20] = { name = "Cels", prec = 2 }

    -- Link sensors. FrSky populates RSSI in dB; ELRS populates 1RSS in dBm
    -- alongside RQly as a percentage, and the two protocols never both apply.
    --- firmware: Crossfire and ELRS publish the aircraft's flight mode as a
    --- text sensor named `FM`: `CS(FLIGHT_MODE_ID, 0, STR_SENSOR_FLIGHT_MODE,
    --- UNIT_TEXT, 0)` in `radio/src/telemetry/crossfire.cpp`, where
    --- `STR_SENSOR_FLIGHT_MODE` is `"FM"` (`telemetry/sensor_names.h`).
    --- `getValue` pushes the stored string rather than a number for it:
    --- `case UNIT_TEXT: lua_pushstring(L, telemetryItems[...].text)`
    --- (`radio/src/lua/api_general.cpp`). The text is capped at
    --- `TELEMETRY_SENSOR_TEXT_LENGTH`, which is 16.
    ---
    --- It is here because nothing in this harness has ever carried a text
    --- sensor, so the telemetry service's handling of one was entirely
    --- unexercised whether or not a panel ever reads it.
    radio.fields.FM = { id = 145, name = "FM", desc = "Flight mode", unit = UNIT.TEXT }
    radio.fields.RSSI = { id = 140, name = "RSSI", desc = "RSSI", unit = UNIT.DB }
    radio.fields.RQly = { id = 141, name = "RQly", desc = "Link quality", unit = UNIT.PERCENT }
    radio.fields["RQly-"] = {
        id = 142,
        name = "RQly-",
        desc = "Link quality min",
        unit = UNIT.PERCENT,
    }
    radio.fields["1RSS"] = { id = 143, name = "1RSS", desc = "Antenna 1", unit = UNIT.DBM }
    radio.fields.RFMD = { id = 146, name = "RFMD", desc = "RF mode", unit = UNIT.RAW }
    radio.fields.RSNR = { id = 147, name = "RSNR", desc = "Receiver SNR", unit = UNIT.DB }
    radio.fields.TPWR = { id = 148, name = "TPWR", desc = "Transmit power", unit = 16 }
    radio.values[146] = 27
    radio.values[147] = 8
    radio.values[148] = 250
    radio.values[140] = 78
    radio.values[141] = 96
    -- A string, because `getValue` pushes one for a `UNIT_TEXT` sensor. A
    -- number here would let the service treat text as a reading and pass.
    radio.values[145] = "ANGLE"
    radio.values[142] = 62
    radio.values[143] = -72
    radio.sensors[21] = { name = "RSSI", prec = 0 }
    radio.sensors[22] = { name = "RQly", prec = 0 }
    radio.sensors[23] = { name = "RFMD", prec = 0 }
    radio.sensors[24] = { name = "RSNR", prec = 0 }
    radio.sensors[25] = { name = "TPWR", prec = 0 }

    -- Further GPS sources, so a layout that fills the grid with navigation
    -- panels really does carry more than one subscription.
    radio.fields.GPS3 = { id = 119, name = "GPS3", desc = "GPS 3", unit = UNIT.GPS }
    radio.fields.GPS4 = { id = 121, name = "GPS4", desc = "GPS 4", unit = UNIT.GPS }
    radio.values[119] = radio.values[109]
    radio.values[121] = radio.values[109]

    --- Does this radio's protocol populate an RSSI sensor at all?
    --- Some do not, and EdgeTX's getRSSI() then reads zero on a perfectly live
    --- link. That is a different situation from a dead link, and the two must
    --- not be simulated by the same flag or a test cannot tell them apart
    --- either.
    radio.rssiAbsent = false

    --- Files the radio reports through `fstat`, keyed by absolute path.
    --- Model bitmaps live under /IMAGES/ on the SD card, which the host running
    --- these tests does not have, so the mock answers for them directly.
    radio.files = { ["/IMAGES/" .. scaffold.MODEL_BITMAP] = 4096 }

    --- Reverse index from source id to field, rebuilt whenever a test adds one.
    --- It exists so the mock costs a table lookup rather than a scan: getValue
    --- is a C function in the firmware and costs no VM instructions at all, so a
    --- mock that searched would show up in the budget measurement.
    local fieldsById = {}

    local function indexFields()
        fieldsById = {}
        for _, field in pairs(radio.fields) do
            fieldsById[field.id] = field
        end
    end

    indexFields()

    function getValue(source)
        local field
        if type(source) == "string" then
            field = radio.fields[source]
            source = field and field.id or nil
        else
            field = fieldsById[source]
        end
        if source == nil then
            return nil
        end

        -- EdgeTX returns integer zero for every telemetry source while telemetry
        -- is not streaming. A mock that kept reporting real values instead would
        -- let a freshness bug pass, because nothing would ever look like a dead
        -- link.
        --
        -- The RSSI indicator is not the same thing as the telemetry stream: on a
        -- protocol that populates no RSSI sensor, getRSSI() reads zero while
        -- values keep arriving. `rssiAbsent` simulates that, and nothing else.
        if field and field.unit and radio.rssi == 0 and not radio.rssiAbsent then
            return 0
        end

        -- EdgeTX mixer.cpp resolves GVs in the active flight mode; Lua's
        -- api_general.cpp then scales decimal GVs by 0.1.
        if source == 330 or source == 331 or source == 338 then
            local index = source - 330
            local perMode = radio.globalsByMode[index]
            local value = perMode and perMode[radio.flightMode]
            if value == nil then
                value = radio.globals[index]
            end
            local details = radio.globalDetails[index]
            return details and details.prec == 1 and value * 0.1 or value
        end
        return radio.values[source]
    end

    --- luaGetFieldInfo pushes id, name and desc, and pushes `unit` only for a
    --- source between MIXSRC_FIRST_TELEM and MIXSRC_LAST_TELEM. Since 2.6 it
    --- also accepts a source index and returns that source's Lua field name.
    function getFieldInfo(name)
        if type(name) == "number" then
            for _, field in pairs(radio.fields) do
                if field.id == name then
                    return field
                end
            end
            return nil
        end
        -- The firmware reads a name with luaL_checkstring, so nil raises.
        if type(name) ~= "string" then
            error("bad argument #1 to 'getFieldInfo' (string expected, got " .. type(name) .. ")", 2)
        end
        return radio.fields[name]
    end

    CHAR_UP, CHAR_DOWN = string.char(192), string.char(193)
    function getSourceIndex(name)
        local field = radio.fields[name]
        return field and field.id or 0
    end
    CHAR_DELTA = firmware.CHAR_DELTA
    local switchPositions = {}
    function getSwitchIndex(name)
        local inverted = string.sub(name, 1, 1) == "!"
        if inverted then
            name = string.sub(name, 2)
        end
        local logical = string.match(name, "^L(%d%d)$")
        if logical and tonumber(logical) >= 1 and tonumber(logical) <= 64 then
            local index = 2000 + tonumber(logical)
            return inverted and -index or index
        end
        local source, position = string.match(name, "^(S[A-Z])(.)$")
        local field = source and radio.fields[string.lower(source)]
        if not field then
            return 0
        end
        local target = position == CHAR_UP and -1024 or position == CHAR_DOWN and 1024 or position == "-" and 0
        if target == nil or source == "SF" and target == 0 then
            return 0
        end
        local index = field.id * 3 + (target + 1024) / 1024
        switchPositions[index] = { field.id, target }
        return inverted and -index or index
    end
    function getSwitchName(index)
        if index < 0 then
            local name = getSwitchName(-index)
            return name and "!" .. name or nil
        end
        if index > 2000 and index <= 2064 then
            return string.format("L%02d", index - 2000)
        end
        for source in pairs(radio.fields) do
            if string.match(source, "^s[a-z]$") then
                for _, suffix in ipairs({ CHAR_UP, "-", CHAR_DOWN }) do
                    local name = string.upper(source) .. suffix
                    local candidate = getSwitchIndex(name)
                    if candidate ~= 0 and candidate == index then
                        return name
                    end
                end
            end
        end
        return nil
    end
    function getSwitchValue(index)
        if index < 0 then
            local value = getSwitchValue(-index)
            if value == nil then
                return nil
            end
            return not value
        end
        if index > 2000 and index <= 2064 then
            return radio.logicalSwitches[index - 2000] == true
        end
        local position = assert(switchPositions[index], "unknown mock switch")
        if radio.values[position[1]] == nil then
            return nil
        end
        return radio.values[position[1]] == position[2]
    end

    --- luaGetRSSI pushes min((uint8_t)99, TELEMETRY_RSSI()), then
    --- g_model.rfAlarms.warning and .critical. A reading above 99 is a number
    --- no radio can produce, so the mock cannot hand one out either.
    function getRSSI()
        local rssi = radio.rssi
        if rssi > 99 then
            rssi = 99
        end
        return rssi, radio.rfAlarms.warning, radio.rfAlarms.critical
    end

    --- firmware: `luaGetFlightMode` takes an optional mode index and falls back
    --- to `mixerCurrentFlightMode` when it is absent or out of range:
    --- `if (mode < 0 || mode >= MAX_FLIGHT_MODES) mode = mixerCurrentFlightMode`
    --- (`radio/src/lua/api_general.cpp`). It always returns two values, the
    --- index and `g_model.flightModeData[mode].name`, and an unnamed mode
    --- returns an empty string rather than nothing.
    ---
    --- The argument is honoured here because the dashboard reads every mode's
    --- name to size its panel. A mock that ignored it would answer the active
    --- mode's name nine times and the panel would be sized from one name while
    --- claiming to be sized from all of them.
    --- firmware: `luaGetGeneralSettings` (`radio/src/lua/api_general.cpp`)
    --- returns one table, with the battery figures already in volts:
    ---
    ---     lua_pushtablenumber(L, "battWarn", (g_eeGeneral.vBatWarn) * 0.1f);
    ---     lua_pushtablenumber(L, "battMin", (90+g_eeGeneral.vBatMin) * 0.1f);
    ---     lua_pushtablenumber(L, "battMax", (120+g_eeGeneral.vBatMax) * 0.1f);
    ---
    --- The settings screen holds the range between 3.0 V and 16.0 V and will
    --- not let the two cross, so a range from a real radio is always the right
    --- way round (`radio/src/gui/colorlcd/radio/radio_hardware.cpp`).
    ---
    --- A fresh table each call, because the firmware builds one with
    --- `lua_newtable` every time; a mock handing back the same table would let
    --- a panel keep a reference and never notice the pilot changing it.
    function getGeneralSettings()
        return {
            battWarn = radio.battWarn,
            battMin = radio.battMin,
            battMax = radio.battMax,
            imperial = 0,
            language = "EN",
            voice = "en",
            gtimer = 0,
        }
    end

    function getFlightMode(index)
        local mode = index
        if type(mode) ~= "number" or mode < 0 or mode >= 9 then
            mode = radio.flightMode
        end
        return mode, radio.flightModeNames[mode] or ""
    end

    model = {
        -- luaModelGetInfo pushes name, extendedLimits, jitterFilter, bitmap,
        -- labels and filename. `bitmap` is a bare filename, not a path: the
        -- dashboard is the one that knows it lives under /IMAGES/.
        getInfo = function()
            return {
                filename = radio.modelFilename,
                name = radio.modelName,
                bitmap = scaffold.MODEL_BITMAP,
                labels = scaffold.MODEL_LABELS,
                extendedLimits = false,
                jitterFilter = 0,
            }
        end,
        getTimer = function(index)
            return radio.timers[index]
        end,
        -- radio/src/lua/api_model.cpp luaModelGetOutput/luaModelSetOutput:
        -- get returns a copy; set clears the entire channel before applying keys.
        getOutput = function(index)
            if index < 0 or index >= 32 then
                return nil
            end
            local output = { name = "", min = -1000, max = 1000, offset = 0, ppmCenter = 0, symetrical = 0, revert = 0 }
            for key, value in pairs(radio.outputs[index] or {}) do
                output[key] = value
            end
            return output
        end,
        setOutput = function(index, values)
            assert(index >= 0 and index < 32)
            radio.outputs[index] = {}
            for key, value in pairs(values) do
                radio.outputs[index][key] = value
            end
        end,
        getSensor = function(index)
            return radio.sensors[index]
        end,
        getLogicalSwitch = function(index)
            return radio.logicalSwitchDefinitions[index]
        end,
        getGlobalVariable = function(index, flightMode)
            local perMode = radio.globalsByMode[index]
            local value = perMode and perMode[flightMode]
            if value ~= nil then
                return value
            end
            return radio.globals[index]
        end,
        setGlobalVariable = function(index, flightMode, value)
            assert(index >= 0 and index < 9 and flightMode >= 0 and flightMode < 9)
            local details = radio.globalDetails[index]
            local low, high = details and details.min or -1024, details and details.max or 1024
            radio.globalsByMode[index] = radio.globalsByMode[index] or {}
            radio.globalsByMode[index][flightMode] = math.max(low, math.min(high, value))
        end,
        getGlobalVariableDetails = function(index)
            return radio.globalDetails[index]
        end,
    }

    -- EdgeTX's monotonic clock, in 10ms ticks. Controllable so scheduling is
    -- deterministic rather than dependent on wall time.
    local clock = 0

    function getTime()
        return clock
    end

    function loadScript(filename)
        return loadfile(filename)
    end

    --- firmware: `luaFstat` (`radio/src/lua/api_filesystem.cpp`) returns one
    --- table of `size`, `attrib` and `time`, and returns no values at all for a
    --- file it cannot stat. `time` is a date-time table unpacked from FatFs's
    --- packed `fdate` and `ftime`: year is the field plus 1980, and seconds are
    --- the field doubled, which is why FAT timestamps are even. The host
    --- diagnostics view reads `time.year` and the fields beside it, so the
    --- table is populated rather than carried empty: a mock that answered `{}`
    --- would let that view report a blank timestamp and pass.
    ---
    --- The values are this harness's own, not a claim about any particular
    --- file. Only the shape and the ranges are the firmware's.
    function fstat(filename)
        local function stat(size)
            return {
                size = size,
                attrib = 32,
                time = { year = 2026, mon = 9, day = 18, hour = 17, min = 4, sec = 0 },
            }
        end

        -- The radio's own SD card comes first, so a test can describe a model
        -- bitmap that the host filesystem does not have.
        local size = radio.files[filename]
        if size then
            return stat(size)
        end

        local handle = hostIo.open(filename, "rb")
        if not handle then
            return
        end
        size = handle:seek("end")
        handle:close()
        return stat(size)
    end

    --- firmware: `luaMkdir` returns FatFs's result, 0 when created.
    function mkdir(directory)
        os.execute("mkdir -p '" .. directory .. "'")
        return 0
    end

    --- firmware: `luaDir` returns an iterator over the folder's names, or
    --- nothing when it can't open the folder. `radio.unreadable[path]`
    --- stands for a folder that exists but can't be read.
    function dir(path)
        if radio.unreadable and radio.unreadable[path] or not os.execute("test -d '" .. path .. "'") then
            return
        end
        local listing = os.tmpname()
        os.execute("ls -1 '" .. path .. "' > '" .. listing .. "'")
        local names = {}
        for line in hostIo.lines(listing) do
            names[#names + 1] = line
        end
        os.remove(listing)
        local index = 0
        return function()
            index = index + 1
            return names[index]
        end
    end

    local handle = { state = radio }

    --- Reset the radio to the state every test starts from.
    function handle.reset()
        radio.logicalSwitches = {}
        radio.logicalSwitchDefinitions = {}
        indexFields()
        radio.modelName = scaffold.MODEL_NAME
        radio.rssi = 80
        radio.rssiAbsent = false
        radio.values[100] = 24.0
        radio.values[103] = 10
        radio.values[106] = 100
        radio.values[160] = 100
        -- Vertical speed was missing here, so a test that moved it left the next
        -- one reading its value. Found when one did.
        radio.values[120] = 2.5
        radio.values[300] = 1024
        radio.values[301] = 0
        radio.values[305] = -1024
        -- And the transmitter's own voltage, for the same reason and found the
        -- same way: a test that took it away to give `tx-battery` no reading
        -- left every later test's transmitter flat.
        radio.values[320] = 7.9
        radio.values[130] = { 4.11, 4.13, 4.09, 4.12 }
        radio.values[131] = 4.09
        radio.values[140] = 78
        radio.values[141] = 96
        radio.values[143] = -72
        radio.values[145] = "ANGLE"
        radio.values[146] = 27
        radio.values[147] = 8
        radio.values[148] = 250
        radio.battMin = 6.4
        radio.battMax = 8.4
        radio.battWarn = 6.6
        radio.values[109].lat = scaffold.MODEL_LATITUDE
        radio.values[109].lon = scaffold.MODEL_LONGITUDE
        radio.values[109]["pilot-lat"] = scaffold.PILOT_LATITUDE
        radio.values[109]["pilot-lon"] = scaffold.PILOT_LONGITUDE
        -- **The timers, for the same reason the vertical speed above is here.**
        -- A test that expires the countdown left the next one reading a timer
        -- fifteen seconds past zero, so a panel that should have drawn
        -- `OF 5:00` drew `ELAPSED PAST ZERO` and every width measured against it
        -- was the wrong string's. Found by a probe that reported an overflow on
        -- a running timer, which cannot happen.
        radio.timers[0] = timer("Flight", 300, 90, 1)
        radio.timers[1] = timer("Up", 0, 64)
        radio.timers[2] = timer("Glide", 60, 12)
    end

    --- Advance the simulated clock.
    function handle.tick(amount)
        clock = clock + (amount or 1)
    end

    handle.indexFields = indexFields

    return handle
end

return support
