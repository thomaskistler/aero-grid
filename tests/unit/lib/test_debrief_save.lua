-- SPDX-License-Identifier: GPL-2.0-only

local root = ... or "."
local base = root .. "/src/WIDGETS/AeroGrid/lib/"
local archive = assert(loadfile(base .. "debrief_archive.lua"))()
local verified = assert(loadfile(base .. "verified_file.lua"))()
local sidecar = assert(loadfile(base .. "model_settings_sidecar.lua"))(verified)
local codec = assert(loadfile(base .. "debrief_file.lua"))()
local save = assert(loadfile(base .. "debrief_save.lua"))(archive, verified, sidecar)
local memoryFiles = assert(loadfile(root .. "/tests/support/memory_files.lua"))()

local function fixture()
    local files, ops = memoryFiles()
    local open, write = ops.open, ops.write
    -- Like EdgeTX, opening for writing truncates an existing file.
    function ops.open(name, mode)
        local handle, message = open(name, mode)
        if handle and mode == "w" then
            files[name] = nil
        end
        return handle, message
    end
    function ops.write(handle, bytes)
        return write(handle, (files[handle.filename] or "") .. bytes)
    end
    function ops.mkdir()
        return true
    end
    local owner = { filename = "model.yml", modelGeneration = 1, status = "pending" }
    function owner:identity()
        return self.filename
    end
    function owner:debriefOwner()
        return self.status, self.id
    end
    function owner:dropTasks() end
    function owner:wake() end
    local queue = save.new(owner, "/WIDGETS/AeroGrid/", function()
        return codec
    end, ops)
    local result = {
        identity = { filename = owner.filename, generation = 1, epoch = 1, sequence = 2 },
        duration = 120,
        flight = 3,
        model = "Model",
        started = { year = 2020, mon = 1, day = 3 },
        tiles = {},
    }
    local function pump(untilReady)
        for _ = 1, 100 do
            if untilReady and untilReady() or not queue:pending() then
                return
            end
            queue.task.step(queue.task, queue.task.due, queue.task.cost)
        end
        error("Save did not reach expected state")
    end
    return owner, queue, result, files, ops, pump
end

local directory = "/AEROGRID/debriefs/AGCOPY/Glider/"
local filename = directory .. "0000-00-00-000000.bin"
local temp = filename .. ".tmp"

do
    local owner, queue, result, files, _, pump = fixture()
    local first = queue:submit("Glider", result)
    assert(queue:submit("Glider", result) == first)
    local other = queue:submit("Full", result)
    queue.task.step(queue.task, 0, queue.task.cost)
    assert(next(files) == nil and not first.done and not other.done, "no work before adoption resolves")

    owner.status, owner.id = "owned", "AGCOPY"
    pump(function()
        return files[temp] ~= nil
    end)
    assert(not first.done and not files[filename], "a written temporary file is not published")
    pump()
    assert(first.done and not first.error and other.done and not other.error)
    assert(queue:submit("Glider", result) == first, "a late peer reuses the completed save")
    assert(not files[temp] and files[filename])
    assert(files["/AEROGRID/debriefs/AGCOPY/Full/0000-00-00-000000.bin"] == files[filename])
    local pos = 1
    local reader = codec.decoder(function(size)
        local bytes = string.sub(files[filename], pos, pos + size - 1)
        pos = pos + #bytes
        return bytes
    end, function()
        pos = 1
        return true
    end)
    local decoded = reader:step(2000)
    while decoded == false do
        decoded = reader:step(2000)
    end
    assert(
        decoded and decoded.flight == 3 and not decoded.started,
        "archive decodes with the same unset date as its name"
    )
end

for _, failure in ipairs({ "write", "corrupt", "rename", "model", "id" }) do
    local owner, queue, result, files, ops, pump = fixture()
    owner.status, owner.id = "owned", "AGCOPY"
    local job = queue:submit("Glider", result)
    if failure == "write" or failure == "rename" then
        ops.inject(failure)
    elseif failure == "corrupt" then
        pump(function()
            return job.size ~= nil
        end)
        files[temp] = string.sub(files[temp], 1, 19) .. "X" .. string.sub(files[temp], 21)
    else
        pump(function()
            return files[temp] ~= nil
        end)
        if failure == "model" then
            owner.modelGeneration = 2
        else
            owner.id = "AGNEXT"
        end
    end
    pump()
    assert(job.done and job.error and next(files) == nil, failure .. " cleans up without publishing")
    assert(not not job.cancelled == (failure == "model"), failure .. " cancels only on a model change")
end

-- The coordinator counts finished saves, failed ones included.
do
    local owner, queue, result, _, ops, pump = fixture()
    owner.status, owner.id = "owned", "AGCOPY"
    local job = queue:submit("Glider", result)
    pump()
    assert(job.done and not job.error and queue:saved() == 1, "a successful save is counted")
    local later = {}
    for key, value in pairs(result) do
        later[key] = value
    end
    later.identity = { filename = owner.filename, generation = 1, epoch = 1, sequence = 3 }
    ops.inject("write")
    job = queue:submit("Glider", later)
    pump()
    assert(job.done and job.error and queue:saved() == 2, "a failed save is counted too")
end

for _, status in ipairs({ "none", "blocked", "error" }) do
    local owner, queue, result, files, _, pump = fixture()
    owner.status, owner.id = status, "Cannot use this model's archive"
    local job = queue:submit("Glider", result)
    pump()
    assert(job.done and job.error == owner.id and not job.cancelled and next(files) == nil)
end

do
    local owner, queue, result, files, _, pump = fixture()
    owner.status, owner.id = "owned", "AGCOPY"
    local job = queue:submit("Glider", result)
    pump(function()
        return job.verified
    end)
    files[filename] = "existing debrief"
    pump()
    assert(not job.error and files[filename] == "existing debrief")
    assert(files[directory .. "0000-00-00-000000-2.bin"] and not files[temp])
end

do
    local owner, queue, result, files, _, pump = fixture()
    owner.status, owner.id = "owned", "AGCOPY"
    files[temp] = "stale"
    local job = queue:submit("Glider", result)
    pump()
    assert(job.done and not job.error, "a leftover temporary file does not block the save")
    assert(
        files[filename] and files[filename] ~= "stale" and not files[temp],
        "a leftover temporary file is overwritten"
    )
end
