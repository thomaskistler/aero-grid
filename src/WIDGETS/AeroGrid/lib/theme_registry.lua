-- SPDX-License-Identifier: GPL-2.0-only

--- Stable names and paths for built-in and user-installed themes.
local registry = {}
local verifiedFile = ...

local function directory(path)
    return string.sub(path, -1) == "/" and path or path .. "/"
end

local function module(ops, key, widgetPath, name)
    local loaded = ops and key and ops[key]
    if not loaded then
        loaded = assert(loadScript(directory(widgetPath) .. "lib/" .. name .. ".lua"))()
    end
    return loaded
end

local function sdRoot(widgetPath)
    verifiedFile = verifiedFile or module(nil, nil, widgetPath, "verified_file")
    return verifiedFile.sdRoot(widgetPath)
end

function registry.load(widgetPath, ops)
    local nameRegistry = module(ops, "nameRegistry", widgetPath, "name_registry")
    local base = directory(widgetPath)
    local root = sdRoot(base)
    return nameRegistry.load(
        base .. "themes",
        root .. "AEROGRID/themes",
        root .. "AEROGRID/theme-registry.txt",
        ".yml",
        { "modern-dark", "modern-light" },
        ops
    )
end

function registry.paths(widgetPath, name)
    local base = directory(widgetPath)
    local root = sdRoot(base)
    local filename = name .. ".yml"
    return root .. "AEROGRID/themes/" .. filename, base .. "themes/" .. filename
end

return registry
